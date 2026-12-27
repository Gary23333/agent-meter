import json
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from datetime import datetime
from decimal import Decimal
from pathlib import Path
from zoneinfo import ZoneInfo

from agent_meter import collection
from agent_meter.collector import SnapshotService, coverage_matrix
from agent_meter.model import SCHEMA_VERSION, metric, source, timestamp
from agent_meter.prices import load_prices
from agent_meter.server import load_or_create_token, make_server
from agent_meter.sync_store import load_store, replace_device, set_local_device
from agent_meter.usage_archive import merge_payload
from agent_meter.year_summary import compute_year_summary

ZONE = ZoneInfo("Asia/Shanghai")
NOW = datetime(2026, 12, 23, 12, 0, tzinfo=ZONE).timestamp()
DAY = 86400


def epoch(year, month, day, hour=12):
    return datetime(year, month, day, hour, 0, tzinfo=ZONE).timestamp()


def row(date, model, tokens, app=None, requests=1, **fields):
    out = {"date": date, "model": model, "total_tokens": tokens, "requests": requests,
           "fresh_input": fields.get("fresh_input", tokens), "output": fields.get("output", 0),
           "reasoning": fields.get("reasoning", 0), "cache_read": fields.get("cache_read", 0),
           "cache_write": fields.get("cache_write", 0)}
    if app is not None:
        out["app"] = app
    return out


def tokens_source(sid, rows=None, buckets=None, periods=True):
    value = {"periods": {"all": {"totals": {"total_tokens": 1}}}} if periods else {}
    if rows is not None:
        value["daily_models"] = rows
    if buckets is not None:
        value["daily_buckets"] = buckets
    return {"id": sid, "metrics": {"tokens": {"status": "available", "value": value}}}


def image_source(buckets, status="available", currency="USD"):
    return {"id": "codex_images", "metrics": {"image_generation": {
        "status": status, "value": {"currency": currency, "daily_buckets": buckets}}}}


def summary(snapshot, table=None, runtime=None, store=None, now=NOW, year=2026):
    return compute_year_summary(snapshot, table, runtime, store or {"devices": {}}, now, year=year)


class LocalSourceTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.table = load_prices(self.tmp.name, "CNY")

    def tearDown(self):
        self.tmp.cleanup()

    def test_local_sources_filter_year_skip_codexbar_and_report_gaps(self):
        snapshot = {"sources": [
            tokens_source("codex", [row("2026-01-05", "gpt-5.3-codex", 120000),
                                    row("2025-12-31", "gpt-5.3-codex", 999)],
                          buckets=[{"date": "2026-01-05", "tokens": 999}]),
            tokens_source("gemini", buckets=[{"date": "2026-02-01", "tokens": 300}]),
            tokens_source("codexbar:claude", [row("2026-01-06", "claude-opus-4-8", 777)]),
            tokens_source("imported_history", [row("2026-01-07", "glm-5.3-flash", 40, app="claude")]),
            tokens_source("mystery", periods=True),
        ]}
        out = summary(snapshot, self.table, self.tmp.name)
        self.assertEqual(out["totals"]["tokens"], 120340)
        self.assertEqual(out["scope"], "all_devices")
        self.assertEqual(out["basis"], "daily_rollup_base_price_no_peak_split")
        self.assertEqual(out["timezone"], "Asia/Shanghai")
        self.assertEqual(out["through_day"], "2026-12-23")
        self.assertEqual([d["date"] for d in out["daily"]], ["2026-01-05", "2026-01-07", "2026-02-01"])
        self.assertEqual(out["totals"]["active_days"], 3)
        self.assertEqual(out["totals"]["app_count"], 3)
        self.assertEqual(out["notes"]["sources_without_daily_detail"], ["mystery"])
        # daily_buckets is only a fallback: it must not double the daily_models total.
        apps = {entry["app"]: entry["tokens"] for entry in out["by_app"]}
        self.assertEqual(apps, {"codex": 120000, "gemini": 300, "claude": 40})
        self.assertEqual(out["daily"][0]["tokens"], 120000)
        # A bucket row has no model, so it stays unpriced and marks the cost as a lower bound.
        self.assertEqual(out["notes"]["unpriced_models"], ["unknown"])
        self.assertTrue(out["totals"]["cost_is_lower_bound"])
        self.assertGreater(out["totals"]["cost_cny"], 0.0)

    def test_empty_data_is_all_zero_with_null_peaks(self):
        out = summary({"sources": []}, self.table, self.tmp.name)
        self.assertEqual(out["totals"]["tokens"], 0)
        self.assertEqual(out["totals"]["cost_cny"], 0.0)
        self.assertEqual(out["totals"]["days_in_year"], 365)
        self.assertEqual(out["daily"], [])
        self.assertEqual(len(out["monthly"]), 12)
        self.assertTrue(all(m["tokens"] == 0 and m["active_days"] == 0 for m in out["monthly"]))
        for key in ("best_day", "best_cost_day", "best_month", "longest_streak"):
            self.assertIsNone(out["peaks"][key])
        self.assertEqual(out["peaks"]["avg_tokens_per_active_day"], 0.0)
        self.assertEqual(out["peaks"]["avg_cost_per_active_day"], 0.0)
        self.assertIsNone(out["totals"]["cache_hit_rate"])

    def test_cost_estimation_and_unpriced_models(self):
        priced_rows = [
            row("2026-02-10", "gpt-5.3-codex", 1590, fresh_input=1000, output=200,
                reasoning=50, cache_read=300, cache_write=40),
            row("2026-02-11", "claude-opus-4-8", 600, fresh_input=500, output=100),
        ]
        snapshot = {"sources": [tokens_source("codex", priced_rows)]}
        out = summary(snapshot, self.table, self.tmp.name)
        expected = Decimal(0)
        expected_models = {}
        for raw in priced_rows:
            pattern = self.table.match(raw["model"])
            self.assertIsNotNone(pattern)
            amount = self.table.cost_for(raw, pattern)
            expected += amount
            expected_models[raw["model"]] = expected_models.get(raw["model"], Decimal(0)) + amount
        self.assertEqual(out["totals"]["cost_cny"], round(float(expected), 2))
        self.assertFalse(out["totals"]["cost_is_lower_bound"])
        self.assertEqual(out["notes"]["unpriced_models"], [])
        for entry in out["by_model"]:
            self.assertEqual(entry["cost_cny"], round(float(expected_models[entry["model"]]), 2))

        # A USD table is converted with table.fx_rate.
        usd = load_prices(self.tmp.name)
        self.assertEqual(usd.currency, "USD")
        usd_raw = Decimal(0)
        for raw in priced_rows:
            usd_raw += usd.cost_for(raw, usd.match(raw["model"]))
        usd_expected = usd_raw * Decimal(str(usd.fx_rate))
        usd_out = summary(snapshot, usd, self.tmp.name)
        self.assertEqual(usd_out["totals"]["cost_cny"], round(float(usd_expected), 2))

        # An unmatched model with tokens makes the total a lower bound.
        unpriced = {"sources": [tokens_source("codex", priced_rows + [
            {"date": "2026-02-12", "model": "totally-unpriced-model", "total_tokens": 10}])]}
        out2 = summary(unpriced, self.table, self.tmp.name)
        self.assertEqual(out2["notes"]["unpriced_models"], ["totally-unpriced-model"])
        self.assertTrue(out2["totals"]["cost_is_lower_bound"])
        self.assertEqual(out2["totals"]["cost_cny"], round(float(expected), 2))

    def test_restored_archive_and_remote_rows_add_up(self):
        snapshot = {"sources": [tokens_source("codex", [
            row("2026-03-02", "gpt-5.3-codex", 50, fresh_input=40, output=10),
        ])]}
        archive_row = {"date": "2026-03-01", "app": "claude", "model": "claude-opus-4-8",
                       "requests": 2, "fresh_input": 100, "output": 50, "reasoning": 0,
                       "cache_read": 0, "cache_write": 0, "total_tokens": 150}
        merge_payload(self.tmp.name, {"rows": [archive_row]}, own=True)
        peer = "b" * 32
        set_local_device(self.tmp.name, "local-device")
        replace_device(self.tmp.name, {"device": peer, "rows": [
            {"date": "2026-03-03", "app": "dsh", "model": "gpt-5.3-codex", "requests": 1,
             "fresh_input": 50, "output": 10, "reasoning": 0, "cache_read": 0, "cache_write": 0,
             "total_tokens": 60},
            {"date": "2025-03-03", "app": "dsh", "model": "gpt-5.3-codex", "requests": 1,
             "total_tokens": 500},
        ]}, local_device="local-device")
        store = load_store(self.tmp.name)
        out = summary(snapshot, self.table, self.tmp.name, store)
        self.assertEqual(out["totals"]["tokens"], 260)
        self.assertEqual(out["totals"]["requests"], 4)
        self.assertEqual(out["notes"]["has_synced_devices"], True)
        self.assertEqual(out["notes"]["includes_restored"], True)
        self.assertEqual(out["totals"]["device_count"], 2)
        self.assertEqual([d["date"] for d in out["daily"]],
                         ["2026-03-01", "2026-03-02", "2026-03-03"])
        apps = {entry["app"]: entry["tokens"] for entry in out["by_app"]}
        self.assertEqual(apps, {"claude": 150, "codex": 50, "deepseek_harness": 60})

    def test_images_include_local_restored_and_remote(self):
        src = {"id": "codex_images", "metrics": {"image_generation": {
            "status": "available", "value": {"daily_buckets": [
                {"date": "2026-04-01", "images": 3}, {"date": "2025-04-01", "images": 99}]}}}}
        snapshot = {"sources": [src]}
        merge_payload(self.tmp.name, {"images": [
            {"date": "2026-04-02", "app": "codex", "images": 2}]}, own=True)
        peer = "c" * 32
        set_local_device(self.tmp.name, "local-device")
        replace_device(self.tmp.name, {"device": peer, "images": [
            {"date": "2026-04-03", "app": "codex", "images": 1}]}, local_device="local-device")
        out = summary(snapshot, self.table, self.tmp.name, load_store(self.tmp.name))
        self.assertEqual(out["totals"]["images"], 6)
        self.assertEqual({d["date"]: d["images"] for d in out["daily"]},
                         {"2026-04-01": 3, "2026-04-02": 2, "2026-04-03": 1})


class ImageStatsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.table = load_prices(self.tmp.name, "CNY")

    def tearDown(self):
        self.tmp.cleanup()

    def test_monthly_images_and_image_stats_cover_image_only_days_and_ties(self):
        local_buckets = [
            {"date": "2026-01-10", "images": 2, "estimated_cost": "0.10"},
            {"date": "2026-01-12", "images": 5, "estimated_cost": "0.20"},
            {"date": "2026-02-14", "images": 5, "estimated_cost": "0.30"},
            {"date": "2025-12-31", "images": 50, "estimated_cost": "9.99"},
        ]
        snapshot = {
            "exchange_rate": {"usd_cny": "7.2"},
            "sources": [
                tokens_source("codex", [row("2026-01-10", "gpt-5.3-codex", 100),
                                        row("2026-03-05", "gpt-5.3-codex", 200)]),
                image_source(local_buckets, currency="CNY"),
            ],
        }
        merge_payload(self.tmp.name, {"images": [
            {"date": "2026-02-15", "app": "codex", "images": 1}]}, own=True)
        peer = "d" * 32
        set_local_device(self.tmp.name, "local-device")
        replace_device(self.tmp.name, {"device": peer, "images": [
            {"date": "2026-05-20", "app": "codex", "images": 4},
            {"date": "2025-05-20", "app": "codex", "images": 40},
        ]}, local_device="local-device")
        out = summary(snapshot, self.table, self.tmp.name, load_store(self.tmp.name))

        self.assertEqual(out["totals"]["images"], 17)
        self.assertEqual(out["totals"]["tokens"], 300)
        self.assertEqual(len(out["monthly"]), 12)
        expected_monthly = {f"2026-{month:02d}": 0 for month in range(1, 13)}
        expected_monthly.update({"2026-01": 7, "2026-02": 6, "2026-05": 4})
        self.assertEqual({m["month"]: m["images"] for m in out["monthly"]}, expected_monthly)
        self.assertTrue(all(isinstance(m["images"], int) for m in out["monthly"]))
        self.assertEqual(out["monthly"][0]["tokens"], 100)
        self.assertEqual(out["monthly"][1]["tokens"], 0)

        stats = out["image_stats"]
        self.assertEqual(stats["count"], 17)
        self.assertEqual(stats["cost_cny"], 0.6)
        self.assertEqual(stats["days"], 5)
        self.assertEqual(out["totals"]["active_days"], 6)
        self.assertEqual(stats["avg_per_active_day"], round(17 / 6, 2))
        self.assertEqual(stats["best_day"], {"date": "2026-01-12", "images": 5})
        self.assertEqual(stats["monthly"], [{"month": m["month"], "images": m["images"]}
                                            for m in out["monthly"]])
        self.assertEqual(stats["basis"], "codex_image_files_local_cost_synced_counts")

    def test_image_cost_usd_rate_cny_and_year_filter(self):
        usd_snapshot = {
            "exchange_rate": {"usd_cny": "7.2"},
            "sources": [image_source([
                {"date": "2026-03-01", "images": 2, "estimated_cost": "0.50"},
                {"date": "2026-12-31", "images": 1, "estimated_cost": "0.125"},
                {"date": "2025-12-31", "images": 9, "estimated_cost": "100"},
                {"date": "2027-01-01", "images": 9, "estimated_cost": "100"},
            ], currency="USD")],
        }
        out = summary(usd_snapshot, self.table, self.tmp.name)
        self.assertEqual(out["image_stats"]["cost_cny"], 4.5)
        self.assertEqual(out["image_stats"]["count"], 3)
        self.assertEqual(out["totals"]["images"], 3)

        # Without a snapshot quote, USD falls back to the shared FX fallback rate.
        usd_snapshot.pop("exchange_rate")
        out_fallback = summary(usd_snapshot, self.table, self.tmp.name)
        self.assertEqual(out_fallback["image_stats"]["cost_cny"],
                         round(float(Decimal("0.625") * Decimal("7.25")), 2))

        for status in ("available", "partial", "stale"):
            with self.subTest(status=status):
                cny = {"sources": [image_source([
                    {"date": "2026-05-01", "images": 1, "estimated_cost": "3.456"},
                    {"date": "2026-05-02", "images": 2, "estimated_cost": "1.234"},
                    {"date": "2025-05-01", "images": 9, "estimated_cost": "99"},
                ], status=status, currency="CNY")]}
                out_cny = summary(cny, self.table, self.tmp.name)
                self.assertEqual(out_cny["image_stats"]["cost_cny"], 4.69)

    def test_image_cost_none_when_unpriced_while_counts_still_aggregate(self):
        merge_payload(self.tmp.name, {"images": [
            {"date": "2026-06-01", "app": "codex", "images": 2}]}, own=True)
        peer = "e" * 32
        set_local_device(self.tmp.name, "local-device")
        replace_device(self.tmp.name, {"device": peer, "images": [
            {"date": "2026-06-02", "app": "codex", "images": 3}]}, local_device="local-device")
        store = load_store(self.tmp.name)

        no_local = summary({"sources": []}, self.table, self.tmp.name, store)
        stats = no_local["image_stats"]
        self.assertEqual(stats["count"], 5)
        self.assertEqual(no_local["totals"]["images"], 5)
        self.assertIsNone(stats["cost_cny"])
        self.assertEqual(stats["days"], 2)
        self.assertEqual(stats["best_day"], {"date": "2026-06-02", "images": 3})
        self.assertEqual(no_local["monthly"][5]["images"], 5)

        for status in ("not_provided", "unavailable"):
            with self.subTest(status=status):
                snap = {"sources": [image_source([
                    {"date": "2026-06-03", "images": 99, "estimated_cost": "99"}
                ], status=status)]}
                out = summary(snap, self.table, self.tmp.name, store)
                self.assertIsNone(out["image_stats"]["cost_cny"])
                self.assertEqual(out["image_stats"]["count"], 5)

        bad_value = {"sources": [{"id": "codex_images", "metrics": {"image_generation": {
            "status": "available", "value": None}}}]}
        out_bad = summary(bad_value, self.table, self.tmp.name, store)
        self.assertIsNone(out_bad["image_stats"]["cost_cny"])
        self.assertEqual(out_bad["image_stats"]["count"], 5)

        for buckets in ([], [{"date": "2025-06-01", "images": 4, "estimated_cost": "4"}]):
            out_empty = summary({"sources": [image_source(buckets, currency="CNY")]},
                                self.table, self.tmp.name, store)
            self.assertIsNone(out_empty["image_stats"]["cost_cny"])
            self.assertEqual(out_empty["image_stats"]["count"], 5)

        zero_cost = {"sources": [image_source([
            {"date": "2026-07-01", "images": 2, "estimated_cost": "0"}])]}
        out_zero = summary(zero_cost, self.table, None)
        self.assertIsNotNone(out_zero["image_stats"]["cost_cny"])
        self.assertEqual(out_zero["image_stats"]["cost_cny"], 0.0)
        self.assertEqual(out_zero["image_stats"]["count"], 2)

    def test_image_stats_empty_defaults(self):
        out = summary({"sources": []}, self.table, self.tmp.name)
        self.assertEqual(out["totals"]["images"], 0)
        self.assertTrue(all(m["images"] == 0 for m in out["monthly"]))
        stats = out["image_stats"]
        self.assertEqual(stats["count"], 0)
        self.assertIsNone(stats["cost_cny"])
        self.assertEqual(stats["days"], 0)
        self.assertEqual(stats["avg_per_active_day"], 0.0)
        self.assertIsNone(stats["best_day"])
        self.assertEqual(stats["monthly"], [{"month": f"2026-{m:02d}", "images": 0}
                                            for m in range(1, 13)])
        self.assertEqual(stats["basis"], "codex_image_files_local_cost_synced_counts")


class ShapeAndPeakTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.table = load_prices(self.tmp.name, "CNY")

    def tearDown(self):
        self.tmp.cleanup()

    def test_monthly_streak_peaks_and_averages(self):
        snapshot = {"sources": [tokens_source("codex", [
            row("2026-01-01", "gpt-5.3-codex", 100),
            row("2026-01-02", "gpt-5.3-codex", 200),
            row("2026-01-04", "gpt-5.3-codex", 300),
            row("2026-02-10", "gpt-5.3-codex", 1000),
        ])]}
        out = summary(snapshot, self.table, self.tmp.name)
        self.assertEqual(out["totals"]["tokens"], 1600)
        self.assertEqual(out["totals"]["requests"], 4)
        self.assertEqual(out["totals"]["active_days"], 4)
        self.assertEqual(out["totals"]["model_count"], 1)
        self.assertEqual(len(out["monthly"]), 12)
        self.assertEqual([m["month"] for m in out["monthly"]],
                         [f"2026-{month:02d}" for month in range(1, 13)])
        self.assertEqual(out["monthly"][0]["tokens"], 600)
        self.assertEqual(out["monthly"][0]["active_days"], 3)
        self.assertEqual(out["monthly"][1]["tokens"], 1000)
        self.assertEqual(out["monthly"][1]["active_days"], 1)
        self.assertEqual(out["monthly"][2]["tokens"], 0)
        peaks = out["peaks"]
        self.assertEqual(peaks["best_day"], {"date": "2026-02-10", "tokens": 1000,
                                             "cost_cny": out["daily"][-1]["cost_cny"]})
        self.assertEqual(peaks["best_cost_day"]["date"], "2026-02-10")
        self.assertEqual(peaks["best_month"]["month"], "2026-02")
        self.assertEqual(peaks["best_month"]["tokens"], 1000)
        self.assertEqual(peaks["longest_streak"], {"days": 2, "start": "2026-01-01", "end": "2026-01-02"})
        self.assertEqual(peaks["avg_tokens_per_active_day"], 400.0)
        self.assertEqual(peaks["avg_cost_per_active_day"],
                         round(out["totals"]["cost_cny"] / 4, 2))
        self.assertEqual(out["by_model"][0]["model"], "gpt-5.3-codex")
        self.assertEqual(out["by_model"][0]["app"], "codex")
        self.assertEqual(out["by_model"][0]["share"], 1.0)

    def test_by_model_sorted_desc_and_capped_at_15(self):
        rows = [row("2026-05-01", f"model-{index:02d}", index * 10) for index in range(1, 18)]
        snapshot = {"sources": [tokens_source("codex", rows)]}
        out = summary(snapshot, self.table, self.tmp.name)
        self.assertEqual(len(out["by_model"]), 15)
        tokens = [m["tokens"] for m in out["by_model"]]
        self.assertEqual(tokens, sorted(tokens, reverse=True))
        self.assertEqual(out["by_model"][0]["model"], "model-17")
        self.assertEqual(out["totals"]["model_count"], 17)

    def test_past_year_through_day_and_filters(self):
        snapshot = {"sources": [tokens_source("codex", [
            row("2025-05-01", "gpt-5.3-codex", 100), row("2026-05-01", "gpt-5.3-codex", 200)])]}
        out = summary(snapshot, self.table, self.tmp.name, year=2025)
        self.assertEqual(out["year"], 2025)
        self.assertEqual(out["totals"]["tokens"], 100)
        self.assertEqual(out["through_day"], "2025-12-31")
        self.assertEqual([d["date"] for d in out["daily"]], ["2025-05-01"])


class CollectionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.table = load_prices(self.tmp.name, "CNY")

    def tearDown(self):
        self.tmp.cleanup()

    def test_medals_and_drops_filtered_to_year(self):
        medals = [
            {"id": "life_100", "name": "百亿里程", "category_name": "累计里程", "tier": "silver",
             "symbol": "airplane", "earned": True, "earned_on": "2026-06-01"},
            {"id": "old", "name": "旧奖章", "category_name": "累计里程", "tier": "bronze",
             "symbol": "star", "earned": True, "earned_on": "2025-12-31"},
            {"id": "future", "name": "未获得", "category_name": "单日巅峰", "tier": "gold",
             "symbol": "sun", "earned": False, "earned_on": None},
        ]
        ledger = collection.empty_ledger()
        collection.record_drop(ledger, "q5_50", epoch(2025, 5, 1), "codex", "去年")
        for day in range(1, 14):
            collection.record_drop(ledger, "q5_50", epoch(2026, 3, day), "codex", f"第 {day} 天")
        collection.record_drop(ledger, "q7_full", epoch(2026, 4, 20), "codex", "用满")
        collection.save_ledger(Path(self.tmp.name) / collection.LEDGER_NAME, ledger)
        snapshot = {"collection": {
            "medals": medals,
            "stats": {"total_cards": 50, "distinct_cards": 12, "catalog_size": 16,
                      "medals_earned": 10, "medals_total": 44,
                      "lifetime_tokens": 12345, "lifetime_cost_cny": 67.891,
                      "longest_streak": 9, "active_days": 77}}}
        out = summary(snapshot, self.table, self.tmp.name)
        coll = out["collection"]
        self.assertEqual(coll["medals_earned_in_year"], [
            {"id": "life_100", "name": "百亿里程", "category_name": "累计里程", "tier": "silver",
             "symbol": "airplane", "earned_on": "2026-06-01"}])
        self.assertEqual((coll["medals_earned_total"], coll["medals_total"]), (10, 44))
        self.assertEqual(coll["cards_collected_in_year"], 14)
        self.assertEqual(coll["cards_distinct_in_year"], 2)
        self.assertEqual(coll["cards_total"], 50)
        self.assertEqual(coll["cards_distinct_total"], 12)
        self.assertEqual(coll["catalog_size"], 16)
        self.assertEqual(coll["by_rarity_in_year"],
                         {"common": 13, "rare": 0, "epic": 0, "legendary": 1, "faded": 0})
        self.assertEqual(len(coll["recent_in_year"]), 12)
        newest = coll["recent_in_year"][0]
        self.assertEqual(newest["card"], "q7_full")
        self.assertEqual(newest["name"], "七日满贯")
        self.assertEqual(newest["rarity"], "legendary")
        self.assertEqual(newest["detail"], "用满")
        self.assertEqual(newest["at"], timestamp(epoch(2026, 4, 20)))
        stamps = [entry["at"]["epoch_seconds"] for entry in coll["recent_in_year"]]
        self.assertEqual(stamps, sorted(stamps, reverse=True))
        self.assertEqual(coll["stats"],
                         {"lifetime_tokens": 12345, "lifetime_cost_cny": 67.89,
                          "longest_streak": 9, "active_days": 77})

    def test_cards_stats_alias_keys_are_accepted(self):
        snapshot = {"collection": {"stats": {"cards_total": 7, "cards_distinct_total": 3}}}
        out = summary(snapshot, self.table, self.tmp.name)
        coll = out["collection"]
        self.assertEqual(coll["cards_total"], 7)
        self.assertEqual(coll["cards_distinct_total"], 3)
        self.assertEqual(coll["catalog_size"], 16)
        self.assertEqual(coll["medals_earned_total"], 0)
        self.assertEqual(coll["medals_total"], len(collection.MEDALS))

    def test_missing_ledger_falls_back_to_snapshot_cards_first_at(self):
        snapshot = {"collection": {"cards": {
            "sp_welcome": {"count": 2, "first_at": timestamp(epoch(2026, 1, 1))},
            "q5_50": {"count": 1, "first_at": timestamp(epoch(2025, 1, 1))},
            "rc_wasted": {"count": 3, "first_at": timestamp(epoch(2026, 2, 1))},
        }}}
        out = summary(snapshot, self.table, self.tmp.name)
        coll = out["collection"]
        self.assertEqual(coll["cards_collected_in_year"], 5)
        self.assertEqual(coll["cards_distinct_in_year"], 2)
        self.assertEqual(coll["cards_total"], 6)
        self.assertEqual(coll["cards_distinct_total"], 2)
        self.assertEqual(coll["catalog_size"], 16)
        self.assertEqual(coll["by_rarity_in_year"]["rare"], 2)
        self.assertEqual(coll["by_rarity_in_year"]["faded"], 3)
        self.assertEqual(coll["recent_in_year"], [])

    def test_damaged_ledger_degrades_safely(self):
        (Path(self.tmp.name) / collection.LEDGER_NAME).write_text("{broken", encoding="utf-8")
        out = summary({"collection": {}}, self.table, self.tmp.name)
        self.assertEqual(out["collection"]["cards_collected_in_year"], 0)
        self.assertEqual(out["collection"]["cards_total"], 0)
        self.assertEqual(out["collection"]["recent_in_year"], [])

    def test_checkin_cards_from_rewards_ledger_fold_in(self):
        rewards = {"schema": 1, "accounts": {"trae_cn": {
            "days": {"2026-05-01": {"status": {"signed_in": True}, "claims": []}},
            "checked_at": epoch(2026, 5, 1)}}}
        (Path(self.tmp.name) / "rewards.json").write_text(json.dumps(rewards), encoding="utf-8")
        out = summary({"collection": {}}, self.table, self.tmp.name)
        coll = out["collection"]
        self.assertEqual(coll["cards_collected_in_year"], 1)
        self.assertEqual(coll["cards_distinct_in_year"], 1)
        self.assertEqual(coll["by_rarity_in_year"]["common"], 1)
        self.assertEqual(coll["recent_in_year"][0]["card"], "ck_daily")
        self.assertEqual(coll["recent_in_year"][0]["name"], "每日签到")


class ModelNameRankingTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.table = load_prices(self.tmp.name, "CNY")

    def tearDown(self):
        self.tmp.cleanup()

    def test_cross_app_aggregation_and_more_than_fifteen_models(self):
        rows = []
        # Shared model on two apps: 1,000 + 2,000 tokens must merge into 3,000 under one model name.
        rows.append(row("2026-03-01", "shared-model", 1000, app="claude"))
        rows.append(row("2026-03-02", "shared-model", 2000, app="codex"))
        for i in range(21):
            rows.append(row("2026-03-03", f"model-extra-{i:02d}", 100 + i, app="codex"))
        snapshot = {"sources": [tokens_source("codex", rows)]}
        # tokens_source with app field inside row: _usage_daily keeps app from row if present; force single source app if needed.
        out = summary(snapshot, self.table, self.tmp.name)
        self.assertEqual(len(out["by_model"]), 15, "legacy app-model top15 contract unchanged")
        names = {entry["model"]: entry for entry in out["by_model_name"]}
        self.assertIn("shared-model", names)
        shared = names["shared-model"]
        self.assertEqual(shared["tokens"], sum(r["total_tokens"] for r in rows if r["model"] == "shared-model"))
        self.assertEqual(out["model_ranking_summary"]["total_models"], len({r["model"] for r in rows}))
        self.assertEqual(len(out["by_model_name"]), out["model_ranking_summary"]["listed_models"])

    def test_unpriced_tokens_flagged_only_on_affected_rows(self):
        priced = [row("2026-03-01", "gpt-5.3-codex", 1000, app="codex")]
        unpriced = [dict(row("2026-03-02", "totally-unknown-xyz", 500, app="mystery"), fresh_input=500)]
        out = summary({"sources": [tokens_source("codex", priced), tokens_source("mystery", unpriced)]},
                      self.table, self.tmp.name)
        self.assertTrue(out["totals"]["cost_is_lower_bound"])
        apps = {a["app"]: a for a in out["by_app"]}
        self.assertEqual(apps["codex"]["unpriced_tokens"], 0)
        self.assertEqual(apps["mystery"]["unpriced_tokens"], 500)
        names = {m["model"]: m for m in out["by_model_name"]}
        self.assertEqual(names["gpt-5.3-codex"]["unpriced_tokens"], 0)
        self.assertEqual(names["totally-unknown-xyz"]["unpriced_tokens"], 500)
        self.assertEqual(names["totally-unknown-xyz"]["cost_cny"], 0.0)


class RouteTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.token = load_or_create_token(Path(self.tmp.name) / "api.token")
        self.now = NOW

        def collect(config, now=None):
            src = source("codex", "account", self.now)
            src["metrics"]["tokens"] = metric({"periods": {"all": {"totals": {"total_tokens": 100}}},
                                               "daily_models": [row("2026-12-20", "gpt-5.3-codex", 100)]})
            app = {"name": "Codex", "provider": "codex", "installed": True}
            return {"schema_version": SCHEMA_VERSION, "collected_at": timestamp(self.now),
                    "sources": [src], "coverage": coverage_matrix([app], [src]),
                    "coverage_summary": {"applications": 1}}

        self.service = SnapshotService({"runtime_dir": self.tmp.name}, collect, lambda: self.now)
        self.server = make_server(self.service, self.token, 0)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.url = "http://127.0.0.1:" + str(self.server.server_address[1])
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()
        self.tmp.cleanup()

    def get(self, path, auth=True):
        headers = {"Authorization": "Bearer " + self.token} if auth else {}
        return self.opener.open(urllib.request.Request(self.url + path, headers=headers), timeout=3)

    def test_year_summary_route_and_year_validation(self):
        self.service.get()
        self.service.collect_fn = lambda config, now=None: (_ for _ in ()).throw(
            AssertionError("year-summary must not collect"))
        with self.get("/v1/year-summary") as response:
            self.assertEqual(response.status, 200)
            payload = json.load(response)
        self.assertEqual(payload["schema"], 1)
        self.assertEqual(payload["year"], 2026)
        self.assertEqual(payload["timezone"], "Asia/Shanghai")
        self.assertEqual(payload["through_day"], "2026-12-23")
        self.assertEqual(payload["scope"], "all_devices")
        self.assertEqual(payload["totals"]["tokens"], 100)
        self.assertEqual(len(payload["monthly"]), 12)
        self.assertEqual([d["date"] for d in payload["daily"]], ["2026-12-20"])

        with self.get("/v1/year-summary?year=2025") as response:
            old = json.load(response)
        self.assertEqual(old["year"], 2025)
        self.assertEqual(old["totals"]["tokens"], 0)
        self.assertEqual(old["through_day"], "2025-12-31")
        self.assertEqual(old["daily"], [])

        for query in ("?year=1999", "?year=2101", "?year=abc", "?year=", "?year=2026.5"):
            with self.subTest(query=query), self.assertRaises(urllib.error.HTTPError) as ctx:
                self.get("/v1/year-summary" + query)
            self.assertEqual(ctx.exception.code, 400)
            self.assertEqual(json.load(ctx.exception)["error"], "invalid_year")
            ctx.exception.close()

        # Other routes still reject query strings.
        with self.assertRaises(urllib.error.HTTPError) as ctx:
            self.get("/v1/status?year=2026")
        self.assertEqual(ctx.exception.code, 400)
        self.assertEqual(json.load(ctx.exception)["error"], "unsupported_query")
        ctx.exception.close()


if __name__ == "__main__":
    unittest.main()
