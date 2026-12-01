import tempfile
import unittest
from datetime import datetime

from agent_meter import sync_usage
from agent_meter.model import DISPLAY_ZONE, period_bounds

NOW = 1795082400  # 2026-11-19 18:00 Asia/Shanghai
LOCAL = "a" * 32
REMOTE = "b" * 32


def row(date, model="glm-5.3", tokens=10, app="codex", device=REMOTE):
    return {"date": date, "app": app, "model": model, "device": device,
            "requests": 2, "fresh_input": 1, "output": 2, "reasoning": 3,
            "cache_read": 4, "cache_write": 0, "total_tokens": tokens}


class UsageTests(unittest.TestCase):
    def store(self, rows):
        return {"schema": 1, "local_device": LOCAL,
                "devices": {REMOTE: {"rows": rows, "quota": [], "cards": {}}}}

    def test_periods_window_and_exclude_this_machine(self):
        rows = [row("2026-11-19"), row("2026-11-14"), row("2026-10-25"), row("2026-09-01")]
        rows.append(row("2026-11-19", device=LOCAL))
        store = self.store(rows)
        store["devices"][LOCAL] = {"rows": [row("2026-11-19", tokens=999, device=LOCAL)]}
        with tempfile.TemporaryDirectory() as home:
            usage = sync_usage.usage_periods(store, home, NOW)
        self.assertEqual(usage["device_count"], 1)
        self.assertEqual(usage["periods"]["today"]["totals"]["total_tokens"], 10)
        self.assertEqual(usage["periods"]["7d"]["totals"]["total_tokens"], 20)
        self.assertEqual(usage["periods"]["30d"]["totals"]["total_tokens"], 30)
        self.assertEqual(usage["periods"]["all"]["totals"]["total_tokens"], 40)
        self.assertEqual(usage["periods"]["today"]["device_count"], 1)

    def test_groups_and_cost_use_the_local_price_table(self):
        with tempfile.TemporaryDirectory() as home:
            usage = sync_usage.usage_periods(self.store([row("2026-11-19")]), home, NOW)
        today = usage["periods"]["today"]
        self.assertEqual([g["app"] + "|" + g["model"] for g in today["groups"]], ["codex|glm-5.3"])
        self.assertEqual(today["groups"][0]["source"], "sync")
        self.assertIsNotNone(today["cost"])
        self.assertEqual(today["cost"]["unit"], "USD")
        self.assertGreater(float(today["cost"]["amount"]), 0)

    def test_local_and_remote_share_beijing_calendar_boundaries(self):
        now = datetime(2026, 12, 1, 18, tzinfo=DISPLAY_ZONE).timestamp()
        rows = [row("2026-11-01"), row("2026-11-02"), row("2026-11-24"), row("2026-11-25"),
                row("2026-12-01"), row("2026-12-02")]
        store = self.store(rows)
        store["devices"][REMOTE]["images"] = [{"date": entry["date"], "images": 1} for entry in rows]
        with tempfile.TemporaryDirectory() as home:
            usage = sync_usage.usage_periods(store, home, now)
        for period, date, expected in (("today", "2026-12-01", 10), ("7d", "2026-11-25", 20),
                                       ("30d", "2026-11-02", 40)):
            start, end = period_bounds(now, period)
            self.assertEqual(datetime.fromtimestamp(start, DISPLAY_ZONE).isoformat(), date + "T00:00:00+08:00")
            self.assertEqual(end, now)
            self.assertEqual(usage["periods"][period]["totals"]["total_tokens"], expected)
            self.assertEqual(usage["periods"][period]["images"]["count"], expected // 10)
        self.assertEqual(usage["periods"]["all"]["totals"]["total_tokens"], 50)
        self.assertEqual(usage["periods"]["all"]["images"]["count"], 5)

    def test_remote_unmatched_models_present_even_without_estimated_amount(self):
        with tempfile.TemporaryDirectory() as home:
            usage = sync_usage.usage_periods(self.store([row("2026-11-19", model="unpriced-remote-test")]), home, NOW)
        self.assertIsNone(usage["periods"]["today"]["cost"])
        self.assertEqual(usage["periods"]["today"]["unmatched_models"], ["unpriced-remote-test"])

    def test_bounded_windows_follow_the_local_snapshot_but_all_keeps_newer_peers(self):
        now = datetime(2026, 12, 2, 0, 5, tzinfo=DISPLAY_ZONE).timestamp()
        snapshot_at = datetime(2026, 12, 1, 23, 55, tzinfo=DISPLAY_ZONE).timestamp()
        store = self.store([row("2026-11-02"), row("2026-11-25"), row("2026-12-01"), row("2026-12-02")])
        with tempfile.TemporaryDirectory() as home:
            usage = sync_usage.usage_periods(store, home, now, snapshot_at=snapshot_at)
        self.assertEqual(usage["through_day"], "2026-12-01")
        self.assertEqual(usage["periods"]["today"]["through_day"], "2026-12-01")
        self.assertEqual(usage["periods"]["all"]["through_day"], "2026-12-02")
        self.assertEqual({period: value["totals"]["total_tokens"] for period, value in usage["periods"].items()},
                         {"today": 10, "7d": 20, "30d": 30, "all": 40})

    def test_image_only_device_is_counted_without_claiming_zero_tokens(self):
        image_device, credit_device = "c" * 32, "d" * 32
        store = self.store([row("2026-11-19")])
        store["devices"][image_device] = {"images": [{"date": "2026-11-19", "images": 3}]}
        store["devices"][credit_device] = {"credits": [{"date": "2026-11-19", "unit": "legacy", "credits": 4}]}
        with tempfile.TemporaryDirectory() as home:
            usage = sync_usage.usage_periods(store, home, NOW)
        self.assertEqual(usage["device_count"], 2)
        for window in usage["periods"].values():
            self.assertEqual(window["devices"], [REMOTE, image_device])
            self.assertEqual(window["device_count"], 2)
            by_device = {entry["device"]: entry for entry in window["by_device"]}
            self.assertEqual(by_device[REMOTE]["total_tokens"], 10)
            self.assertEqual(by_device[image_device]["images"], 3)
            self.assertIsNone(by_device[image_device]["total_tokens"])
            self.assertEqual(by_device[credit_device]["credits"]["legacy"]["credits"], 4)

    def test_projection_and_comparison_only_accept_consistent_remote_rows(self):
        good = row("2026-11-19")
        store = self.store([good, row("2026-11-00"), row("2026-11-19", device=LOCAL),
                            row("2026-11-19", device="c" * 32)])
        self.assertEqual(list(sync_usage.remote_token_rows(store)), [(REMOTE, good)])

    def test_no_remote_rows_is_none(self):
        self.assertIsNone(sync_usage.usage_periods({"schema": 1, "local_device": LOCAL, "devices": {}}, "", NOW))


if __name__ == "__main__":
    unittest.main()
