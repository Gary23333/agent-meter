#!/usr/bin/env python3
"""Stage, verify and atomically publish AgentMeter's signed Sparkle releases."""

import argparse
import filecmp
import hashlib
import os
import plistlib
import re
import shutil
import subprocess
import tempfile
from datetime import datetime, timezone
from email.utils import format_datetime
from pathlib import Path
from urllib.parse import urlsplit
from xml.etree import ElementTree as ET


BUNDLE_ID = "local.agent-meter.menubar"
ACCOUNT = BUNDLE_ID + ".release"
APP_NAME = "Agent 用量.app"
PUBLIC_FEED = "https://update.joycine.xyz/agentmeter/appcast.xml"
NAMESPACE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", NAMESPACE)


def tag(name):
    return f"{{{NAMESPACE}}}{name}"


def version_key(version):
    if not isinstance(version, str) or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        raise ValueError(f"Expected a three-part version, got {version!r}")
    return tuple(map(int, version.split(".")))


def run(*command):
    subprocess.run(list(command), check=True)


def output(*command):
    return subprocess.check_output(list(command), text=True).strip()


def sparkle(tool, *args):
    bin_dir = os.environ.get("SPARKLE_BIN_DIR")
    if not bin_dir:
        raise ValueError("Set SPARKLE_BIN_DIR to the bin directory of Sparkle 2.10.1")
    return output(str(Path(bin_dir).resolve() / tool), *args)


def plist(path):
    with path.open("rb") as stream:
        return plistlib.load(stream)


def feed_base(feed):
    url = urlsplit(feed)
    if (not url.hostname or url.username or url.password or url.query or url.fragment
            or not url.path.endswith("/appcast.xml")
            or not (url.scheme == "https" or (url.scheme == "http" and url.hostname == "127.0.0.1"))):
        raise ValueError(f"Invalid update feed: {feed!r}")
    return feed.removesuffix("appcast.xml")


def app_info(app, key):
    info = plist(app / "Contents/Info.plist")
    if info.get("CFBundleIdentifier") != BUNDLE_ID or info.get("SUPublicEDKey") != key:
        raise ValueError(f"Wrong bundle identifier or Sparkle public key: {app}")
    if not info.get("SURequireSignedFeed") or not info.get("SUVerifyUpdateBeforeExtraction"):
        raise ValueError(f"The app must verify its feed and archives: {app}")
    version = info.get("CFBundleVersion")
    version_key(version)
    if version != info.get("CFBundleShortVersionString"):
        raise ValueError(f"Bundle and display versions must agree: {app}")
    if not (app / "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle").is_file():
        raise ValueError(f"Sparkle is missing from {app}")
    run("codesign", "--verify", "--deep", "--strict", app)
    return info


