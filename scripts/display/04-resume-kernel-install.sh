#!/bin/bash
# Resume a fairydust build at the install step after a sudo timeout, without
# re-running configure_kernel/build_kernel. Run as your normal user (not root).
#
# Set CLONE_DIR to the kernel source tree (default: $HOME/linux-fairydust) and
# KVER if you want to assert the expected kernel release string.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$SCRIPT_DIR/../.." && pwd)"
CLONE_DIR="${CLONE_DIR:-$HOME/linux-fairydust}"
EXPECTED_KVER="${EXPECTED_KVER:-}"
export LOCALVERSION="${LOCALVERSION:--fairydust}"

if [ "${EUID:-$(id -u)}" -eq 0 ]; then
    echo "Run as your normal user, not root (sudo is used where needed)." >&2
    exit 1
fi

cd "$CLONE_DIR"

KVER="$(make -s kernelrelease)"
echo "Kernel version from tree: $KVER"
if [ -n "$EXPECTED_KVER" ] && [ "$KVER" != "$EXPECTED_KVER" ]; then
    echo "WARNING: expected $EXPECTED_KVER, got '$KVER'." >&2
    read -r -p "Continue anyway? [y/N] " ans
    [[ "$ans" == "y" || "$ans" == "Y" ]] || exit 1
fi

if [ ! -f arch/arm64/boot/Image ]; then
    echo "ERROR: arch/arm64/boot/Image is missing; the build did not finish." >&2
    exit 1
fi

echo
echo "== Priming sudo (type your password now) =="
sudo -v

echo
echo "== Installing modules =="
sudo env LOCALVERSION="$LOCALVERSION" make INSTALL_MOD_STRIP=1 modules_install

if ! compgen -G "/usr/lib/modules/$KVER/kernel/drivers/power/supply/macsmc-power.ko*" >/dev/null; then
    echo "ERROR: macsmc-power.ko is missing from /usr/lib/modules/$KVER." >&2
    exit 1
fi
echo "OK: macsmc-power.ko installed"

echo
echo "== Installing DTBs and VDSO =="
sudo env LOCALVERSION="$LOCALVERSION" make dtbs_install
sudo env LOCALVERSION="$LOCALVERSION" make vdso_install
sudo ln -sfn "/boot/dtbs/$KVER" "/usr/lib/modules/$KVER/dtb"

echo
echo "== Installing kernel image (runs kernel-install/dracut) =="
sudo env LOCALVERSION="$LOCALVERSION" make install

echo
echo "== Updating m1n1 =="
sudo ln -sfn "$CLONE_DIR" /usr/src/linux

if ! compgen -G "/boot/dtbs/$KVER/apple/t6*.dtb" >/dev/null ||
   ! compgen -G "/boot/dtbs/$KVER/apple/t81*.dtb" >/dev/null; then
    echo "ERROR: /boot/dtbs/$KVER/apple lacks t6*.dtb or t81*.dtb." >&2
    exit 1
fi

sudo ln -sfn "dtbs/$KVER" /boot/dtb
sudo update-m1n1

echo
echo "== Updating GRUB =="
sudo sed -i 's/GRUB_TIMEOUT_STYLE=.*/GRUB_TIMEOUT_STYLE=menu/' /etc/default/grub
sudo sed -i 's/GRUB_TIMEOUT=.*/GRUB_TIMEOUT=5/' /etc/default/grub
sudo grub2-mkconfig -o /boot/grub2/grub.cfg

echo
echo "== Setting $KVER as the GRUB default =="
sudo grubby --set-default="/boot/vmlinuz-$KVER"
DEFAULT="$(sudo grubby --default-kernel)"
echo "grubby --default-kernel: $DEFAULT"
if [ "$DEFAULT" != "/boot/vmlinuz-$KVER" ]; then
    echo "WARNING: GRUB default is $DEFAULT, expected /boot/vmlinuz-$KVER." >&2
fi

if [ "$DEFAULT" = "/boot/vmlinuz-$KVER" ] &&
   [ "$(readlink /boot/dtb || true)" != "dtbs/$KVER" ]; then
    sudo ln -sfn "dtbs/$KVER" /boot/dtb
    sudo update-m1n1
fi

echo
echo "== Updating the pin record =="
printf '%s\n' "$KVER" | sudo tee /etc/kernel/fairydust-pinned-kernel >/dev/null
sudo chmod 0644 /etc/kernel/fairydust-pinned-kernel
if [ ! -x /etc/kernel/install.d/96-fairydust-pin-default.install ]; then
    echo "WARNING: pin hook is missing or not executable." >&2
    echo "Run: sudo bash $REPO_DIR/scripts/display/01-restore-display-and-pin.sh" >&2
fi

echo
echo "== Typec module autoload =="
printf '%s\n' typec_displayport typec_nvidia typec_thunderbolt | \
    sudo tee /etc/modules-load.d/fairydust-typec.conf >/dev/null

echo
echo "============================================================"
echo "  INSTALL COMPLETE (no rebuild was performed)"
echo "============================================================"
echo "vmlinuz:  $(ls -l "/boot/vmlinuz-$KVER" 2>&1 || true)"
echo "initramfs:$(ls -l "/boot/initramfs-$KVER.img" 2>&1 || true)"
echo "dtbs dir: $(ls -d "/boot/dtbs/$KVER" 2>&1 || true)"
echo "readlink /boot/dtb: $(readlink /boot/dtb || true)"
echo "grubby default: $(sudo grubby --default-kernel || true)"
echo "pin record: $(cat /etc/kernel/fairydust-pinned-kernel)"

if [ ! -f "/boot/initramfs-$KVER.img" ]; then
    echo
    echo "WARNING: initramfs is missing; do NOT reboot until it exists." >&2
    echo "Check: sudo kernel-install add $KVER /boot/vmlinuz-$KVER" >&2
    exit 1
fi

echo
echo "Next: sudo reboot"
echo "After reboot verify:"
echo "  uname -r"
echo "  cat /proc/device-tree/soc/dcp@271c00000/status"
echo "  readlink /boot/dtb"
echo "  ls -l /sys/class/drm"
echo "Then: sudo bash $REPO_DIR/scripts/display/03-enable-stock-kernel-updates.sh"
