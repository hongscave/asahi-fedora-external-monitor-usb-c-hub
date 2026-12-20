#!/bin/bash
# Remove an unused stock kernel to free space in /boot before building a
# fairydust kernel. Set OLD_KERNEL_PACKAGE and OLD_KERNEL_KVER for your system
# (defaults match the setup this repo was tested on).
set -euo pipefail

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "Run as root: sudo bash $0" >&2
    exit 1
fi

OLD_PKG="${OLD_KERNEL_PACKAGE:-kernel-16k-core-7.2.12-402.asahi.fc45.aarch64}"
OLD_KVER="${OLD_KERNEL_KVER:-7.2.12-402.asahi.fc45.aarch64+16k}"

echo "== /boot before =="
df -h /boot

if rpm -q "$OLD_PKG" >/dev/null 2>&1; then
    echo
    echo "Removing $OLD_PKG (running kernel: $(uname -r))"
    # Clear any excludepkgs=kernel* for this transaction only.
    dnf --setopt=excludepkgs= remove -y "$OLD_PKG"
else
    echo "$OLD_PKG is not installed; nothing to remove"
fi

KVER="$(uname -r)"
# dnf's remove hooks (10-devicetree, 15-update-m1n1) run before the 96 pin
# hook. That hook should put the fairydust devicetree back; verify it did and
# repair it here if the transaction's rpm lock made the hook skip.
if [ "$(readlink /boot/dtb || true)" != "dtbs/$KVER" ]; then
    echo
    echo "== Pin hook did not restore /boot/dtb; restoring it now =="
    ln -sfn "dtbs/$KVER" /boot/dtb
    update-m1n1
    if [ "$(grubby --default-kernel 2>/dev/null || true)" != "/boot/vmlinuz-$KVER" ]; then
        grubby --set-default="/boot/vmlinuz-$KVER" || true
    fi
fi

echo
echo "== /boot after =="
df -h /boot
ls -l /boot
echo "readlink /boot/dtb: $(readlink /boot/dtb || true)"
echo "grubby default: $(grubby --default-kernel 2>&1 || true)"
echo "pin record: $(cat /etc/kernel/fairydust-pinned-kernel 2>&1 || true)"
