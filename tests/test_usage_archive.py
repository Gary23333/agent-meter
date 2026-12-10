import json
import tempfile
import unittest
from unittest import mock

from agent_meter import usage_archive, sync_store, sync_usage
from agent_meter.export_data import export_all_payload
from agent_meter.model import SourceError, source, timestamp
from agent_meter.sync_payload import build_payload, parse_payload

NOW = 1795000000
DEVICE = "a" * 32


def token_snapshot(total=100, semantics="v1", observed=NOW, model="gpt-test"):
    src = source("codex", "local_session_history", observed)
    src["metrics"]["tokens"] = {"status": "available", "reason": None, "value": {
        "coverage": semantics,
        "daily_models": [{"date": "2026-11-01", "app": "codex", "model": model,
                          "requests": 2, "fresh_input": 0, "output": total, "reasoning": 0,
                          "cache_read": 0, "cache_write": 0, "total_tokens": total}],
    }}
    return {"collected_at": timestamp(observed), "sources": [src]}


def media_snapshot(images=4, credits=8.5, observed=NOW):
    codex = source("codex", "account", observed)
    codex["metrics"]["image_generation"] = {"status": "available", "reason": None, "value": {
        "currency": "USD", "daily_buckets": [{"date": "2026-11-01", "images": images,
                                               "estimated_cost": images / 10}]}}
    qoder = source("qoder", "account", observed)
    qoder["metrics"]["credits"] = {"status": "available", "reason": None, "value": {"usage": {
        "daily_buckets": [{"date": "2026-11-01", "credits": credits, "requests": 3}]}}}
    return {"collected_at": timestamp(observed), "sources": [codex, qoder]}


class ArchiveTests(unittest.TestCase):
    def test_same_semantics_never_shrinks_and_restores_only_the_difference(self):
        with tempfile.TemporaryDirectory() as home:
            usage_archive.observe_snapshot(home, token_snapshot(100))
            usage_archive.observe_snapshot(home, token_snapshot(40, observed=NOW + 10))
            archived = usage_archive.local_sections(home, DEVICE)["rows"]
            self.assertEqual(archived[0]["total_tokens"], 100)
            restored = usage_archive.restored_sections(home, token_snapshot(40), DEVICE)["rows"]
            self.assertEqual(len(restored), 1)
            self.assertEqual(restored[0]["total_tokens"], 60)
            self.assertEqual(restored[0]["unclassified"], 60)
            self.assertEqual(restored[0]["output"], 0)

    def test_changed_semantics_allow_a_real_correction(self):
        with tempfile.TemporaryDirectory() as home:
            usage_archive.observe_snapshot(home, token_snapshot(100))
            usage_archive.observe_snapshot(home, token_snapshot(40, semantics="v2", observed=NOW + 10))
            archived = usage_archive.local_sections(home, DEVICE)["rows"]
            self.assertEqual(archived[0]["total_tokens"], 40)
            self.assertEqual(usage_archive.restored_sections(home, token_snapshot(40, semantics="v2"), DEVICE)["rows"], [])

    def test_a_deleted_source_is_restored_in_full(self):
        with tempfile.TemporaryDirectory() as home:
            usage_archive.observe_snapshot(home, token_snapshot(100))
            restored = usage_archive.restored_sections(home, {"sources": []}, DEVICE)["rows"]
            self.assertEqual(len(restored), 1)
            self.assertEqual(restored[0]["total_tokens"], 100)
            self.assertEqual(restored[0]["output"], 100)
            self.assertEqual(restored[0]["device"], DEVICE)

    def test_remote_and_local_buckets_stay_independent(self):
        record = parse_payload(build_payload(token_snapshot(100), DEVICE, now=NOW))
        with tempfile.TemporaryDirectory() as home:
            usage_archive.observe_snapshot(home, token_snapshot(40))
            usage_archive.merge_payload(home, record, own=False)
            usage_archive.merge_payload(home, record, own=True)
            self.assertEqual(usage_archive.local_sections(home)["rows"][0]["total_tokens"], 100)
            self.assertEqual(usage_archive.remote_sections(home, DEVICE, "rows")[0]["total_tokens"], 100)
            usage_archive.reset_remote(home)
            self.assertFalse(usage_archive.has_remote_archive(home, DEVICE))
            self.assertEqual(usage_archive.local_sections(home)["rows"][0]["total_tokens"], 100)

    def test_images_and_credits_restore_missing_and_reduced_values(self):
        with tempfile.TemporaryDirectory() as home:
            usage_archive.observe_snapshot(home, media_snapshot())
            restored = usage_archive.restored_sections(home, media_snapshot(images=1, credits=2), DEVICE)
            self.assertEqual(restored["images"][0]["images"], 3)
            self.assertEqual(restored["credits"][0]["credits"], 6.5)
            missing = usage_archive.restored_sections(home, {"sources": []}, DEVICE)
            self.assertEqual(missing["images"][0]["images"], 4)
            self.assertEqual(missing["credits"][0]["credits"], 8.5)

    def test_seed_is_a_one_time_migration(self):
        with tempfile.TemporaryDirectory() as home:
            usage_archive.seed_snapshot(home, token_snapshot(100))
            usage_archive.observe_snapshot(home, token_snapshot(120, observed=NOW + 1))
            usage_archive.seed_snapshot(home, token_snapshot(80))
            self.assertEqual(usage_archive.local_sections(home)["rows"][0]["total_tokens"], 120)

    def test_status_reports_the_archive_range(self):
        with tempfile.TemporaryDirectory() as home:
            usage_archive.observe_snapshot(home, token_snapshot())
            status = usage_archive.status(home)
            self.assertEqual(status["token_rows"], 1)
            self.assertEqual(status["oldest_day"], "2026-11-01")
            self.assertEqual(status["newest_day"], "2026-11-01")


    def test_remote_archive_replaces_smaller_live_rows_without_double_counting(self):
        with tempfile.TemporaryDirectory() as home:
            for total in (100, 40):
                record = parse_payload(build_payload(token_snapshot(total), DEVICE, now=NOW))
                sync_store.replace_device(home, record, "f" * 32)
            store = sync_store.load_store(home)
            self.assertEqual(store["devices"][DEVICE]["rows"][0]["total_tokens"], 40)
            usage = sync_usage.usage_periods(store, home, NOW)
            self.assertEqual(usage["periods"]["all"]["totals"]["total_tokens"], 100)

    def test_all_device_export_contains_the_local_archive_delta_once(self):
        with tempfile.TemporaryDirectory() as home:
            usage_archive.observe_snapshot(home, token_snapshot(100))
            sync_store.set_local_device(home, DEVICE)
            store = sync_store.load_store(home)
            exported = export_all_payload(token_snapshot(40), store, NOW, home)
            rows = [row for row in exported["usage_daily"] if row["device"] == "local"]
            self.assertEqual(sum(row["total_tokens"] for row in rows), 100)
            self.assertEqual(sorted(row["total_tokens"] for row in rows), [40, 60])

    def test_damaged_archive_is_backed_up_before_rewrite(self):
        with tempfile.TemporaryDirectory() as home:
            from pathlib import Path
            path = Path(home) / usage_archive.STORE_NAME
            path.write_text("{damaged")
            usage_archive.observe_snapshot(home, token_snapshot(100))
            backup = Path(home) / "usage-archive-damaged.json"
            self.assertEqual(backup.read_text(), "{damaged")
            self.assertIsNone(usage_archive.read_error(home))
            self.assertEqual(usage_archive.local_sections(home)["rows"][0]["total_tokens"], 100)

    def test_archive_file_is_private(self):
        with tempfile.TemporaryDirectory() as home:
            usage_archive.observe_snapshot(home, token_snapshot())
            from pathlib import Path
            mode = (Path(home) / usage_archive.STORE_NAME).stat().st_mode & 0o777
            self.assertEqual(mode, 0o600)


