# Shared by the App and DMG builders. The profile name refers to an existing
# notarytool entry in the release Mac's Keychain.
notarization_configured() {
  [ -n "${AGENT_METER_NOTARY_PROFILE:-}" ] ||
    { [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ]; }
}

notarize_and_staple() {
  if [ -n "${AGENT_METER_NOTARY_PROFILE:-}" ]; then
    xcrun notarytool submit "$1" --keychain-profile "$AGENT_METER_NOTARY_PROFILE" --wait
  else
    xcrun notarytool submit "$1" --apple-id "$APPLE_ID" \
      --password "$APPLE_APP_SPECIFIC_PASSWORD" --team-id "$APPLE_TEAM_ID" --wait
  fi
  xcrun stapler staple "$2"
  xcrun stapler validate "$2"
}
