#!/bin/bash
# Install the suspend/resume Bluetooth recovery hook for the Broadcom BCM4377.
# The hook only resets hci0 after suspend/hibernate when BlueZ reports the
# adapter not powered, and skips when rfkill has Bluetooth soft-blocked.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$SCRIPT_DIR/../.." && pwd)"
FILES_DIR="$REPO_DIR/files"

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "Run as root: sudo bash $0" >&2
    exit 1
fi

SRC="$FILES_DIR/50-bluetooth-reset"
DST="/etc/systemd/system-sleep/50-bluetooth-reset"

bash -n "$SRC"
install -D -m 0755 -o root -g root "$SRC" "$DST"

echo "== Installed =="
ls -l "$DST"
echo
echo "== Current adapter =="
/usr/bin/bluetoothctl show 2>/dev/null | grep -E "Controller|Powered|PowerState" || true
echo
echo "The hook only acts on post-suspend/hibernate when BlueZ reports hci0 not"
echo "powered (and never when rfkill has Bluetooth soft-blocked)."
