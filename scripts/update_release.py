#!/usr/bin/env python3
"""Prepare, verify and atomically publish AgentMeter release artifacts."""

import argparse
import filecmp
import hashlib
import os
import plistlib
import re
import subprocess
import sys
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
DRY_RUN_FEED = "http://127.0.0.1:18769/agentmeter/appcast.xml"
ROOT = Path(__file__).resolve().parent.parent
NAMESPACE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", NAMESPACE)


def tag(name):
    return f"{{{NAMESPACE}}}{name}"


def version_key(version):
    if not isinstance(version, str) or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        raise ValueError(f"Expected a three-part version, got {version!r}")
    return tuple(map(int, version.split(".")))


def run(*command, env=None):
    subprocess.run(list(command), check=True, env=env)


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
    if not key or info.get("CFBundleIdentifier") != BUNDLE_ID or info.get("SUPublicEDKey") != key:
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


def enclosure(parent, base, path, *, dry_run, **extra):
    attributes = {
        "url": base + path.name, "length": str(path.stat().st_size), "type": "application/octet-stream",
        **{tag(name): value for name, value in extra.items()},
    }
    if not dry_run:
        signature = sparkle("sign_update", "--account", ACCOUNT, "-p", path)
        sparkle("sign_update", "--account", ACCOUNT, "--verify", path, signature)
        attributes[tag("edSignature")] = signature
    ET.SubElement(parent, "enclosure", attributes)


def extract_app(archive, directory):
    run("ditto", "-x", "-k", archive, directory)
    return directory / APP_NAME


def add_deltas(item, base, previous, target, archive, work, key, version, *, dry_run):
    deltas = ET.Element(tag("deltas"))
    assets = []
    seen = set()
    for path in previous:
        with tempfile.TemporaryDirectory(prefix="base-", dir=work) as base_temp:
            base_work = Path(base_temp)
            prior_app = extract_app(path, base_work / "archive") if path.suffix.lower() == ".zip" else path
            prior = app_info(prior_app, key)["CFBundleVersion"]
            prior_key = version_key(prior)
            if prior_key >= version_key(version):
                raise ValueError(f"The previous app must have an older CFBundleVersion: {path}")
            if prior_key in seen:
                raise ValueError(f"Duplicate delta base version: {prior}")
            seen.add(prior_key)
            framework = prior_app / "Contents/Frameworks/Sparkle.framework/Versions/B"
            sparkle_version = plist(framework / "Resources/Info.plist")["CFBundleShortVersionString"]
            if version_key(sparkle_version) < (2, 7, 0):
                raise ValueError(f"Delta format 4 needs Sparkle 2.7 or later in the previous app: {path}")

            delta = archive.parent / f"AgentMeter-{version}-from-{prior}.delta"
            sparkle("BinaryDelta", "create", "--version", "4", prior_app, target, delta)
            if delta.stat().st_size >= archive.stat().st_size:
                delta.unlink()
                print(f"Skipping delta from {prior}: the full ZIP is smaller or equal in size.", file=sys.stderr)
                continue
            patched = base_work / "patched.app"
            sparkle("BinaryDelta", "apply", prior_app, patched, delta)
            run("codesign", "--verify", "--deep", "--strict", patched)
            compare_apps(target, patched)
            enclosure(deltas, base, delta, dry_run=dry_run, deltaFrom=prior,
                      deltaFromSparkleExecutableSize=str((framework / "Sparkle").stat().st_size))
            assets.append(delta)
    if assets:
        item.append(deltas)
    return assets


def stage(app, dest, previous=(), dry_run=False):
    key = (plist(app / "Contents/Info.plist").get("SUPublicEDKey") if dry_run else
           sparkle("generate_keys", "--account", ACCOUNT, "-p"))
    info = app_info(app, key)
    version = info["CFBundleVersion"]
    feed = DRY_RUN_FEED if dry_run else info.get("SUFeedURL", "")
    base = feed_base(feed)
    if feed == PUBLIC_FEED:
        run("xcrun", "stapler", "validate", app)
    if os.path.lexists(dest):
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
        enclosure(item, base, archive, dry_run=dry_run)
        assets = [archive]
        if previous:
            target = extract_app(archive, work / "extracted")
            run("codesign", "--verify", "--deep", "--strict", target)
            assets.extend(add_deltas(item, base, previous, target, archive, work, key, version, dry_run=dry_run))

        appcast = release / "appcast.xml"
        ET.indent(rss, space="  ")
        ET.ElementTree(rss).write(appcast, encoding="utf-8", xml_declaration=True)
        if not dry_run:
            sparkle("sign_update", "--account", ACCOUNT, appcast)
            sparkle("sign_update", "--account", ACCOUNT, "--verify", appcast)
        (release / "SHA256SUMS").write_text("".join(f"{checksum(path)}  {path.name}\n" for path in [appcast, *assets]))
        release.rename(dest)
    return [dest / path.name for path in assets]


