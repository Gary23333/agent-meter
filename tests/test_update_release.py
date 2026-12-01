import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from xml.etree import ElementTree as ET

from scripts import update_release


@unittest.skipUnless(os.name == "posix", "The release origin uses POSIX file locks")
class UpdateReleaseTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.origin = self.root / "public" / "agentmeter"

    def release(self, name, version, *, zip_data=b"full archive", delta_from=None):
        folder = self.root / name
        folder.mkdir()
        rss = ET.Element("rss")
        channel = ET.SubElement(rss, "channel")
        ET.SubElement(channel, "link").text = update_release.PUBLIC_FEED
        ET.SubElement(channel, update_release.tag("bundleIdentifier")).text = update_release.BUNDLE_ID
        item = ET.SubElement(channel, "item")
        ET.SubElement(item, update_release.tag("version")).text = version
        assets = []

        def enclosure(parent, filename, data):
            path = folder / filename
            path.write_bytes(data)
            assets.append(path)
            return ET.SubElement(parent, "enclosure", {
                "url": update_release.feed_base(update_release.PUBLIC_FEED) + filename,
                "length": str(len(data)),
                update_release.tag("edSignature"): "fixture",
            })

        enclosure(item, f"AgentMeter-{version}.zip", zip_data)
        if delta_from:
            deltas = ET.SubElement(item, update_release.tag("deltas"))
            delta = enclosure(deltas, f"AgentMeter-{version}-from-{delta_from}.delta", b"patch")
            delta.set(update_release.tag("deltaFrom"), delta_from)
        feed = folder / "appcast.xml"
        ET.ElementTree(rss).write(feed)
        (folder / "SHA256SUMS").write_text("".join(
            f"{update_release.checksum(path)}  {path.name}\n" for path in [feed, *assets]
        ))
        return folder

    def test_tampered_delta_blocks_publish(self):
        initial = self.release("initial", "1.0.0")
        update_release.publish(initial, self.origin)
        previous_feed = (self.origin / "appcast.xml").read_bytes()
        candidate = self.release("candidate", "1.0.1", delta_from="1.0.0")
        (candidate / "AgentMeter-1.0.1-from-1.0.0.delta").write_bytes(b"other")
        with self.assertRaisesRegex(ValueError, "checksums"):
            update_release.publish(candidate, self.origin)
        self.assertEqual((self.origin / "appcast.xml").read_bytes(), previous_feed)
        self.assertFalse((self.origin / "AgentMeter-1.0.1.zip").exists())

    def test_verify_command_passes_the_staged_directory(self):
        folder = self.root / "candidate"
        with patch.object(sys, "argv", ["update_release.py", "verify", str(folder)]), \
             patch.object(update_release, "verify") as verify:
            update_release.main()
        verify.assert_called_once_with(folder=folder)

    def test_publish_full_and_delta_and_reject_conflicting_versions(self):
        update_release.publish(self.release("first", "1.0.1", delta_from="1.0.0"), self.origin)
        self.assertEqual((self.origin / "AgentMeter-1.0.1-from-1.0.0.delta").read_bytes(), b"patch")
        update_release.publish(self.release("retry", "1.0.1", delta_from="1.0.0"), self.origin)
        installed_feed = (self.origin / "appcast.xml").read_bytes()
        with self.assertRaisesRegex(ValueError, "different bytes"):
            update_release.publish(self.release("conflict", "1.0.1", zip_data=b"other archive"), self.origin)
        with self.assertRaisesRegex(ValueError, "older version"):
            update_release.publish(self.release("older", "1.0.0"), self.origin)
        self.assertEqual((self.origin / "appcast.xml").read_bytes(), installed_feed)
