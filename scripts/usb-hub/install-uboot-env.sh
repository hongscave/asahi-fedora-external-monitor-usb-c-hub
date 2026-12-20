#!/bin/bash
# Install the U-Boot environment workaround so a USB-C monitor/dock hub that
# is attached at boot enumerates under Linux without a cable replug.
#
# Background (AsahiLinux/linux#554): U-Boot's preboot=usb start initializes the
# xHCI controller, and U-Boot's xhci_dwc3 driver lacks DM_FLAG_ACTIVE_DMA, so
# the controller is still running at handoff to Linux. Devices attached at boot
# (USB2 hubs/docks/storage) then fail to enumerate until replugged. U-Boot fixed
# this in d610f703f937 (after release 2026.10). The distro workaround is a
# uboot.env on the paired ESP containing the compiled-in default environment
# with bootcmd=usb stop; bootflow scan -b.
#
# This script:
#  - verifies files/uboot.env (size 0x1f000, CRC, expected variables),
#  - removes the obsolete monitor-usb-hub-rebind service if present (rebinding
#    tps6598x does not fix this bug and can wedge the ATC PHY),
#  - mounts the ESP if needed, backs up an existing uboot.env, installs the
#    patched environment to /boot/efi/uboot.env.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$SCRIPT_DIR/../.." && pwd)"
ENVSRC="$REPO_DIR/files/uboot.env"
ESP="/boot/efi"
DST="$ESP/uboot.env"

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "Run as root: sudo bash $0" >&2
    exit 1
fi

if [ ! -f "$ENVSRC" ]; then
    echo "Missing $ENVSRC; regenerate with: python3 $SCRIPT_DIR/gen-uboot-env.py" >&2
    exit 1
fi
if [ "$(stat -c %s "$ENVSRC")" -ne $((0x1f000)) ]; then
    echo "ERROR: $ENVSRC is not 0x1f000 bytes" >&2
    exit 1
fi

# Verify U-Boot env format + contents before touching the ESP.
python3 - "$ENVSRC" <<'PY'
import struct, sys, zlib
path = sys.argv[1]
b = open(path, 'rb').read()
assert len(b) == 0x1f000, f"size {len(b)}"
crc, = struct.unpack('<I', b[:4])
assert crc == (zlib.crc32(b[4:]) & 0xffffffff), "crc mismatch"
data = b[4:]
term = data.find(b'\x00\x00')
assert term >= 0, "missing double NUL"
entries = [e.decode() for e in data[:term].split(b'\x00') if e]
assert 'bootcmd=usb stop; bootflow scan -b' in entries, entries
assert 'preboot=usb start' in entries, entries
assert 'boot_targets=nvme usb' in entries, entries
assert 'stdout=vidconsole,serial' in entries, entries
print("uboot.env verified:", len(entries), "variables")
PY

echo "== Removing obsolete monitor-usb-hub-rebind service if present =="
systemctl disable --now monitor-usb-hub-rebind.service 2>/dev/null || true
rm -f /etc/systemd/system/monitor-usb-hub-rebind.service \
      /usr/local/sbin/monitor-usb-hub-rebind.sh
systemctl daemon-reload

echo "== Checking ESP mount =="
if ! mountpoint -q "$ESP"; then
    echo "$ESP not mounted; trying to mount from /etc/fstab"
    mount "$ESP"
fi

if [ -f "$DST" ] && cmp -s "$DST" "$ENVSRC"; then
    echo "$DST already has the patched environment."
else
    if [ -f "$DST" ]; then
        BACKUP="$ESP/uboot.env.pre-fix-backup"
        if [ ! -e "$BACKUP" ]; then
            cp -a "$DST" "$BACKUP"
            echo "Backed up existing ESP uboot.env to $BACKUP"
        fi
    fi
    install -m 0644 -o root -g root "$ENVSRC" "$DST"
    sync
    echo "Installed $DST"
fi

echo
echo "== Result =="
ls -l "$DST" "$ENVSRC"
sha256sum "$DST" "$ENVSRC"
echo
echo "U-Boot package: $(rpm -q uboot-images-armv8 2>/dev/null || echo unknown)"
echo
echo "Reboot with the monitor attached to the USB-C port closest to the trackpad (front-most). U-Boot runs 'usb stop' before booting"
echo "Linux, so the hub should enumerate at boot without a replug."
echo
echo "Rollback: sudo rm -f /boot/efi/uboot.env && sudo reboot"
echo "If a pre-fix backup exists: sudo mv /boot/efi/uboot.env.pre-fix-backup /boot/efi/uboot.env"