def release_assets(folder, production=False, dry_run=False):
    if (folder / "appcast.xml").is_symlink() or (folder / "SHA256SUMS").is_symlink():
        raise ValueError("Release metadata must be regular files")
    channel = ET.parse(folder / "appcast.xml").find("channel")
    if channel is None or channel.findtext(tag("bundleIdentifier")) != BUNDLE_ID:
        raise ValueError("Wrong appcast bundle identifier")
    feed = channel.findtext("link")
    if production and feed != PUBLIC_FEED:
        raise ValueError(f"Production requires {PUBLIC_FEED}")
    if dry_run and feed != DRY_RUN_FEED:
        raise ValueError(f"Expected the dry-run feed {DRY_RUN_FEED}")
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
    signature_required = not dry_run
    for name, node in assets:
        path = folder / name
        signed = bool(node.get(tag("edSignature")))
        if (node.get("url") != base + name or signed != signature_required or path.is_symlink()
                or not path.is_file() or str(path.stat().st_size) != node.get("length")):
            raise ValueError(f"Missing or inconsistent appcast asset: {name}")
        files.append(name)
    expected = "".join(f"{checksum(folder / name)}  {name}\n" for name in files)
    if (folder / "SHA256SUMS").read_text() != expected:
        raise ValueError("Release checksums do not match")
    return target, assets


def verify_update_archive(folder, work, *, dry_run=False):
    _, assets = release_assets(folder, production=not dry_run, dry_run=dry_run)
    if not dry_run:
        sparkle("sign_update", "--account", ACCOUNT, "--verify", folder / "appcast.xml")
        for name, item in assets:
            sparkle("sign_update", "--account", ACCOUNT, "--verify", folder / name, item.get(tag("edSignature")))
    archive = folder / assets[0][0]
    app = extract_app(archive, work / "archive")
    key = (plist(app / "Contents/Info.plist").get("SUPublicEDKey") if dry_run else
           sparkle("generate_keys", "--account", ACCOUNT, "-p"))
    info = app_info(app, key)
    if archive.name != f"AgentMeter-{info['CFBundleVersion']}.zip" or (not dry_run and info["SUFeedURL"] != PUBLIC_FEED):
        raise ValueError("Archive metadata does not match the appcast")
    if not dry_run:
        output("xcrun", "stapler", "validate", app)
    return app, assets


def verify(folder):
    with tempfile.TemporaryDirectory(prefix="agentmeter-verify-") as temp:
        _, assets = verify_update_archive(folder, Path(temp))
    print("appcast.xml\nSHA256SUMS")
    for name, _ in assets:
        print(name)


def prepared_dmg(folder, archive_name):
    prefix = archive_name.removesuffix(".zip")
    candidates = [folder / f"{prefix}-macos-{arch}.dmg" for arch in ("arm64", "x86_64", "universal")]
    images = [path for path in candidates if path.is_file() and not path.is_symlink()]
    if len(images) != 1:
        raise ValueError(f"Expected exactly one DMG for {prefix} in {folder}")
    manifest = folder / "SHA256SUMS"
    dmg = images[0]
    if manifest.is_symlink() or manifest.read_text() != f"{checksum(dmg)}  {dmg.name}\n":
        raise ValueError("DMG checksum does not match")
    return dmg


