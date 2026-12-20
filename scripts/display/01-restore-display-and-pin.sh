#!/bin/bash
# Restore the fairydust devicetree in m1n1, make the running fairydust kernel
# the GRUB default, and install the 96 pin hook that keeps both across stock
# kernel transactions.
#
# Use this when the fairydust kernel and DTBs are already installed (for
# example after a manual build/install) and the external display is broken
# because m1n1 holds a stock devicetree.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$SCRIPT_DIR/../.." && pwd)"
FILES_DIR="$REPO_DIR/files"

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "Run as root: sudo bash $0" >&2
    exit 1
fi

KVER="$(uname -r)"
if [[ "$KVER" != *fairydust* ]]; then
    echo "Refusing: running kernel '$KVER' is not a fairydust kernel." >&2
    exit 1
fi

DTB_DIR="/boot/dtbs/$KVER"
for f in "$DTB_DIR/apple/t8112-j413.dtb" "$DTB_DIR/apple/t6000-j314s.dtb"; do
    if [ ! -f "$f" ]; then
        echo "ERROR: missing devicetree file $f" >&2
        exit 1
    fi
done
if ! grep -aq displayport "$DTB_DIR/apple/t8112-j413.dtb"; then
    echo "ERROR: $DTB_DIR/apple/t8112-j413.dtb has no displayport property" >&2
    exit 1
fi

echo "== Before =="
ls -l /boot/dtb || true
echo "readlink /boot/dtb: $(readlink /boot/dtb || true)"
echo "grubby default: $(grubby --default-kernel 2>&1 || true)"

echo
echo "== Relinking /boot/dtb -> dtbs/$KVER (relative) =="
ln -sfn "dtbs/$KVER" /boot/dtb

echo
echo "== Rebaking m1n1 from $DTB_DIR =="
update-m1n1

echo
echo "== Ensuring GRUB boots $KVER by default =="
if [ "$(grubby --default-kernel 2>/dev/null || true)" != "/boot/vmlinuz-$KVER" ]; then
    grubby --set-default="/boot/vmlinuz-$KVER" || \
        echo "WARNING: grubby --set-default failed; select $KVER in the GRUB menu"
else
    echo "GRUB already defaults to /boot/vmlinuz-$KVER"
fi

echo
echo "== Installing pin hook and pin record =="
install -D -m 0755 -o root -g root \
    "$FILES_DIR/96-fairydust-pin-default.install" \
    /etc/kernel/install.d/96-fairydust-pin-default.install
printf '%s\n' "$KVER" > /etc/kernel/fairydust-pinned-kernel
chmod 0644 /etc/kernel/fairydust-pinned-kernel

echo
echo "== After =="
echo "running kernel: $(uname -r)"
echo "readlink /boot/dtb: $(readlink /boot/dtb)"
echo "grubby default: $(grubby --default-kernel)"
echo "pin record: $(cat /etc/kernel/fairydust-pinned-kernel)"
ls -l /boot/dtb /boot/vmlinuz-"$KVER" /etc/kernel/install.d/96-fairydust-pin-default.install
df -h /boot
echo
echo "Reboot with the monitor attached to the USB-C port closest to the trackpad (front-most), then verify:"
echo "  cat /proc/device-tree/soc/dcp@271c00000/status"
echo "  grep -r displayport /proc/device-tree"
echo "  cat /sys/class/drm/card*-DP-1/status"