def checksum(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def compare_apps(expected, patched):
    paths = {path.relative_to(expected) for path in expected.rglob("*")}
    if paths != {path.relative_to(patched) for path in patched.rglob("*")}:
        raise ValueError("The patched app has a different set of files")
    for path in sorted(paths):
        left, right = expected / path, patched / path
        if left.lstat().st_mode != right.lstat().st_mode:
            raise ValueError(f"Patched metadata differs: {path}")
        if left.is_symlink() and os.readlink(left) != os.readlink(right):
            raise ValueError(f"Patched symlink differs: {path}")
        if not left.is_symlink() and left.is_file() and not filecmp.cmp(left, right, shallow=False):
            raise ValueError(f"Patched content differs: {path}")


def enclosure(parent, base, path, **extra):
    signature = sparkle("sign_update", "--account", ACCOUNT, "-p", path)
    sparkle("sign_update", "--account", ACCOUNT, "--verify", path, signature)
    ET.SubElement(parent, "enclosure", {
        "url": base + path.name, "length": str(path.stat().st_size), "type": "application/octet-stream",
        tag("edSignature"): signature, **{tag(name): value for name, value in extra.items()},
    })


def add_delta(item, base, previous, target, stage, work, key, version):
    prior = app_info(previous, key)["CFBundleVersion"]
    if version_key(prior) >= version_key(version):
        raise ValueError("The previous app must have an older CFBundleVersion")
    framework = previous / "Contents/Frameworks/Sparkle.framework/Versions/B"
    sparkle_version = plist(framework / "Resources/Info.plist")["CFBundleShortVersionString"]
    if version_key(sparkle_version) < (2, 7, 0):
        raise ValueError("Delta format 4 needs Sparkle 2.7 or later in the previous app")
    delta = stage / f"AgentMeter-{version}-from-{prior}.delta"
    sparkle("BinaryDelta", "create", "--version", "4", previous, target, delta)
    if delta.stat().st_size >= (stage / f"AgentMeter-{version}.zip").stat().st_size:
        raise ValueError("The delta is not smaller than the full archive")
    patched = work / "patched.app"
    sparkle("BinaryDelta", "apply", previous, patched, delta)
    run("codesign", "--verify", "--deep", "--strict", patched)
    compare_apps(target, patched)
    enclosure(ET.SubElement(item, tag("deltas")), base, delta, deltaFrom=prior,
              deltaFromSparkleExecutableSize=str((framework / "Sparkle").stat().st_size))
    return delta


def stage(app, dest, previous):
    key = sparkle("generate_keys", "--account", ACCOUNT, "-p")
    info = app_info(app, key)
    version = info["CFBundleVersion"]
    feed = info.get("SUFeedURL", "")
    base = feed_base(feed)
    if feed == PUBLIC_FEED:
        run("xcrun", "stapler", "validate", app)
    if dest.exists():
        raise ValueError(f"Output already exists: {dest}")
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".agentmeter-update-", dir=dest.parent) as temp:
        work = Path(temp)
        release = work / "release"
        release.mkdir()
        archive = release / f"AgentMeter-{version}.zip"
        named_app = work / APP_NAME
        run("ditto", app, named_app)
        run("ditto", "-c", "-k", "--keepParent", named_app, archive)

        rss = ET.Element("rss", {"version": "2.0"})
        channel = ET.SubElement(rss, "channel")
        ET.SubElement(channel, "title").text = "AgentMeter"
        ET.SubElement(channel, "link").text = feed
        ET.SubElement(channel, tag("bundleIdentifier")).text = BUNDLE_ID
        item = ET.SubElement(channel, "item")
        ET.SubElement(item, "title").text = f"Agent 用量 {version}"
        ET.SubElement(item, "pubDate").text = format_datetime(datetime.now(timezone.utc), usegmt=True)
        ET.SubElement(item, tag("version")).text = version
        ET.SubElement(item, tag("shortVersionString")).text = version
        minimum = info["LSMinimumSystemVersion"].split(".")
        ET.SubElement(item, tag("minimumSystemVersion")).text = ".".join((minimum + ["0", "0"])[:3])
        if output("lipo", "-archs", app / "Contents/MacOS/AgentMeterBar").split() == ["arm64"]:
            ET.SubElement(item, tag("hardwareRequirements")).text = "arm64"
        enclosure(item, base, archive)
        assets = [archive]
        if previous is not None:
            run("ditto", "-x", "-k", archive, work / "extracted")
            target = work / "extracted" / APP_NAME
            run("codesign", "--verify", "--deep", "--strict", target)
            assets.append(add_delta(item, base, previous, target, release, work, key, version))

        appcast = release / "appcast.xml"
        ET.indent(rss, space="  ")
        ET.ElementTree(rss).write(appcast, encoding="utf-8", xml_declaration=True)
        sparkle("sign_update", "--account", ACCOUNT, appcast)
        sparkle("sign_update", "--account", ACCOUNT, "--verify", appcast)
        (release / "SHA256SUMS").write_text("".join(f"{checksum(path)}  {path.name}\n" for path in [appcast, *assets]))
        release.rename(dest)
    for path in assets:
        staged = dest / path.name
        print(f"{staged} ({staged.stat().st_size:,} bytes)")


