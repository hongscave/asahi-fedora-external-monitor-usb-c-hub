#!/bin/bash
# Re-enable normal stock kernel updates by removing excludepkgs=kernel* from
# /etc/dnf/dnf.conf. Run ONLY after the fairydust pin hook is installed and
# verified (the hook keeps fairydust as default and repairs /boot/dtb + m1n1
# when dnf installs or removes stock kernels).
set -euo pipefail

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "Run as root: sudo bash $0" >&2
    exit 1
fi

HOOK="/etc/kernel/install.d/96-fairydust-pin-default.install"
PIN_STATE="/etc/kernel/fairydust-pinned-kernel"

if [ ! -x "$HOOK" ]; then
    echo "Refusing: $HOOK is missing or not executable." >&2
    exit 1
fi
if [ ! -r "$PIN_STATE" ]; then
    echo "Refusing: $PIN_STATE is missing." >&2
    exit 1
fi
PIN="$(head -n1 "$PIN_STATE" | tr -d '[:space:]')"
if [ -z "$PIN" ] || [ ! -e "/boot/vmlinuz-$PIN" ] || [ ! -d "/usr/lib/modules/$PIN" ]; then
    echo "Refusing: pin record '$PIN' does not name a bootable kernel." >&2
    exit 1
fi
DEFAULT="$(grubby --default-kernel)"
if [ "$DEFAULT" != "/boot/vmlinuz-$PIN" ]; then
    echo "Refusing: GRUB default is $DEFAULT but the pinned kernel is $PIN." >&2
    echo "Run 01-restore-display-and-pin.sh or the builder first." >&2
    exit 1
fi
if [ "$(readlink /boot/dtb)" != "dtbs/$PIN" ]; then
    echo "Refusing: /boot/dtb -> $(readlink /boot/dtb), expected dtbs/$PIN." >&2
    echo "Run 01-restore-display-and-pin.sh or the builder first." >&2
    exit 1
fi

echo "== Hook preconditions verified =="
echo "pinned kernel: $PIN"
echo "GRUB default:  $DEFAULT"
echo "/boot/dtb:     $(readlink /boot/dtb)"

echo
echo "== Backing up /etc/dnf/dnf.conf =="
cp -a /etc/dnf/dnf.conf /etc/dnf/dnf.conf.bak.pre-fix

echo "== Removing excludepkgs=kernel* =="
sed -i '/^[[:space:]]*excludepkgs=kernel\*[[:space:]]*$/d' /etc/dnf/dnf.conf

echo "== /etc/dnf/dnf.conf now =="
cat /etc/dnf/dnf.conf

echo
echo "== versionlock (should be empty) =="
dnf versionlock list || true

echo
echo "Stock kernel updates are no longer excluded. On the next kernel update,"
echo "check before rebooting that grubby --default-kernel and /boot/dtb still"
echo "point at $PIN; the pin hook should print a 'fairydust:' line."
