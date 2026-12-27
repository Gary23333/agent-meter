import json
import os
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from datetime import datetime, timedelta
from decimal import Decimal, ROUND_HALF_UP
from pathlib import Path
from unittest.mock import patch
from zoneinfo import ZoneInfo

from agent_meter.collector import SnapshotService
from agent_meter.credit_tokens import (BillingRecord, compute_credit_tokens,
                                       load_workbuddy_billing)
from agent_meter.server import load_or_create_token, make_server

ZONE = ZoneInfo("Asia/Shanghai")
NOW = datetime(2026, 12, 23, 12, 0, tzinfo=ZONE).timestamp()


def ts_at(y, m, d, hour=12, minute=0):
    return datetime(y, m, d, hour, minute, tzinfo=ZONE).timestamp()


def make_record(t, sku="model-a", model=None, display="Model A", fresh=100_000, cr=200_000, cw=0,
                out=10_000, thinking=2_000, credit="2.0", oc=None, quota=False):
    dc = Decimal(str(credit)) if credit is not None else None
    doc = Decimal(str(oc)) if oc is not None else None
    return BillingRecord(t, sku, model or sku, display, fresh, cr, cw, out, thinking, dc, doc, quota)


def priced_record(t, rates, sku="model-a", display="Model A", fresh=100_000, cr=200_000, out=10_000, cw=0):
    """rates = (fresh, cache_read, output) in native credits per 1M tokens."""
    pf, pc, po = [Decimal(str(x)) for x in rates]
    raw = (Decimal(fresh) * pf + Decimal(cr) * pc + Decimal(out) * po) / Decimal(1_000_000)
    credit = raw.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
    # half of credit=0 can happen only when raw rounds to 0; keep tiny floor 0.01 for paid fixtures.
    if credit <= 0:
        credit = Decimal("0.01")
    return make_record(t, sku=sku, display=display, fresh=fresh, cr=cr, cw=cw, out=out, credit=str(credit))


def jsonl_line(ts_ms, model="m1", sku="m1", credit=1.25, fresh=1000, hit=500, out=200):
    raw = {
        "prompt_tokens": fresh + hit, "completion_tokens": out, "total_tokens": fresh + hit + out,
        "prompt_cache_hit_tokens": hit, "prompt_cache_miss_tokens": fresh,
        "prompt_cache_write_tokens": 0, "completion_thinking_tokens": 0,
        "prompt_tokens_details": {"cached_tokens": hit},
        "completion_tokens_details": {"reasoning_tokens": 0},
    }
    if credit != "__NULL__":
        raw["credit"] = credit
    return {"type": "assistant", "timestamp": ts_ms, "sessionId": "s-1",
            "providerData": {"model": model, "requestModelId": sku, "requestModelName": model, "rawUsage": raw}}