def verify_prepared(folder, dry_run=False):
    with tempfile.TemporaryDirectory(prefix="agentmeter-verify-") as temp:
        work = Path(temp)
        zip_app, assets = verify_update_archive(folder / "update", work, dry_run=dry_run)
        dmg = prepared_dmg(folder, assets[0][0])
        if not dry_run:
            run("codesign", "--verify", "--strict", dmg)
            run("xcrun", "stapler", "validate", dmg)
        mount = work / "image"
        mount.mkdir()
        run("hdiutil", "attach", "-readonly", "-nobrowse", "-mountpoint", mount, dmg)
        try:
            dmg_app = mount / APP_NAME
            compare_apps(zip_app, dmg_app)
            run("codesign", "--verify", "--deep", "--strict", dmg_app)
            if not dry_run:
                run("xcrun", "stapler", "validate", dmg_app)
        finally:
            run("hdiutil", "detach", mount)
    print(f"Verified matching DMG and update ZIP: {dmg.name}, {assets[0][0]}")


def prepare(app, dest, previous=(), dry_run=False):
    if os.path.lexists(dest):
        raise ValueError(f"Output already exists: {dest}. Use verify-prepared to check an existing candidate.")
    if not dry_run and plist(app / "Contents/Info.plist").get("SUFeedURL") != PUBLIC_FEED:
        raise ValueError(f"Production requires {PUBLIC_FEED}")
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".agentmeter-prepare-", dir=dest.parent) as temp:
        release = Path(temp) / "release"
        stage(app, release / "update", previous, dry_run=dry_run)
        command = ["sh", ROOT / "scripts/build-dmg.sh", "--app", app, "--output-dir", release]
        if dry_run:
            command.append("--dry-run")
        run(*command, env=dict(os.environ, SIGN_MODE="dist"))
        verify_prepared(release, dry_run=dry_run)
        release.rename(dest)
    print(f"{'Dry-run artifacts' if dry_run else 'Prepared release'}: {dest.resolve()}")


def verify_published(folder, github=None, appcast=False):
    if not github and not appcast:
        raise ValueError("Choose --github OWNER/REPO, --appcast, or both")
    _, assets = release_assets(folder / "update", production=True)
    downloads = []
    if github:
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*", github):
            raise ValueError("--github expects an OWNER/REPO")
        dmg = prepared_dmg(folder, assets[0][0])
        version = assets[0][0].removeprefix("AgentMeter-").removesuffix(".zip")
        root = f"https://github.com/{github}/releases/download/v{version}/"
        downloads.extend((root + path.name, path) for path in (dmg, folder / "SHA256SUMS"))
    if appcast:
        downloads.append((PUBLIC_FEED, folder / "update/appcast.xml"))
        downloads.extend((item.get("url"), folder / "update" / name) for name, item in assets)
    with tempfile.TemporaryDirectory(prefix="agentmeter-downloads-") as temp:
        downloaded = Path(temp) / "asset"
        for url, prepared in downloads:
            run("curl", "--fail", "--silent", "--show-error", "--location",
                "--connect-timeout", "10", "--max-time", "180", "--output", downloaded, url)
            if not filecmp.cmp(prepared, downloaded, shallow=False):
                raise ValueError(f"Published bytes differ from the prepared release: {url}")
            print(f"Verified {url}")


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
    actions = {"stage": stage, "prepare": prepare, "verify": verify, "verify-prepared": verify_prepared,
               "verify-published": verify_published, "publish": publish}
    for command, paths in (("stage", ("app", "dest")), ("prepare", ("app", "dest")),
                           ("verify", ("folder",)), ("verify-prepared", ("folder",)),
                           ("verify-published", ("folder",)), ("publish", ("source", "dest"))):
        subcommand = sub.add_parser(command)
        for path in paths:
            subcommand.add_argument(path, type=Path)
        if command in {"stage", "prepare"}:
            subcommand.add_argument("previous", type=Path, nargs="*", help="exact released .app or .zip delta bases")
        if command in {"stage", "prepare", "verify-prepared"}:
            subcommand.add_argument("--dry-run", action="store_true", help="use an unsigned local feed without notarization")
        if command == "verify-published":
            subcommand.add_argument("--github", metavar="OWNER/REPO")
            subcommand.add_argument("--appcast", action="store_true")
    args = vars(cli.parse_args())
    command = args.pop("command")
    try:
        result = actions[command](**args)
        if command == "stage":
            for asset in result:
                print(f"{asset} ({asset.stat().st_size:,} bytes)")
    except (OSError, ValueError, KeyError, ET.ParseError, subprocess.CalledProcessError) as error:
        cli.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
