#!/bin/sh
# Builds "Agent 用量.app" (menu bar only) into ../release/.
# The distributable embeds its backend and never stores a source checkout path.
set -eu

here="$(cd "$(dirname "$0")/.." && pwd)"
root="$(cd "$here/.." && pwd)"

version="$(cat "$root/VERSION")"
app="${AGENT_METER_APP_OUTPUT:-$root/release/Agent 用量.app}"
case "$app" in *.app) ;; *) echo "error: app output must end in .app" >&2; exit 1 ;; esac
SIGN_MODE="${SIGN_MODE:-dev}"
update_key_file="${AGENT_METER_UPDATE_PUBLIC_KEY_FILE:-}"
update_feed="${AGENT_METER_UPDATE_FEED_URL:-https://update.joycine.xyz/agentmeter/appcast.xml}"
if [ "$SIGN_MODE" = "dist" ] && [ -z "$update_key_file" ]; then
    update_key_file="$root/scripts/update-server/public-ed25519.txt"
fi
if [ -n "$update_key_file" ]; then
    update_key="$(cat "$update_key_file")"
    printf '%s\n' "$update_key" | grep -Eq '^[A-Za-z0-9+/]{43}=$' || { echo "error: invalid Sparkle public key" >&2; exit 1; }
    case "$update_feed" in
        https://?*/appcast.xml) ;;
        http://127.0.0.1:[0-9]*/agentmeter/appcast.xml) [ "$SIGN_MODE" != dist ] || { echo "error: distribution updates require HTTPS" >&2; exit 1; } ;;
        *) echo "error: invalid Sparkle update feed" >&2; exit 1 ;;
    esac
fi

if [ -n "${AGENT_METER_SWIFT_BIN_DIR:-}" ]; then
    bin_dir="$AGENT_METER_SWIFT_BIN_DIR"
else
    swift build -c release --package-path "$here" -Xswiftc -debug-prefix-map -Xswiftc "$root=."
    bin_dir="$(swift build -c release --package-path "$here" --show-bin-path)"
fi
[ -x "$bin_dir/AgentMeterBar" ] && [ -d "$bin_dir/Sparkle.framework" ] || {
    echo "error: missing AgentMeterBar or Sparkle.framework in $bin_dir" >&2; exit 1;
}

sh "$root/scripts/build-backend.sh"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources"
executable="$app/Contents/MacOS/AgentMeterBar"
framework="$app/Contents/Frameworks/Sparkle.framework"
cp "$bin_dir/AgentMeterBar" "$executable"
strip -S "$executable"
ditto "$bin_dir/Sparkle.framework" "$framework"
if ! otool -l "$executable" | grep -Fq '@executable_path/../Frameworks'; then
    install_name_tool -add_rpath '@executable_path/../Frameworks' "$executable"
fi
cp -R "$root/.runtime/build/backend/agent-meter-backend" "$app/Contents/Resources/backend"
cp "$here/Resources/AppIcon.icns" "$app/Contents/Resources/"
# Desktop pet: the web runtime and the built-in packs (data, images and the runtime's own scripts). The app serves
# them to its web view through agentpet://; tests, the vendor build recipe and the dev package.json stay out.
mkdir -p "$app/Contents/Resources/Pet"
rsync -a --exclude 'test' --exclude 'package.json' --exclude '.DS_Store' \
    --exclude 'vendor/build.sh' --exclude 'vendor/entry.js' "$root/pets/runtime" "$app/Contents/Resources/Pet/"
rsync -a --exclude '.DS_Store' "$root/pets/presets" "$app/Contents/Resources/Pet/"
# 2026 年终总结：模板与 3D 运行时打进 Resources/YearSummary；sample.json 是开发样例，不打包。
mkdir -p "$app/Contents/Resources/YearSummary/vendor"
cp "$root/year-summary/index.html" "$app/Contents/Resources/YearSummary/"
cp "$root/year-summary/style.css" "$app/Contents/Resources/YearSummary/"
cp "$root/year-summary/app.js" "$app/Contents/Resources/YearSummary/"
cp "$root/year-summary/vendor/three.global.js" "$app/Contents/Resources/YearSummary/vendor/"
cp "$root/THIRD_PARTY_NOTICES.md" "$app/Contents/Resources/"
cp "$root/LICENSE" "$app/Contents/Resources/LICENSE.txt"
# Include the licenses for the redistributed Python runtime and bootloader.
"${PYTHON:-python3}" "$root/scripts/copy-runtime-licenses.py" "$app/Contents/Resources/Licenses"
cp "$here/Resources/Sparkle-LICENSE.txt" "$app/Contents/Resources/Licenses/Sparkle.txt"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>AgentMeterBar</string>
  <key>CFBundleIdentifier</key><string>local.agent-meter.menubar</string>
  <key>CFBundleName</key><string>Agent 用量</string>
  <key>CFBundleDisplayName</key><string>Agent 用量</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <!-- Sparkle 的更新窗口按宿主应用的本地化选语言；不声明中文并允许混合本地化时它会退回英文。 -->
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>CFBundleLocalizations</key>
  <array><string>zh_CN</string><string>zh_TW</string><string>en</string></array>
  <key>CFBundleAllowMixedLocalizations</key><true/>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST
