import os
import plistlib
import shutil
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

    def release(self, name, version, *, zip_data=b"full archive", delta_from=None, dry_run=False):
        folder = self.root / name
        folder.mkdir()
        rss = ET.Element("rss")
        channel = ET.SubElement(rss, "channel")
        feed_url = update_release.DRY_RUN_FEED if dry_run else update_release.PUBLIC_FEED
        ET.SubElement(channel, "link").text = feed_url
        ET.SubElement(channel, update_release.tag("bundleIdentifier")).text = update_release.BUNDLE_ID
        item = ET.SubElement(channel, "item")
        ET.SubElement(item, update_release.tag("version")).text = version
        assets = []

        def enclosure(parent, filename, data):
            path = folder / filename
            path.write_bytes(data)
            assets.append(path)
            attributes = {
                "url": update_release.feed_base(feed_url) + filename,
                "length": str(len(data)),
            }
            if not dry_run:
                attributes[update_release.tag("edSignature")] = "fixture"
            return ET.SubElement(parent, "enclosure", attributes)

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

    def test_multiple_delta_bases_skip_only_oversized_patch(self):
        target = self.root / "target.app"
        target.mkdir()
        (target / "content").write_text("new")
        archive = self.root / "AgentMeter-1.0.3.zip"
        archive.write_bytes(b"full archive")
        versions = ["1.0.2", "1.0.1", "1.0.0"]
        previous = []
        for version in versions:
            app = self.root / f"{version}.app"
            framework = app / "Contents/Frameworks/Sparkle.framework/Versions/B"
            (framework / "Resources").mkdir(parents=True)
            (framework / "Sparkle").write_bytes(b"sparkle")
            (framework / "Resources/Info.plist").write_bytes(plistlib.dumps({"CFBundleShortVersionString": "2.10.1"}))
            previous.append(app)

        def fake_binary_delta(tool, command, *arguments):
            self.assertEqual(tool, "BinaryDelta")
            if command == "create":
                prior_base = arguments[2].stem
                arguments[-1].write_bytes(b"X" * (archive.stat().st_size if prior_base == "1.0.1" else 2))
            else:
                self.assertEqual(command, "apply")
                shutil.copytree(target, arguments[1])

        item = ET.Element("item")
        with patch.object(update_release, "app_info", side_effect=lambda app, _: {"CFBundleVersion": app.stem}), \
             patch.object(update_release, "run"), patch.object(update_release, "sparkle", side_effect=fake_binary_delta):
            assets = update_release.add_deltas(item, update_release.feed_base(update_release.DRY_RUN_FEED),
                                               previous, target, archive, self.root, "key", "1.0.3", dry_run=True)
        deltas = item.findall(update_release.tag("deltas"))
        self.assertEqual(len(deltas), 1)
        self.assertEqual([node.get(update_release.tag("deltaFrom")) for node in deltas[0]], ["1.0.2", "1.0.0"])
        self.assertEqual(len(assets), 2)
        self.assertFalse((self.root / "AgentMeter-1.0.3-from-1.0.1.delta").exists())
        self.assertEqual(archive.read_bytes(), b"full archive")

    def test_dry_run_can_be_checked_locally_but_cannot_publish(self):
        candidate = self.release("rehearsal", "1.0.1", dry_run=True)
        self.assertEqual(update_release.release_assets(candidate, dry_run=True)[0], (1, 0, 1))
        with self.assertRaisesRegex(ValueError, "Production requires"):
            update_release.publish(candidate, self.origin)
        self.assertFalse(self.origin.exists())

    def test_public_verification_can_be_run_for_each_destination(self):
        folder = self.root / "prepared"
        folder.mkdir()
        self.release("release", "1.0.1", delta_from="1.0.0").rename(folder / "update")
        dmg = folder / "AgentMeter-1.0.1-macos-arm64.dmg"
        dmg.write_bytes(b"the DMG")
        (folder / "SHA256SUMS").write_text(f"{update_release.checksum(dmg)}  {dmg.name}\n")
        requested = []

        def download(*command):
            self.assertEqual(command[0], "curl")
            target, url = command[-2:]
            requested.append(url)
            local = folder / ("update" if url.startswith(update_release.feed_base(update_release.PUBLIC_FEED)) else "")
            target.write_bytes((local / url.rsplit("/", 1)[-1]).read_bytes())

        with patch.object(update_release, "run", side_effect=download):
            update_release.verify_published(folder, github="owner/repo")
            self.assertEqual(len(requested), 2)
            update_release.verify_published(folder, appcast=True)
            self.assertEqual(len(requested), 5)

        with patch.object(update_release, "run", side_effect=lambda *args: args[-2].write_bytes(b"different")):
            with self.assertRaisesRegex(ValueError, "Published bytes differ"):
                update_release.verify_published(folder, appcast=True)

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
