#!/bin/sh
# Publish a verified AgentMeter release to the shared JoyCine update origin.
set -eu

[ "$#" -eq 1 ] || { echo "Usage: SPARKLE_BIN_DIR=/path/to/bin $0 staged-update-directory" >&2; exit 2; }
root="$(cd "$(dirname "$0")/.." && pwd)"
stage="$(cd "$1" && pwd)"
files="$(python3 "$root/scripts/update_release.py" verify "$stage")"
# The verifier prints the fixed feed/checksum names and versioned basenames.
set -f
set -- $files
remote() { ssh -o BatchMode=yes -o StrictHostKeyChecking=yes Guan@192.168.5.27 "$@"; }
incoming="$(remote 'mktemp -d "$HOME/joycinebox-updates/.agentmeter-incoming.XXXXXXXX"')"
printf '%s\n' "$incoming" | grep -Eq '^/home/Guan/joycinebox-updates/\.agentmeter-incoming\.[[:alnum:]]+$'
trap 'remote "rm -rf -- $incoming" >/dev/null 2>&1 || true' EXIT
COPYFILE_DISABLE=1 tar -C "$stage" -cf - "$@" | remote "tar -xf - -C $incoming"
remote "python3 - publish $incoming \"\$HOME/joycinebox-updates/public/agentmeter\"" < "$root/scripts/update_release.py"