class PureProjectionTests(unittest.TestCase):
    def assert_no_currency_fields(self, obj):
        if isinstance(obj, dict):
            for k, v in obj.items():
                self.assertNotIn("cny", str(k).lower())
                self.assertNotIn("usd", str(k).lower())
                self.assert_no_currency_fields(v)
        elif isinstance(obj, list):
            for item in obj:
                self.assert_no_currency_fields(item)

    def test_exact_native_formula_and_pure_buying_power_without_currency(self):
        rates = (20, 4, 80)  # native credits per 1M tokens
        rows = []
        base = ts_at(2026, 12, 20)
        for i in range(60):
            rows.append(priced_record(base + i * 60, rates,
                                      fresh=30_000 + (i % 11) * 23_000,
                                      cr=40_000 + (i % 7) * 61_000,
                                      out=2_000 + (i % 9) * 7_000))
        out = compute_credit_tokens(rows, [], NOW)
        self.assertFalse(out["currency_conversion"])
        self.assertIn("no_currency", out["basis"])
        self.assert_no_currency_fields(out)
        model = out["workbuddy"]["periods"]["all"]["models"][0]
        self.assertEqual(model["kind"], "paid")
        self.assertEqual(model["formula"]["kind"], "linear")
        act = model["formula"]["active"]
        self.assertEqual(act["exact_match_rate"], 1.0)
        # 1M / 20 = 50,000 fresh; 1M / 4 = 250,000 cache; 1M / 80 = 12,500 output
        self.assertEqual(act["tokens_per_credit"], {"fresh_input": 50000, "cache_read": 250000, "output": 12500})
        self.assertEqual(act["credit_per_1m"], {"fresh_input": 20.0, "cache_read": 4.0, "output": 80.0})
        paid_c = float(model["paid"]["credits"])
        self.assertAlmostEqual(model["paid"]["tokens_per_credit"], model["paid"]["tokens"] / paid_c, places=1)
        # 积分 / 百万 Token 主口径：综合均价与分项拟合系数
        expected_overall = round(paid_c * 1e6 / model["paid"]["tokens"], 4)
        self.assertEqual(model["paid"]["credit_per_1m_overall"], expected_overall)
        self.assertEqual(model["blended_credit_per_1m_overall"], expected_overall)
        summary = out["workbuddy"]["periods"]["all"]["summary"]
        self.assertEqual(summary["paid_credit_per_1m_overall"], expected_overall)
        self.assertAlmostEqual(model["paid"]["credit_per_1m_overall"] * model["paid"]["tokens_per_credit"] / 1e6, 1.0, places=4)
        sp = model["credit_per_1m_spread"]
        self.assertIsNotNone(sp)
        self.assertTrue(0 < sp["p25"] <= sp["p50"] <= sp["p75"])
        for mo in model["monthly"]:
            self.assertTrue(mo["fit_reliable"])
            self.assertAlmostEqual(mo["fit_credit_per_1m"]["fresh_input"], 20, delta=0.2)
            self.assertAlmostEqual(mo["fit_credit_per_1m"]["cache_read"], 4, delta=0.1)
            self.assertAlmostEqual(mo["fit_credit_per_1m"]["output"], 80, delta=0.5)
            self.assertIsNotNone(mo["credit_per_1m_overall"])

    def test_credit_per_1m_gating_overall_spread_and_blended_free(self):
        rows = []
        # 峰谷逐请求交替扣费：单月内也是混合档位，月度拟合不可靠 -> fit_reliable=False，只展示综合均价与分位
        for month_day, cnt in ((1, 120), (32, 120)):
            base = ts_at(2026, 11 if month_day == 1 else 12, 1 if month_day == 1 else 1)
            for i in range(cnt):
                rates = (100, 5, 200) if i % 2 == 0 else (400, 30, 900)
                rows.append(priced_record(base + i * 1800, rates, sku="peak-valley",
                                          fresh=40_000 + (i % 7) * 13_000,
                                          cr=90_000 + (i % 5) * 31_000,
                                          out=3_000 + (i % 11) * 2_000))
        # 同 SKU 付费 + 免费混合：摊薄后每百万 Token 积分应严格更低
        base = ts_at(2026, 12, 5)
        for i in range(40):
            rows.append(make_record(base + i * 60, sku="mix-free", fresh=100_000, cr=200_000, out=20_000, credit="5"))
        for i in range(20):
            rows.append(make_record(base + 10_000 + i * 60, sku="mix-free", fresh=100_000, cr=200_000, out=20_000, credit="0"))

        out = compute_credit_tokens(rows, [], NOW)
        by_sku = {m["sku"]: m for m in out["workbuddy"]["periods"]["all"]["models"]}
        pv = by_sku["peak-valley"]
        self.assertEqual(pv["formula"]["kind"], "approximate")
        self.assertIsNone(pv["formula"]["active"])
        self.assertIsNotNone(pv["paid"]["credit_per_1m_overall"])
        sp = pv["credit_per_1m_spread"]
        self.assertTrue(0 < sp["p25"] < sp["p50"] < sp["p75"])
        for mo in pv["monthly"]:
            self.assertFalse(mo["fit_reliable"])
            self.assertIsNotNone(mo["credit_per_1m_overall"])
            self.assertIsNone(mo["fit_credit_per_1m"], "unreliable linear fit must never be exposed as unit price")

        mf = by_sku["mix-free"]
        paid_overall = mf["paid"]["credit_per_1m_overall"]
        blended_overall = mf["blended_credit_per_1m_overall"]
        self.assertIsNotNone(blended_overall)
        self.assertLess(blended_overall, paid_overall)
        expected_blended = round(float(mf["paid"]["credits"]) * 1e6 / (mf["paid"]["tokens"] + mf["free"]["tokens"]), 4)
        self.assertEqual(blended_overall, expected_blended)
        self.assertAlmostEqual(mf["monthly"][0]["credit_per_1m_overall"], paid_overall, places=3)
        self.assertAlmostEqual(mf["monthly"][0]["blended_credit_per_1m_overall"], blended_overall, places=3)
        self.assertEqual(set(out["notes"].keys()), {
            "paid_only", "blended", "free_zero", "unknown_credit", "aux_separate", "remote_gap", "no_fx"})
        for v in out["notes"].values():
            self.assertNotIn("¥", v)

    def test_time_varying_price_regimes_split_and_monthly_trend(self):
        rows = []
        # Regime 1: Nov 1-20, rates (100, 5, 200) credits / 1M
        for i in range(60):
            rows.append(priced_record(ts_at(2026, 11, 1) + i * 7 * 3600, (100, 5, 200), sku="hy4-like",
                                      fresh=50_000 + i * 3_100, cr=80_000 + (i % 5) * 40_000,
                                      out=3_000 + (i % 7) * 1_500))
        # Regime 2: Dec 10-23, rates (150, 10, 300) -> less token per credit after Dec 10
        for i in range(60):
            rows.append(priced_record(ts_at(2026, 12, 10) + i * 5 * 3600, (150, 10, 300), sku="hy4-like",
                                      fresh=50_000 + i * 2_900, cr=80_000 + (i % 5) * 38_000,
                                      out=3_000 + (i % 7) * 1_400))
        out = compute_credit_tokens(rows, [], NOW)
        model = out["workbuddy"]["periods"]["all"]["models"][0]
        f = model["formula"]
        self.assertEqual(f["kind"], "segmented")
        self.assertLess(f["overall"]["exact_match_rate"], 0.3)
        self.assertGreaterEqual(len(f["segments"]), 2)
        self.assertIsNotNone(f["active"])
        self.assertTrue(f["active"]["interval_only"])
        self.assertAlmostEqual(f["active"]["credit_per_1m"]["fresh_input"], 150, delta=0.2)
        self.assertAlmostEqual(f["active"]["credit_per_1m"]["output"], 300, delta=0.5)
        self.assertGreaterEqual(f["active"]["tokens_per_credit"]["fresh_input"], 6600)
        self.assertLessEqual(f["active"]["tokens_per_credit"]["fresh_input"], 6700)

        months = {m["month"]: m for m in model["monthly"]}
        self.assertIn("2026-11", months)
        self.assertIn("2026-12", months)
        self.assertGreater(months["2026-11"]["paid_tokens_per_credit"], months["2026-12"]["paid_tokens_per_credit"])
        self.assertGreater(months["2026-11"]["exact_match_rate"], 0.95)
        self.assertGreater(months["2026-12"]["exact_match_rate"], 0.95)
        self.assertTrue(months["2026-11"]["fit_reliable"])
        self.assertTrue(months["2026-12"]["fit_reliable"])
        self.assertAlmostEqual(months["2026-11"]["fit_credit_per_1m"]["fresh_input"], 100, delta=0.5)
        self.assertAlmostEqual(months["2026-12"]["fit_credit_per_1m"]["fresh_input"], 150, delta=0.5)

    def test_free_only_is_free_output_never_zero_ratio(self):
        rows = []
        for i in range(40):
            oc = "0.3" if i % 2 == 0 else None
            rows.append(make_record(ts_at(2026, 12, 22, 9) + i * 120, sku="free-sku",
                                    fresh=5000, cr=10_000, out=1000, credit="0", oc=oc))
        out = compute_credit_tokens(rows, [], NOW)
        model = out["workbuddy"]["periods"]["all"]["models"][0]
        summary = out["workbuddy"]["periods"]["all"]["summary"]
        self.assertEqual(model["kind"], "free")
        self.assertIsNone(model["paid"]["tokens_per_credit"])
        self.assertIsNone(model["blended_tokens_per_credit"])
        self.assertIsNone(model["paid"]["credit_per_1m_overall"])
        self.assertIsNone(model["blended_credit_per_1m_overall"])
        self.assertIsNone(model["credit_per_1m_spread"])
        self.assertIsNone(summary["paid_tokens_per_credit"])
        self.assertIsNone(summary["paid_credit_per_1m_overall"])
        self.assertIsNone(summary["blended_credit_per_1m_overall"])
        self.assertEqual(model["free"]["requests"], 40)
        self.assertEqual(model["free"]["tokens"], 40 * 16000)
        self.assertEqual(model["free"]["original_credit_rows"], 20)
        self.assertEqual(Decimal(model["free"]["original_credit_sum"]), Decimal("6.0"))
        self.assertEqual(model["formula"]["kind"], "not_applicable")
        self.assertIsNone(model["monthly"][0]["paid_tokens_per_credit"])
        self.assertIsNone(model["monthly"][0]["credit_per_1m_overall"])
        self.assertFalse(model["monthly"][0]["fit_reliable"])
        self.assertEqual(model["monthly"][0]["pricing_tag"], "free_only")

    def test_byok_unknown_credit_never_enters_blended_or_free(self):
        t0 = ts_at(2026, 12, 22)
        # Paid SKU with 1 paid call (10 credits) + 1 free call + 1 BYOK call
        paid_row = make_record(t0, sku="mix", fresh=100_000, cr=0, out=10_000, credit="10")
        free_row = make_record(t0 + 60, sku="mix", fresh=50_000, cr=0, out=5_000, credit="0")
        byok_row = make_record(t0 + 120, sku="mix", fresh=9_000_000, cr=0, out=1_000_000, credit=None)
        pure_byok = make_record(t0 + 180, sku="custom-local:my-key", fresh=7_000_000, cr=0, out=500_000, credit=None)
        out = compute_credit_tokens([paid_row, free_row, byok_row, pure_byok], [], NOW)
        by_sku = {m["sku"]: m for m in out["workbuddy"]["periods"]["all"]["models"]}
        mix = by_sku["mix"]
        # Paid numerator = 110k tokens / 10 credits; free adds 55k to blended; BYOK 10M excluded!
        self.assertAlmostEqual(mix["paid"]["tokens_per_credit"], 11_000.0)
        self.assertAlmostEqual(mix["blended_tokens_per_credit"], 16_500.0)
        self.assertEqual(mix["unknown_credit"]["requests"], 1)
        self.assertEqual(mix["unknown_credit"]["byok_requests"], 0)
        pb = by_sku["custom-local:my-key"]
        self.assertEqual(pb["kind"], "unknown_credit")
        self.assertEqual(pb["unknown_credit"]["byok_requests"], 1)
        self.assertIsNone(pb["paid"]["tokens_per_credit"])
        summary = out["workbuddy"]["periods"]["all"]["summary"]
        self.assertEqual(summary["byok_requests"], 1)
        # Blended total = (110k + 55k + ... only explicit-credit SKUs) -> 165k / 10
        self.assertAlmostEqual(summary["blended_tokens_per_credit"], 16_500.0)

    def test_period_windows_and_future_exclusion(self):
        rows = [
            make_record(NOW - 3600, credit="1"),                    # today
            make_record(NOW - 3 * 86400, credit="1"),               # 7d
            make_record(NOW - 20 * 86400, credit="1"),              # 30d
            make_record(ts_at(2026, 1, 15), credit="1"),            # all only
            make_record(NOW + 3600, credit="99"),                   # future -> excluded
        ]
        out = compute_credit_tokens(rows, [], NOW)
        per = out["workbuddy"]["periods"]
        self.assertEqual(per["today"]["summary"]["paid_requests"], 1)
        self.assertEqual(per["7d"]["summary"]["paid_requests"], 2)
        self.assertEqual(per["30d"]["summary"]["paid_requests"], 3)
        self.assertEqual(per["all"]["summary"]["paid_requests"], 4)
        self.assertEqual(per["all"]["summary"]["paid_credits"], "4")

    def test_negative_credit_is_isolated_as_adjustment(self):
        rows = [make_record(NOW - 100, credit="5"), make_record(NOW - 50, credit="-1.5")]
        out = compute_credit_tokens(rows, [], NOW)
        s = out["workbuddy"]["periods"]["all"]["summary"]
        self.assertEqual(s["paid_requests"], 1)
        self.assertEqual(s["paid_credits"], "5")
        self.assertEqual(out["workbuddy"]["diagnostics"]["negative_credit_records"], 1)
        m = out["workbuddy"]["periods"]["all"]["models"][0]
        self.assertEqual(Decimal(m["adjustment_credits"]), Decimal("-1.5"))


