"""Windows sync bridge against a real (local) sync server."""
import base64
import json
import os
import tempfile
import threading
import time
import unittest
import unittest.mock
from pathlib import Path

from agent_meter.sync_crypto import SyncKeys, random_identifier, random_master_key
from agent_meter.sync_payload import quota_rows
from sync_server.app import Store, make_server
from windows import sync_ops


def run(fn, request):
    out = []
    fn(request, lambda value: out.append(json.loads(value)))
    return out


def snapshot(tokens=120, day="2026-11-20"):
    return {"sources": [{
        "id": "codex",
        "metrics": {"tokens": {"status": "available", "value": {"daily_models": [{
            "date": day, "model": "gpt-5", "fresh_input": max(tokens - 20, 0),
            "output": min(tokens, 20), "reasoning": 0, "cache_read": 0,
            "cache_write": 0, "requests": 2, "total_tokens": tokens,
        }]}}},
    }]}


class ServerCase(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.env = unittest.mock.patch.dict(os.environ, {"LOCALAPPDATA": self.temp.name})
        self.env.start()
        self.addCleanup(self.env.stop)
        self.store = Store(str(Path(self.temp.name) / "sync.db"))
        self.server = make_server(self.store, 0, "127.0.0.1", ())
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self._stop)
        self.base = f"http://127.0.0.1:{self.server.server_address[1]}"

    def _stop(self):
        self.server.shutdown()
        self.thread.join(5)
        self.server.server_close()
        self.store.close()

    def request(self, space, master, device, **extra):
        value = {"base_url": self.base, "space_id": space, "device_id": device,
                 "master_key": base64.b64encode(master).decode("ascii")}
        value.update(extra)
        return value


class LocalHttpBridgeTests(ServerCase):
    def _local_server(self, calls):
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

        class Handler(BaseHTTPRequestHandler):
            def _read(self):
                length = int(self.headers.get("Content-Length") or 0)
                return json.loads(self.rfile.read(length)) if length else {}

            def _send(self, value):
                body = json.dumps(value).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_PUT(self):
                body = self._read()
                calls.append((self.command, self.path, self.headers.get("Authorization"), body))
                payload = body.get("payload") if isinstance(body, dict) else {}
                self._send({"device": payload.get("device"), "rows": 0, "stored": True})

            def do_POST(self):
                body = self._read()
                calls.append((self.command, self.path, self.headers.get("Authorization"), body))
                self._send({"reset": True})

            def log_message(self, *args):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(lambda: (server.shutdown(), thread.join(5), server.server_close()))
        return "http://127.0.0.1:%d" % server.server_address[1]

    def test_push_prebuilt_payload_and_import_via_local_http(self):
        space, master = random_identifier(), random_master_key()
        a, b = random_identifier(), random_identifier()
        self.assertEqual(run(sync_ops.create_space,
                             self.request(space, master, a))[0]["status"], "ok")
        run(lambda req, emit: sync_ops.push(req, emit, snapshot=snapshot()),
            self.request(space, master, a))
        calls = []
        local = self._local_server(calls)
        token = "x" * 64
        payload = {"device": b, "schema": 1}
        with unittest.mock.patch("windows.sync_ops.replace_device") as fallback:
            pushed = run(sync_ops.push, self.request(
                space, master, b, payload=payload, local_api_url=local, local_token=token))[0]
            self.assertEqual(pushed["imported"], [a])
            self.assertEqual(pushed["failed"], [])
            fallback.assert_not_called()
        self.assertEqual(len(calls), 1)
        method, path, auth, body = calls[0]
        self.assertEqual((method, path, auth), ("PUT", "/v1/sync/import", "Bearer " + token))
        self.assertEqual(body["local_device"], b)
        self.assertIs(body["own"], False)
        self.assertEqual(body["payload"]["device"], a)

        calls.clear()
        with unittest.mock.patch("windows.sync_ops.reset") as fallback_reset:
            result = run(sync_ops.reset_local, self.request(
                space, master, b, local_api_url=local, local_token=token))[0]
            self.assertTrue(result["reset"])
            fallback_reset.assert_not_called()
        self.assertEqual(calls[0][:3], ("POST", "/v1/sync/reset", "Bearer " + token))

    def test_prebuilt_payload_device_mismatch_and_local_url_gate(self):
        space, master = random_identifier(), random_master_key()
        a = random_identifier()
        self.assertEqual(run(sync_ops.create_space,
                             self.request(space, master, a))[0]["status"], "ok")
        with self.assertRaises(Exception):
            run(sync_ops.push, self.request(space, master, a, payload={"device": "other"}))
        token = "x" * 64
        self.assertIsNone(sync_ops._local_api(
            {"local_api_url": "https://example.com", "local_token": token}, "PUT", "/v1/sync/import", {}))
        self.assertIsNone(sync_ops._local_api(
            {"local_api_url": "http://127.0.0.1:1", "local_token": "short"}, "PUT", "/v1/sync/import", {}))