class PayloadArchiveTests(unittest.TestCase):
    def test_complete_archive_survives_the_compatibility_row_cap(self):
        archive = {"rows": [], "images": [], "credits": []}
        for day in ("2026-11-01", "2026-11-02"):
            archive["rows"].extend(build_payload(token_snapshot(), DEVICE, now=NOW)["usage"])
            archive["rows"][-1]["date"] = day
        with mock.patch("agent_meter.sync_payload.MAX_ROWS", 1):
            payload = build_payload(token_snapshot(), DEVICE, now=NOW, archive=archive)
        self.assertEqual(len(payload["usage"]), 1)
        record = parse_payload(payload)
        self.assertEqual(len(record["archive"]["rows"]), 2)
        self.assertEqual([row["date"] for row in record["archive"]["rows"]], ["2026-11-01", "2026-11-02"])

    def test_old_payload_seeds_an_archive(self):
        payload = build_payload(token_snapshot(), DEVICE, now=NOW)
        record = parse_payload(payload)
        self.assertEqual(record["archive"]["rows"], record["rows"])

    def test_archive_checksum_is_enforced(self):
        archive = usage_archive.local_sections  # keep the test imports explicit
        with tempfile.TemporaryDirectory() as home:
            usage_archive.observe_snapshot(home, token_snapshot())
            payload = build_payload(token_snapshot(), DEVICE, now=NOW,
                                    archive=usage_archive.local_sections(home, DEVICE))
        payload["usage_archive"]["sha256"] = "0" * 64
        with self.assertRaises(SourceError) as caught:
            parse_payload(payload)
        self.assertEqual(caught.exception.code, "invalid_sync_archive")

    def test_oversized_payload_is_refused_instead_of_truncated(self):
        with tempfile.TemporaryDirectory() as home:
            usage_archive.observe_snapshot(home, token_snapshot())
            archive = usage_archive.local_sections(home, DEVICE)
            with mock.patch("agent_meter.sync_payload.MAX_PAYLOAD_BYTES", 1):
                with self.assertRaises(SourceError) as caught:
                    build_payload(token_snapshot(), DEVICE, now=NOW, archive=archive)
            self.assertEqual(caught.exception.code, "sync_archive_too_large")
            self.assertEqual(usage_archive.local_sections(home)["rows"][0]["total_tokens"], 100)


if __name__ == "__main__":
    unittest.main()
