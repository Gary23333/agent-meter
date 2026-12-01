#!/bin/sh
set -eu

root="$(cd "$(dirname "$0")/.." && pwd)"
source_app=
output="$root/release"
dry_run=0
usage() {
  echo "Usage: $0 [--app APP] [--output-dir DIRECTORY] [--dry-run]" >&2
  exit 2
}
while [ "$#" -gt 0 ]; do
  case "$1" in
    --app) [ "$#" -ge 2 ] || usage; source_app="$2"; shift 2 ;;
    --output-dir) [ "$#" -ge 2 ] || usage; output="$2"; shift 2 ;;
    --dry-run) dry_run=1; shift ;;
    *) usage ;;
  esac
done
[ "$dry_run" -eq 0 ] || [ -n "$source_app" ] || usage

if [ -z "$source_app" ]; then
  sh "$root/menubar/scripts/build-app.sh"
  source_app="${AGENT_METER_APP_OUTPUT:-$root/release/Agent 用量.app}"
fi
[ -d "$source_app" ] || { echo "error: App not found: $source_app" >&2; exit 1; }
version="$(plutil -extract CFBundleVersion raw "$source_app/Contents/Info.plist")"
printf '%s\n' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || { echo "error: invalid App version" >&2; exit 1; }
arch="$(lipo -archs "$source_app/Contents/MacOS/AgentMeterBar")"
case "$arch" in
  arm64|x86_64) ;;
  "arm64 x86_64"|"x86_64 arm64") arch=universal ;;
  *) echo "error: unsupported App architectures: $arch" >&2; exit 1 ;;
esac
codesign --verify --deep --strict "$source_app"

mkdir -p "$output"
work="$(mktemp -d "$output/.dmg.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
stage="$work/image"
mkdir "$stage"
ditto "$source_app" "$stage/Agent 用量.app"
ln -s /Applications "$stage/Applications"
cp "$root/docs/INSTALL.md" "$stage/安装说明.txt"
name="AgentMeter-$version-macos-$arch.dmg"
dmg="$work/$name"
hdiutil create -volname "Agent 用量 v$version" -srcfolder "$stage" -format UDZO "$dmg"

if [ "$dry_run" -eq 0 ] && [ "${SIGN_MODE:-dev}" = "dist" ]; then
  dmg_sign_id="${SIGN_IDENTITY:-${SIGN_DIST_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/ { print $2; exit }')}}"
  [ -n "$dmg_sign_id" ] || { echo "error: Developer ID certificate required" >&2; exit 1; }
  codesign --force --timestamp --sign "$dmg_sign_id" "$dmg"
  . "$root/scripts/notarization.sh"
  if notarization_configured; then
    notarize_and_staple "$dmg" "$dmg"
  else
    echo "note: notarization skipped (set AGENT_METER_NOTARY_PROFILE or the Apple credential environment variables)" >&2
  fi
fi

(cd "$work" && shasum -a 256 "$name" > SHA256SUMS)
mv -f -- "$dmg" "$output/$name"
mv -f -- "$work/SHA256SUMS" "$output/SHA256SUMS"
echo "$output/$name"