class FileParsingTests(unittest.TestCase):
    def test_only_top_level_raw_usage_and_credit_usage_read(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ts_ms = int((NOW - 3600) * 1000)
            good = jsonl_line(ts_ms, credit=1.25, fresh=1000, hit=500, out=200)
            # Echo embedded inside a tool result text; must NOT double count.
            echo = {
                "type": "user", "timestamp": ts_ms + 1000, "sessionId": "s-1",
                "providerData": {"text": 'echo "rawUsage" here'},
                "toolResult": {"rawResponse": {"credit": 99.0, "prompt_tokens": 999999}},
            }
            # toolResult echo line whose providerData carries rawUsage-looking nested content:
            nested = {"type": "tool", "timestamp": ts_ms + 2000, "sessionId": "s-1",
                      "providerData": {"result": {"rawUsage": {"credit": 50, "prompt_tokens": 500}}},
                      "message": {"content": "credit-usage rawUsage"}}
            aux = {"type": "credit-usage", "timestamp": ts_ms + 3000, "sessionId": "s-1",
                   "providerData": {"credit": 0.4, "source": "generation_tool", "stageId": "secret-stage-id"}}
            other_type = {"type": "system", "timestamp": ts_ms + 4000,
                          "providerData": {"credit": 7.7, "source": "fake"}}
            lines = [good, echo, nested, aux, other_type]
            (root / "a.jsonl").write_text("\n".join(json.dumps(x) for x in lines) + "\n", encoding="utf-8")

            records, aux_recs, stats = load_workbuddy_billing(root)
            self.assertEqual(len(records), 1)
            self.assertEqual(records[0].credit, Decimal("1.25"))
            self.assertEqual(records[0].fresh, 1000)
            self.assertEqual(records[0].cache_read, 500)
            self.assertEqual(len(aux_recs), 1)
            self.assertEqual(aux_recs[0][2], Decimal("0.4"))
            self.assertEqual(aux_recs[0][1], "generation_tool")

            payload = compute_credit_tokens(records, aux_recs, NOW)
            per = payload["workbuddy"]["periods"]["all"]
            self.assertEqual(per["summary"]["paid_credits"], "1.25")
            self.assertEqual(per["aux"]["credits"], "0.4")
            # stageId / session identifiers never leak into payload
            raw_text = json.dumps(payload)
            self.assertNotIn("secret-stage-id", raw_text)
            self.assertNotIn("s-1", raw_text)

    def test_mtime_change_invalidates_file_cache(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            p = root / "a.jsonl"
            p.write_text(json.dumps(jsonl_line(int((NOW - 3600) * 1000), credit=1.0)) + "\n")
            r1, _, _ = load_workbuddy_billing(root)
            self.assertEqual(len(r1), 1)
            time.sleep(0.01)
            p.write_text("\n".join([
                json.dumps(jsonl_line(int((NOW - 3600) * 1000), credit=1.0)),
                json.dumps(jsonl_line(int((NOW - 1800) * 1000), credit=2.5)),
            ]) + "\n")
            r2, _, _ = load_workbuddy_billing(root)
            self.assertEqual(len(r2), 2)
            self.assertEqual(sum((r.credit for r in r2), Decimal(0)), Decimal("3.5"))


class ServiceAndRouteTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.projects = Path(self.tmp.name) / "projects"
        self.projects.mkdir()
        ts_ms = int((NOW - 3600) * 1000)
        (self.projects / "s.jsonl").write_text(json.dumps(jsonl_line(ts_ms, credit=3.5)) + "\n")

    def tearDown(self):
        self.tmp.cleanup()

    def test_service_never_collects_and_respects_switches_and_generation(self):
        def forbidden_collect(config, now=None):
            raise AssertionError("credit-tokens must never trigger a snapshot collection")

        svc = SnapshotService({"runtime_dir": self.tmp.name, "workbuddy_projects_dir": str(self.projects)},
                              forbidden_collect, lambda: NOW)
        with patch("agent_meter.credit_tokens.load_workbuddy_billing", wraps=load_workbuddy_billing) as loader:
            a = svc.credit_tokens()
            b = svc.credit_tokens()
            self.assertEqual(a["workbuddy"]["status"], "available")
            self.assertEqual(loader.call_count, 1, "second read within TTL is cached")

            svc.set_preferences({"disabled_sources": ["workbuddy"], "low_resource_mode": False,
                                 "skip_ledgers_low_resource": []})
            c = svc.credit_tokens()
            self.assertEqual(c["workbuddy"]["status"], "disabled")
            self.assertEqual(c["workbuddy"]["reason"], "disabled_by_source_switch")
            self.assertEqual(loader.call_count, 1, "disabled switch must not read WorkBuddy files")

            svc.set_preferences({"disabled_sources": [], "low_resource_mode": True,
                                 "skip_ledgers_low_resource": ["workbuddy"]})
            d = svc.credit_tokens()
            self.assertEqual(d["workbuddy"]["status"], "skipped_low_resource")
            self.assertEqual(loader.call_count, 1)

            svc.set_preferences({"disabled_sources": [], "low_resource_mode": False,
                                 "skip_ledgers_low_resource": []})
            e = svc.credit_tokens()
            self.assertEqual(e["workbuddy"]["status"], "available")
            self.assertEqual(loader.call_count, 2, "re-enabling invalidates cached projection")

    def test_missing_projects_dir_degrades_with_code(self):
        svc = SnapshotService({"runtime_dir": self.tmp.name,
                               "workbuddy_projects_dir": str(self.projects / "missing")},
                              lambda c, now=None: (_ for _ in ()).throw(AssertionError("no collect")),
                              lambda: NOW)
        out = svc.credit_tokens()
        self.assertEqual(out["workbuddy"]["status"], "not_found")
        self.assertEqual(out["workbuddy"]["reason"], "workbuddy_projects_not_found")
        self.assertEqual(out["workbuddy"]["periods"]["all"]["models"], [])

    def test_http_route_auth_query_and_projection_only(self):
        token = load_or_create_token(Path(self.tmp.name) / "api.token")

        def forbidden_collect(config, now=None):
            raise AssertionError("credit-tokens route must never collect")

        svc = SnapshotService({"runtime_dir": self.tmp.name, "workbuddy_projects_dir": str(self.projects)},
                              forbidden_collect, lambda: NOW)
        server = make_server(svc, token, 0)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        base = "http://127.0.0.1:" + str(server.server_address[1])
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        try:
            with self.assertRaises(urllib.error.HTTPError) as ctx:
                opener.open(base + "/v1/credit-tokens", timeout=3)
            self.assertEqual(ctx.exception.code, 401)
            ctx.exception.close()

            with self.assertRaises(urllib.error.HTTPError) as ctx:
                opener.open(urllib.request.Request(base + "/v1/credit-tokens?period=all",
                                                   headers={"Authorization": "Bearer " + token}), timeout=3)
            self.assertEqual(ctx.exception.code, 400)
            self.assertEqual(json.load(ctx.exception)["error"], "unsupported_query")
            ctx.exception.close()

            with opener.open(urllib.request.Request(base + "/v1/credit-tokens",
                                                    headers={"Authorization": "Bearer " + token}), timeout=3) as r:
                self.assertEqual(r.status, 200)
                payload = json.load(r)
            self.assertEqual(payload["schema"], 1)
            self.assertEqual(payload["workbuddy"]["status"], "available")
            self.assertEqual(payload["workbuddy"]["periods"]["all"]["summary"]["paid_credits"], "3.5")
            self.assertFalse(payload["currency_conversion"])
        finally:
            server.shutdown()
            server.server_close()
            thread.join()


if __name__ == "__main__":
    unittest.main()