class SpaceTests(ServerCase):
    def test_create_push_pull_devices(self):
        space, master = random_identifier(), random_master_key()
        a, b = random_identifier(), random_identifier()
        self.assertEqual(run(sync_ops.create_space,
                             self.request(space, master, a))[0]["status"], "ok")
        pushed = run(lambda req, emit: sync_ops.push(req, emit, snapshot=snapshot()),
                     self.request(space, master, a))[0]
        self.assertTrue(pushed["uploaded"])
        self.assertEqual(pushed["devices"], 1)
        pulled = run(sync_ops.pull, self.request(space, master, b))[0]
        self.assertEqual(pulled["imported"], [a])
        self.assertEqual(pulled["failed"], [])
        self.assertEqual(run(sync_ops.devices, self.request(space, master, b))[0]["devices"][0]["device_id"], a)
        stored = json.loads((Path(self.temp.name) / "AgentMeter" / "synced-history.json").read_text())
        self.assertEqual(stored["local_device"], b)
        self.assertEqual(stored["devices"][a]["rows"][0]["app"], "codex")
        self.assertEqual(stored["devices"][a]["rows"][0]["total_tokens"], 120)

    def test_repeat_push_is_idempotent(self):
        space, master, a = random_identifier(), random_master_key(), random_identifier()
        sync_ops.create_space(self.request(space, master, a), lambda value: None)
        for _ in range(2):
            run(lambda req, emit: sync_ops.push(req, emit, snapshot=snapshot()),
                self.request(space, master, a))
        self.assertEqual(len(run(sync_ops.devices, self.request(space, master, a))[0]["devices"]), 1)

    def test_one_bad_blob_does_not_stop_round(self):
        space, master = random_identifier(), random_master_key()
        a, b, broken = random_identifier(), random_identifier(), random_identifier()
        sync_ops.create_space(self.request(space, master, a), lambda value: None)
        run(lambda req, emit: sync_ops.push(req, emit, snapshot=snapshot()),
            self.request(space, master, a))
        # A third device's blob is valid base64 but not this space's ciphertext.
        keys = SyncKeys(master, space)
        from agent_meter.sync_remote import SyncService
        SyncService(self.base).put(space, broken, keys.auth_token, b"x" * 64)
        pulled = run(sync_ops.pull, self.request(space, master, b))[0]
        self.assertIn(a, pulled["imported"])
        self.assertIn(broken, pulled["failed"])
        self.assertFalse(pulled["uploaded"])

    def test_remove_device_and_disconnect_clear_remote_rows(self):
        space, master = random_identifier(), random_master_key()
        a, b = random_identifier(), random_identifier()
        sync_ops.create_space(self.request(space, master, a), lambda value: None)
        for device in (a, b):
            run(lambda req, emit: sync_ops.push(req, emit, snapshot=snapshot()),
                self.request(space, master, device))
        removed = run(sync_ops.remove_device,
                      self.request(space, master, a, remote_device_id=b))[0]
        self.assertEqual(removed["removed"], b)
        listed = run(sync_ops.devices, self.request(space, master, a))[0]
        self.assertEqual([entry["device_id"] for entry in listed["devices"]], [a])
        sync_ops.reset_local(self.request(space, master, a), lambda value: None)
        stored = json.loads((Path(self.temp.name) / "AgentMeter" / "synced-history.json").read_text())
        self.assertEqual(stored["devices"], {})

    def test_wrong_base_url_is_refused(self):
        for value in ("http://example.com", "ftp://127.0.0.1", "https://user:pass@example.com"):
            with self.assertRaises(Exception):
                from agent_meter.sync_remote import validate_base_url
                validate_base_url(value)

    def test_bad_remote_device_id_is_ignored(self):
        space, master, a = random_identifier(), random_master_key(), random_identifier()
        sync_ops.create_space(self.request(space, master, a), lambda value: None)
        run(lambda req, emit: sync_ops.push(req, emit, snapshot=snapshot()),
            self.request(space, master, a))
        # A malformed row in the manifest must not reach a URL path or the UI.
        self.store.put_blob(space, "../not-a-device", b"x" * 64)
        listed = run(sync_ops.devices, self.request(space, master, a))[0]
        self.assertEqual([entry["device_id"] for entry in listed["devices"]], [a])


class PairingTests(ServerCase):
    def test_pair_hands_off_master_key_and_same_sas(self):
        space, master, a = random_identifier(), random_master_key(), random_identifier()
        events = []
        sync_ops.create_space(self.request(space, master, a), lambda value: None)
        creator = threading.Thread(target=lambda: sync_ops.pair_create(
            self.request(space, master, a), lambda value: events.append(json.loads(value))))
        creator.start()
        deadline = time.time() + 5
        while not any(event.get("event") == "code" for event in events) and time.time() < deadline:
            time.sleep(0.05)
        code = next(event["code"] for event in events if event.get("event") == "code")
        joined = []
        sync_ops.pair_join({"base_url": self.base, "code": code},
                           lambda value: joined.append(json.loads(value)))
        creator.join(10)
        final = joined[-1]
        self.assertEqual(final["event"], "joined")
        self.assertEqual(SyncKeys(base64.b64decode(final["master_key"]), final["space_id"]).master_key, master)
        self.assertEqual(final["sas"], next(event["sas"] for event in events if event.get("event") == "paired"))

    def test_bad_code(self):
        with self.assertRaises(Exception):
            sync_ops.pair_join({"base_url": self.base, "code": "12345"}, lambda value: None)