def release_assets(folder, production=False):
    if (folder / "appcast.xml").is_symlink() or (folder / "SHA256SUMS").is_symlink():
        raise ValueError("Release metadata must be regular files")
    channel = ET.parse(folder / "appcast.xml").find("channel")
    if channel is None or channel.findtext(tag("bundleIdentifier")) != BUNDLE_ID:
        raise ValueError("Wrong appcast bundle identifier")
    feed = channel.findtext("link")
    if production and feed != PUBLIC_FEED:
        raise ValueError(f"Production requires {PUBLIC_FEED}")
    base = feed_base(feed or "")
    items = channel.findall("item")
    if len(items) != 1:
        raise ValueError("Expected one target version in the staged appcast")
    item = items[0]
    version = item.findtext(tag("version"))
    target = version_key(version)
    full = item.findall("enclosure")
    if len(full) != 1:
        raise ValueError("Expected one full archive")
    assets = [(f"AgentMeter-{version}.zip", full[0])]
    for delta in item.findall(f"{tag('deltas')}/enclosure"):
        prior = delta.get(tag("deltaFrom"))
        if version_key(prior) >= target:
            raise ValueError("Delta base must be older than the target version")
        assets.append((f"AgentMeter-{version}-from-{prior}.delta", delta))
    if len({name for name, _ in assets}) != len(assets):
        raise ValueError("Duplicate assets in the appcast")
    files = ["appcast.xml"]
    for name, node in assets:
        path = folder / name
        if (node.get("url") != base + name or not node.get(tag("edSignature")) or path.is_symlink()
                or not path.is_file() or str(path.stat().st_size) != node.get("length")):
            raise ValueError(f"Missing or inconsistent appcast asset: {name}")
        files.append(name)
    expected = "".join(f"{checksum(folder / name)}  {name}\n" for name in files)
    if (folder / "SHA256SUMS").read_text() != expected:
        raise ValueError("Release checksums do not match")
    return target, assets


def verify(folder):
    _, assets = release_assets(folder, production=True)
    sparkle("sign_update", "--account", ACCOUNT, "--verify", folder / "appcast.xml")
    for name, item in assets:
        sparkle("sign_update", "--account", ACCOUNT, "--verify", folder / name, item.get(tag("edSignature")))
    # Ensure a manually staged package cannot publish a development build.
    with tempfile.TemporaryDirectory(prefix="agentmeter-verify-") as temp:
        run("ditto", "-x", "-k", folder / assets[0][0], temp)
        app = Path(temp) / APP_NAME
        info = app_info(app, sparkle("generate_keys", "--account", ACCOUNT, "-p"))
        if assets[0][0] != f"AgentMeter-{info['CFBundleVersion']}.zip" or info["SUFeedURL"] != PUBLIC_FEED:
            raise ValueError("Archive metadata does not match the production appcast")
        output("xcrun", "stapler", "validate", app)
    print("appcast.xml\nSHA256SUMS")
    for name, _ in assets:
        print(name)


def publish(source, dest):
    import fcntl

    target, assets = release_assets(source, production=True)
    dest.mkdir(parents=True, exist_ok=True)
    with (dest.parent / ".agentmeter-publish.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        current = dest / "appcast.xml"
        if current.exists():
            prior = ET.parse(current).findtext(f"./channel/item/{tag('version')}")
            if prior is not None and target < version_key(prior):
                raise ValueError("Refusing to publish an older version")
        for name, _ in assets:
            if (dest / name).exists() and not filecmp.cmp(source / name, dest / name, shallow=False):
                raise ValueError(f"Published asset already exists with different bytes: {name}")
        for name, _ in assets:
            if not (dest / name).exists():
                (source / name).chmod(0o644)
                (source / name).replace(dest / name)
        (source / "appcast.xml").chmod(0o644)
        (source / "appcast.xml").replace(current)


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    sub = cli.add_subparsers(dest="command", required=True)
    for command, paths in (("stage", ("app", "dest")), ("verify", ("folder",)), ("publish", ("source", "dest"))):
        subcommand = sub.add_parser(command)
        for path in paths:
            subcommand.add_argument(path, type=Path)
        if command == "stage":
            subcommand.add_argument("previous", type=Path, nargs="?")
    args = vars(cli.parse_args())
    actions = {"stage": stage, "verify": verify, "publish": publish}
    try:
        actions[args.pop("command")](**args)
    except (OSError, ValueError, KeyError, ET.ParseError, subprocess.CalledProcessError) as error:
        cli.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
