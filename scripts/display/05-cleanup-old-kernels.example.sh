#!/bin/bash
# Cleanup helper for old custom fairydust kernels and stale artifacts, while
# keeping the running/pinned fairydust kernel intact. VERSION VALUES BELOW ARE
# EXAMPLES from the machine this repo was tested on; override them via env vars
# or edit them for your system.
#
# The stock Fedora Asahi kernel is intentionally KEPT: the protected package
# asahi-platform-metapackage-core requires kernel-16k-modules-extra, so
# removing the stock kernel fails (or breaks the metapackage). It serves as a
# boot fallback and the pin hook keeps fairydust as the default.
set -euo pipefail

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "Run as root: sudo bash $0" >&2
    exit 1
fi

KEEP="${KEEP:-$(uname -r)}"
OLD_CUSTOM="${OLD_CUSTOM:-7.3.7-fairydust+}"
OLD_STOCK_PKG="${OLD_STOCK_PKG:-7.3.4-401.asahi.fc45.aarch64}"
OLD_STOCK_KVER="${OLD_STOCK_KVER:-7.3.4-401.asahi.fc45.aarch64+16k}"
STALE_DEVEL_PKGS="${STALE_DEVEL_PKGS:-kernel-16k-devel-7.3.4-401.asahi.fc45.aarch64 kernel-16k-devel-7.2.12-402.asahi.fc45.aarch64}"
BACKUP_DIR="${BACKUP_DIR:-$HOME}"

if [[ "$KEEP" != *fairydust* ]]; then
    echo "Refusing: KEEP='$KEEP' is not a fairydust kernel." >&2
    exit 1
fi
for path in "/boot/vmlinuz-$KEEP" "/boot/initramfs-$KEEP.img" \
            "/boot/dtbs/$KEEP" "/usr/lib/modules/$KEEP"; do
    if [ ! -e "$path" ]; then
        echo "Refusing: kept-kernel path '$path' is missing." >&2
        exit 1
    fi
done
PIN="$(head -n1 /etc/kernel/fairydust-pinned-kernel 2>/dev/null | tr -d '[:space:]' || true)"
if [ "$PIN" != "$KEEP" ]; then
    echo "Refusing: pin record is '$PIN', expected '$KEEP'." >&2
    exit 1
fi
DEFAULT="$(grubby --default-kernel 2>/dev/null || true)"
if [ "$DEFAULT" != "/boot/vmlinuz-$KEEP" ]; then
    echo "Refusing: GRUB default is '$DEFAULT', expected '/boot/vmlinuz-$KEEP'." >&2
    exit 1
fi
if [ "$(readlink -f /boot/dtb)" != "/boot/dtbs/$KEEP" ]; then
    echo "Refusing: /boot/dtb resolves to '$(readlink -f /boot/dtb)', expected '/boot/dtbs/$KEEP'." >&2
    exit 1
fi
if [ ! -x /etc/kernel/install.d/96-fairydust-pin-default.install ]; then
    echo "Refusing: fairydust pin hook is missing or not executable." >&2
    exit 1
fi

echo "== Before =="
df -h /boot /
kernel-install list || true

# Preserve the distro config for future fairydust rebuilds; the builder reads a
# matching /boot/config-* or falls back to the newest non-fairydust config.
STOCK_CONFIG="/boot/config-$OLD_STOCK_KVER"
if [ ! -f "$STOCK_CONFIG.fallback" ] && [ -f "$STOCK_CONFIG" ]; then
    cp -a "$STOCK_CONFIG" "$BACKUP_DIR/config-$OLD_STOCK_KVER"
    cp -a "$STOCK_CONFIG" "$STOCK_CONFIG.fallback"
    chmod 0644 "$STOCK_CONFIG.fallback"
    echo "Saved stock config -> $BACKUP_DIR/config-$OLD_STOCK_KVER and $STOCK_CONFIG.fallback"
fi

echo
echo "== Removing old custom kernel $OLD_CUSTOM =="
if [ -e "/boot/vmlinuz-$OLD_CUSTOM" ] ||
   [ -d "/boot/dtbs/$OLD_CUSTOM" ] ||
   [ -d "/usr/lib/modules/$OLD_CUSTOM" ]; then
    kernel-install remove "$OLD_CUSTOM" || \
        echo "WARNING: kernel-install remove $OLD_CUSTOM returned nonzero; cleaning up manually"
    rm -rf "/usr/lib/modules/$OLD_CUSTOM" \
           "/boot/dtbs/$OLD_CUSTOM" \
           "/boot/dtb-$OLD_CUSTOM"
    rm -f "/boot/vmlinuz-$OLD_CUSTOM" \
          "/boot/initramfs-$OLD_CUSTOM.img" \
          "/boot/System.map-$OLD_CUSTOM" \
          "/boot/config-$OLD_CUSTOM" \
          "/boot/.vmlinuz-$OLD_CUSTOM.hmac" \
          "/boot/symvers-$OLD_CUSTOM.xz" \
          "/boot/symvers-$OLD_CUSTOM.gz"
    rm -f /boot/loader/entries/*"$OLD_CUSTOM"*.conf
else
    echo "$OLD_CUSTOM already removed"
fi

ln -sfn "dtbs/$KEEP" /boot/dtb
update-m1n1 || echo "WARNING: update-m1n1 failed after custom kernel removal"

echo
echo "== Removing stale loader entries and old kernel-devel packages =="
rm -f /boot/loader/entries/*7.2.12*.conf
rm -rf /usr/lib/modules/7.2.12-402.asahi.fc45.aarch64+16k \
       /boot/dtb-7.2.12-402.asahi.fc45.aarch64+16k \
       /usr/src/kernels/7.2.12-402.asahi.fc45.aarch64+16k

PKGS=()
for p in $STALE_DEVEL_PKGS; do
    if rpm -q "$p" >/dev/null 2>&1; then
        PKGS+=("$p")
    fi
done
if [ "${#PKGS[@]}" -gt 0 ]; then
    echo "Removing devel packages: ${PKGS[*]}"
    dnf remove -y "${PKGS[@]}"
else
    echo "Developer kernel packages already removed"
fi

echo
echo "NOTE: keeping stock kernel $OLD_STOCK_KVER (required by protected"
echo "      asahi-platform-metapackage-core via kernel-16k-modules-extra)."

ln -sfn "dtbs/$KEEP" /boot/dtb
update-m1n1 || echo "WARNING: update-m1n1 failed"
grub2-mkconfig -o /boot/grub2/grub.cfg || echo "WARNING: grub2-mkconfig failed"

echo
echo "== After =="
echo "running:        $(uname -r)"
echo "GRUB default:   $(grubby --default-kernel || true)"
echo "pin record:     $(cat /etc/kernel/fairydust-pinned-kernel 2>/dev/null || true)"
echo "readlink dtb:   $(readlink /boot/dtb || true)"
kernel-install list || true
ls -la /boot/dtbs /usr/lib/modules
df -h /boot /