class SnapshotTests(unittest.TestCase):
    def test_daily_buckets_become_one_aggregate_row(self):
        result = {
            "history": {"WorkBuddy": {"status": "available", "value": {
                "daily_buckets": [{"date": "2026-11-19", "tokens": 42},
                                  {"date": "2026-11-20", "tokens": 8}]}}},
            "account": {"quota": {"status": "available", "value": [
                {"bucket": "codex", "window": "5h", "used_percent": 10,
                 "remaining_percent": 90, "window_minutes": 300}]}},
        }
        value = sync_ops.windows_snapshot(result)
        tokens = next(source for source in value["sources"] if source["id"] == "workbuddy")
        rows = tokens["metrics"]["tokens"]["value"]["daily_models"]
        self.assertEqual([row["model"] for row in rows], ["(all)", "(all)"])
        self.assertEqual([row["total_tokens"] for row in rows], [42, 8])
        quota = next(source for source in value["sources"] if source["id"] == "codex")
        self.assertEqual(quota["metrics"]["quota"]["value"][0]["bucket"], "codex")

    def test_model_rows_are_kept(self):
        result = {"history": {"Codex": {"status": "available", "value": {
            "daily_models": [{"date": "2026-11-20", "model": "gpt-5", "total_tokens": 9}]}}}}
        rows = sync_ops.windows_snapshot(result)["sources"][0]["metrics"]["tokens"]["value"]["daily_models"]
        self.assertEqual(rows[0]["model"], "gpt-5")

    def test_every_account_card_is_carried_without_its_label(self):
        result = {"account": {"quota": {"status": "available", "value": [
                      {"bucket": "codex", "window": "primary", "remaining_percent": 90}]}},
                  "other_accounts": {
                      "ZCode": {"quota": {"status": "available", "value": [
                          {"bucket": "quota", "window_minutes": 300, "remaining_percent": 80}]}},
                      "MiniMax Code": [
                          {"label": "work", "quota": {"status": "available", "value": [{"bucket": "5h", "remaining_percent": 70}]}},
                          {"label": "home", "quota": {"status": "available", "value": [{"bucket": "5h", "remaining_percent": 20}]}}]}}
        rows = quota_rows(sync_ops.windows_snapshot(result), 1795157000)
        self.assertEqual(len(rows), 4)
        self.assertEqual({row["provider"] for row in rows}, {"codex", "zcode", "mcode"})
        self.assertNotIn("work", json.dumps(rows))

    def test_latest_accounts_fill_only_what_collect_could_not_read(self):
        fresh = {"quota": {"status": "available", "value": [{"bucket": "limit5h", "remaining_percent": 50}]}}
        stale = {"quota": {"status": "available", "value": [{"bucket": "limit5h", "remaining_percent": 99}]}}
        zcode = {"quota": {"status": "available", "value": [{"bucket": "quota", "remaining_percent": 30}]}}
        merged = sync_ops.with_latest_accounts(
            {"account": {"status": "disabled"}, "other_accounts": {"Kimi Code": fresh}},
            {"latest_accounts": {"account": None, "other_accounts": {"Kimi Code": stale, "ZCode": zcode}}})
        self.assertIs(merged["other_accounts"]["Kimi Code"], fresh)
        self.assertIs(merged["other_accounts"]["ZCode"], zcode)

    def test_quota_view_shows_only_accounts_this_device_cannot_read(self):
        now = 1795157000
        def row(account, provider, used):
            return {"account": account, "provider": provider, "bucket": "5h", "window": "300m", "day": "2026-11-21",
                    "observed_at": now, "used_percent": used, "remaining_percent": 100 - used,
                    "window_minutes": 300, "resets_at": now + 3600}
        with tempfile.TemporaryDirectory() as tmp, unittest.mock.patch.object(sync_ops, "runtime_dir", return_value=Path(tmp)):
            (Path(tmp) / "synced-history.json").write_text(json.dumps({"schema": 1, "local_device": "", "devices": {
                "b" * 32: {"name": "Mac", "quota": [row("kimi", "kimi", 40), row("zcode", "zcode", 10)]}}}))
            local = {"account": None, "other_accounts": {"Kimi Code": {"quota": {"status": "available", "value": [
                {"bucket": "5h", "window_minutes": 300, "used_percent": 41, "remaining_percent": 59,
                 "resets_at": {"epoch_seconds": now + 3600}}]}}}}
            view = sync_ops.quota_view(local, now)
        self.assertEqual([item["provider"] for item in view["accounts"]], ["zcode"])
        self.assertEqual(view["accounts"][0]["device"], "Mac")


if __name__ == "__main__":
    unittest.main()
