import tempfile
import unittest

from agent_meter.sync_store import load_store, reconcile_devices, replace_device


class ReconcileSyncTests(unittest.TestCase):
    def test_keeps_failed_devices_and_removes_absent_devices(self):
        local, removed, current, failed = (char * 32 for char in "1234")
        with tempfile.TemporaryDirectory() as runtime:
            for device in (removed, current, failed):
                replace_device(runtime, {"device": device, "updated_at": 600}, local)
            removed_ids = reconcile_devices(runtime, local, [
                {"device": local},
                {"device": current, "uploaded_at": 150},
                {"device": failed},
            ])
            self.assertEqual(removed_ids, [removed])
            devices = load_store(runtime)["devices"]
            self.assertEqual(set(devices), {current, failed})
            self.assertEqual(devices[current]["uploaded_at"], 150)
            self.assertIsNone(devices[failed]["uploaded_at"])

    def test_manifest_missing_this_device_preserves_the_store(self):
        local, remote = "1" * 32, "2" * 32
        with tempfile.TemporaryDirectory() as runtime:
            replace_device(runtime, {"device": remote}, local)
            with self.assertRaisesRegex(ValueError, "local_device_missing"):
                reconcile_devices(runtime, local, [])
            self.assertIn(remote, load_store(runtime)["devices"])