if [ -n "$update_key_file" ]; then
    info="$app/Contents/Info.plist"
    plutil -insert SUFeedURL -string "$update_feed" "$info"
    plutil -insert SUPublicEDKey -string "$update_key" "$info"
    plutil -insert SUEnableAutomaticChecks -bool YES "$info"
    plutil -insert SUAllowsAutomaticUpdates -bool NO "$info"
    plutil -insert SUVerifyUpdateBeforeExtraction -bool YES "$info"
    plutil -insert SURequireSignedFeed -bool YES "$info"
    plutil -insert SUSignedFeedFailureExpirationInterval -integer 0 "$info"
fi

# A stable identity keeps Keychain "Always Allow" across rebuilds; ad-hoc
# signing changes every build and re-prompts. SIGN_MODE picks the identity:
# dev (default) = Apple Development, dist = Developer ID Application
# (+ hardened runtime + timestamp + optional notarization), adhoc = ad-hoc.
# dev/dist FAIL when no matching identity is visible: silently falling back
# to ad-hoc changes the binary identity and invalidates Keychain grants.
# SIGN_IDENTITY still overrides for backward compatibility (explicit choice).
pick_sign_identity() {
    security find-identity -v -p codesigning | awk -v pat="$1" '$0 ~ pat { print $2; exit }'
}
if [ -n "${SIGN_IDENTITY:-}" ]; then
    sign_id="$SIGN_IDENTITY"
else
    case "$SIGN_MODE" in
        dev)
            sign_id="${SIGN_DEV_IDENTITY:-$(pick_sign_identity 'Apple Development')}"
            if [ -z "$sign_id" ]; then
                echo "error: SIGN_MODE=dev found no usable Apple Development signing identity; refusing to fall back to ad-hoc." >&2
                echo "  Looked with: security find-identity -v -p codesigning" >&2
                echo "  Ad-hoc signing changes the binary identity on every build and invalidates existing Keychain authorizations." >&2
                echo "  Fix: run the build where the signing certificates are visible (unlocked login keychain)," >&2
                echo "       or set SIGN_DEV_IDENTITY / SIGN_IDENTITY explicitly. Use SIGN_MODE=adhoc only if you really want a throwaway signature." >&2
                exit 1
            fi
            ;;
        dist)
            sign_id="${SIGN_DIST_IDENTITY:-$(pick_sign_identity 'Developer ID Application')}"
            [ -n "$sign_id" ] || { echo "error: SIGN_MODE=dist requires a Developer ID Application certificate" >&2; exit 1; }
            ;;
        adhoc) sign_id="-" ;;
        *) echo "error: invalid SIGN_MODE: $SIGN_MODE (dev | dist | adhoc)" >&2; exit 1 ;;
    esac
fi
# "-" (ad-hoc) is only legitimate in explicit adhoc mode, never as a fallback.
if [ "$sign_id" = "-" ] && [ "$SIGN_MODE" != "adhoc" ]; then
    echo "error: ad-hoc signing ('-') is only allowed with SIGN_MODE=adhoc (requested via SIGN_IDENTITY with SIGN_MODE=$SIGN_MODE)" >&2
    exit 1
fi
# dist pre-sign: `--deep` does NOT cover loose Mach-O under Contents/Resources
# (the embedded PyInstaller backend), but notarization requires every binary to
# carry Developer ID + hardened runtime + secure timestamp. Sign them one by one.
if [ "$SIGN_MODE" = "dist" ]; then
    echo "==> 预签 Resources 内嵌 Mach-O（后端文件多，需几分钟）..."
    find "$app/Contents/Resources" -type f 2>/dev/null | while IFS= read -r bin; do
        file "$bin" 2>/dev/null | grep -q "Mach-O" || continue
        bin_ok=0
        for attempt in 1 2 3; do
            codesign --force --options runtime --timestamp --sign "$sign_id" "$bin" >/dev/null 2>&1 && { bin_ok=1; break; }
            sleep 3
        done
        [ "$bin_ok" -eq 1 ] || echo "warning: timestamp signing failed (notarization will reject): $bin" >&2
    done
    # 嵌套 framework 由内向外补签（先深层后浅层）
    find "$app/Contents/Resources" -type d -name "*.framework" 2>/dev/null \
        | awk '{print length($0), $0}' | sort -rn | while read -r _len fw; do
        codesign --force --options runtime --timestamp --sign "$sign_id" "$fw" >/dev/null 2>&1 \
            || echo "warning: framework signing failed: $fw" >&2
    done
fi
if [ "$SIGN_MODE" = "dist" ]; then
    codesign --force --deep --preserve-metadata=entitlements --options runtime --timestamp --sign "$sign_id" "$framework"
    codesign --force --options runtime --timestamp --sign "$sign_id" "$app"
else
    codesign --force --deep --preserve-metadata=entitlements --options runtime --sign "$sign_id" "$framework"
    codesign --force --options runtime --sign "$sign_id" "$app"
fi
codesign --verify --deep --strict "$app"

# Optional notarization in dist mode when credentials are provided.
if [ "$SIGN_MODE" = "dist" ]; then
    . "$root/scripts/notarization.sh"
    if notarization_configured; then
        (
            work="$(mktemp -d "${TMPDIR:-/tmp}/agentmeter-notary.XXXXXXXX")"
            trap 'rm -rf -- "$work"' EXIT
            ditto -c -k --keepParent "$app" "$work/AgentMeter.zip"
            notarize_and_staple "$work/AgentMeter.zip" "$app"
        )
    else
        echo "note: notarization skipped (set AGENT_METER_NOTARY_PROFILE or the Apple credential environment variables)" >&2
    fi
fi
echo "$app"
