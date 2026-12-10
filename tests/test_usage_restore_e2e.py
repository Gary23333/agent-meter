import json
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from pathlib import Path

from agent_meter.collector import SnapshotService
from agent_meter.model import source, timestamp
from agent_meter.server import load_or_create_token, make_server
from agent_meter.sync_crypto import SyncKeys, random_identifier, random_master_key
from agent_meter.sync_remote import SyncService
from agent_meter import usage_archive
from sync_server.app import Store, make_server as make_sync_server

NOW = 1795000000
DEVICE = "a" * 32


def sample(total=10):
    src = source("codex", "local_session_history", NOW)
    src["metrics"]["tokens"] = {"status": "available", "reason": None, "value": {
        "coverage": "loopback-v1",
        "daily_models": [{"date": "2026-11-01", "app": "codex", "model": "gpt-test",
                          "requests": 2, "fresh_input": 0, "output": total, "reasoning": 0,
                          "cache_read": 0, "cache_write": 0, "total_tokens": total}]}}
    return {"schema_version": 6, "collected_at": timestamp(NOW), "sources": [src],
            "coverage": [], "coverage_summary": {}}


def empty(now=NOW):
    return {"schema_version": 6, "collected_at": timestamp(now), "sources": [],
            "coverage": [], "coverage_summary": {}}


class Backend:
    def __init__(self, directory, collect_fn):
        self.directory = Path(directory)
        self.token = load_or_create_token(self.directory / "api.token")
        self.service = SnapshotService({"runtime_dir": str(self.directory)}, collect_fn, lambda: NOW)
        self.server = make_server(self.service, self.token, 0)
        self.thread = threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True)
        self.thread.start()
        self.url = "http://127.0.0.1:" + str(self.server.server_address[1])

    def call(self, method, path, body=None):
        data = json.dumps(body).encode() if body is not None else None
        headers = {"Authorization": "Bearer " + self.token}
        if data is not None:
            headers["Content-Type"] = "application/json"
        request = urllib.request.Request(self.url + path, data=data, headers=headers, method=method)
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        try:
            with opener.open(request, timeout=10) as response:
                return response.status, json.loads(response.read())
        except urllib.error.HTTPError as error:
            payload = error.read()
            error.close()
            return error.code, json.loads(payload)

    def close(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=5)


class LoopbackRestoreTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        self.store = Store(root / "sync.db")
        self.server = make_sync_server(self.store, port=0)
        self.thread = threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True)
        self.thread.start()
        self.remote = SyncService("http://127.0.0.1:" + str(self.server.server_address[1]))
        self.space = random_identifier()
        self.keys = SyncKeys(random_master_key(), self.space)
        self.remote.create_space(self.space, self.keys.auth_token, self.keys.auth_hash)
        self.backends = []

    def backend(self, name, collect_fn):
        backend = Backend(Path(self.tmp.name) / name, collect_fn)
        self.backends.append(backend)
        return backend

    def tearDown(self):
        for backend in self.backends:
            backend.close()
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=5)
        self.store.close()
        self.tmp.cleanup()

    def test_encrypted_delete_reinstall_and_new_device_restore(self):
        first = self.backend("first", lambda config, now: sample())
        status, payload = first.call("POST", "/v1/sync/payload", {"device": DEVICE})
        self.assertEqual(status, 200)
        plaintext = json.dumps(payload, separators=(",", ":")).encode()
        self.remote.put(self.space, DEVICE, self.keys.auth_token, self.keys.seal(plaintext))
        sealed = self.remote.blob(self.space, DEVICE, self.keys.auth_token)
        self.assertNotIn(b"gpt-test", sealed)

        # Deleting the third-party ledger cannot shrink the next upload.
        first.service.collect_fn = lambda config, now: empty(now)
        status, second = first.call("POST", "/v1/sync/payload", {"device": DEVICE})
        self.assertEqual(status, 200)
        self.assertEqual(second["usage"][0]["total_tokens"], 10)

        # Deleting AgentMeter's own archive is repaired from the old own blob.
        (first.directory / usage_archive.STORE_NAME).unlink()
        first.service.snapshot = None
        first.service._display_snapshot = None
        first.service.last_refresh = None
        restored_plaintext = self.keys.open(sealed)
        status, _ = first.call("PUT", "/v1/sync/import",
                               {"local_device": DEVICE, "payload": json.loads(restored_plaintext), "own": True})
        self.assertEqual(status, 200)
        _, history = first.call("GET", "/v1/sync/history")
        self.assertEqual(history["restored_usage"]["periods"]["all"]["totals"]["total_tokens"], 10)

        # A completely new runtime with the same device id restores the same way.
        reinstall = self.backend("reinstall", lambda config, now: empty(now))
        status, _ = reinstall.call("PUT", "/v1/sync/import",
                                   {"local_device": DEVICE, "payload": json.loads(restored_plaintext), "own": True})
        self.assertEqual(status, 200)
        _, history = reinstall.call("GET", "/v1/sync/history")
        self.assertEqual(history["restored_usage"]["periods"]["all"]["totals"]["total_tokens"], 10)

        # A newly paired device recovers the old installation as a remote bucket.
        new_device = "f" * 32
        joined = self.backend("joined", lambda config, now: empty(now))
        status, _ = joined.call("PUT", "/v1/sync/import",
                                {"local_device": new_device, "payload": json.loads(restored_plaintext)})
        self.assertEqual(status, 200)
        _, history = joined.call("GET", "/v1/sync/history")
        self.assertEqual(history["usage"]["periods"]["all"]["totals"]["total_tokens"], 10)
        self.assertIsNone(history["restored_usage"])


if __name__ == "__main__":
    unittest.main()
