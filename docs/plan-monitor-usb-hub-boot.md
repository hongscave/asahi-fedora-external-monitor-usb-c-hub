# Monitor USB-C hub early-boot recovery Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the USB-C monitor's USB hub enumerate at boot without a manual cable replug, before the user logs in, while changing nothing on laptop-only boots.

**Architecture:** A guarded systemd oneshot runs early in boot without blocking `display-manager.service`. If the monitor is attached on the Type-C port that carries DisplayPort (`port2`, tps6598x I2C device `0-003f`), the external DisplayPort connector reports `connected`, and the monitor hub `0bda:5411` is not enumerated, the script unbinds and rebinds the `tps6598x` driver for that one I2C device, reproducing the known-good software sequence of a cable replug, then waits for the hub. It is a strict no-op on laptop-only boots and when the hub is already present.

**Tech Stack:** bash, systemd unit, Linux sysfs (`/sys/bus/i2c/drivers/tps6598x/{unbind,bind}`, `/sys/class/typec/port2*`, `/sys/class/drm/card*-DP-1/status`, `/sys/bus/usb/devices`), journald/logger.

## Global Constraints

- Kernel and DTB files must not be modified. No rebuild required.
- No-monitor / laptop-only boots must be completely unaffected: no rebind, no
  kernel side effects, and no delay to `display-manager.service` or boot target.
- Must be idempotent and guarded: only rebind the PD controller when a
  DisplayPort sink is connected on port 2 and the hub `0bda:5411` is absent.
- Must never hang boot: bounded waits, always exit 0 on unrecoverable conditions after logging.
- Must not run repeatedly in a loop; at most one rebind per boot.
- Target device: the `tps6598x` i2c device at hardware address `0x3f` (`apple,cd321x`, `usb-pd@3f` / hpm1) and its Type-C port, discovered via `/sys/bus/i2c/devices/*-003f/typec/port*`; both the i2c adapter number and typec `portN` index are dynamic across boots. USB controller `502280000.usb` / `xhci-hcd.3.auto`.

---

### Task 1: Validate the soft-rebind before installing the service

**Files:**
- Create (test helper): `~/asahi-fix/test-typec-soft-rebind.sh`

**Interfaces:**
- Consumes: sysfs `/sys/bus/i2c/drivers/tps6598x/{unbind,bind}`, `/sys/class/typec/port2-partner`, `/sys/bus/usb/devices/*/idVendor`, `/sys/bus/usb/devices/*/idProduct`.
- Produces: confirmation that unbinding/rebinding `0-003f` enumerates `0bda:5411` and restores the external display.

- [ ] **Step 1: Write the test helper**

```bash
#!/bin/bash
# Manual validation only: emulate a cable replug by rebinding the port2 PD controller.
set -u
if [ "$(id -u)" -ne 0 ]; then echo "Run with sudo." >&2; exit 1; fi
DRV=/sys/bus/i2c/drivers/tps6598x
DEV=0-003f
hub_present() {
    for v in /sys/bus/usb/devices/*/idVendor; do
        [ -f "$v" ] || continue
        [ "$(cat "$v")" = "0bda" ] || continue
        p="${v%idVendor}idProduct"
        [ -f "$p" ] && [ "$(cat "$p")" = "5411" ] && return 0
    done
    return 1
}
echo "== Before =="
hub_present && echo "hub: present" || echo "hub: MISSING"
cat /sys/class/drm/card2-DP-1/status 2>&1 || true
[ -e "$DRV/unbind" ] || { echo "tps6598x driver unbind path missing"; exit 1; }
echo "== Rebinding $DEV =="
printf '%s\n' "$DEV" > "$DRV/unbind"
sleep 1
printf '%s\n' "$DEV" > "$DRV/bind"
for _ in $(seq 1 40); do
    if hub_present; then break; fi
    sleep 0.25
done
echo "== After =="
hub_present && echo "hub: present" || echo "hub: STILL MISSING"
cat /sys/class/drm/card2-DP-1/status 2>&1 || true
sleep 3
cat /sys/class/drm/card2-DP-1/status 2>&1 || true
```

- [ ] **Step 2: Run the test on the next boot BEFORE touching the cable**

Run: `sudo bash ~/asahi-fix/test-typec-soft-rebind.sh`
Expected: `hub: MISSING` then `hub: present`; display status `connected` within a few seconds; `journalctl -b -k` shows xHCI remove/re-register and `usb 1-1 ... idVendor=0bda, idProduct=5411`; no oops or tps6598x probe error.
If the hub does not reappear, STOP: do not implement Task 2; investigate a kernel-side fix.

- [ ] **Step 3: Test the guard/no-monitor path expectations**

Confirm that on a boot without the monitor, `/sys/class/typec/port2-partner` is absent (so Task 2's script exits immediately) and that rebinding is not attempted.
Run: `ls -d /sys/class/typec/port2 /sys/class/typec/port2-partner 2>&1`
Expected: `port2` exists after the driver probes; `port2-partner` exists only when a partner is attached.

---

### Task 2: Install the guarded early-boot service

**Files:**
- Create: `/usr/local/sbin/monitor-usb-hub-rebind.sh` (installed from `~/asahi-fix/files/monitor-usb-hub-rebind.sh`)
- Create: `/etc/systemd/system/monitor-usb-hub-rebind.service` (installed from `~/asahi-fix/files/monitor-usb-hub-rebind.service`)
- Create installer: `~/asahi-fix/10-install-monitor-hub-rebind.sh`

**Interfaces:**
- Consumes: same sysfs paths as Task 1; logs with tag `monitor-usb-rebind` via `logger`.
- Produces: unit `monitor-usb-hub-rebind.service` enabled at boot.

- [ ] **Step 1: Create the script**

```bash
#!/bin/bash
# Work around a boot-ordering bug in the Apple ATC PHY + DWC3 glue drivers:
# on boot with the USB-C monitor already attached, the USB2 PHY is powered on
# before host mode is programmed, so the monitor's USB2 hub never enumerates.
# Rebinding the port2 tps6598x PD controller reproduces the software sequence of
# a cable replug (SAFE/off -> DP/power-on with host bits latched -> HOST).
set -u

DRV=/sys/bus/i2c/drivers/tps6598x
DEV=0-003f
PORT=/sys/class/typec/port2
PARTNER=/sys/class/typec/port2-partner
LOG_TAG=monitor-usb-rebind

log() { logger -t "$LOG_TAG" -- "$*"; echo "$*"; }

hub_present() {
    for v in /sys/bus/usb/devices/*/idVendor; do
        [ -f "$v" ] || continue
        [ "$(cat "$v" 2>/dev/null)" = "0bda" ] || continue
        p="${v%idVendor}idProduct"
        [ -f "$p" ] && [ "$(cat "$p" 2>/dev/null)" = "5411" ] && return 0
    done
    return 1
}

dp_connected() {
    local s
    for s in /sys/class/drm/card*-DP-1/status; do
        [ -f "$s" ] || continue
        [ "$(cat "$s" 2>/dev/null)" = "connected" ] && return 0
    done
    return 1
}

# Wait up to 5s for the Type-C port, a partner (the monitor) and an active
# DisplayPort sink. Laptop-only boots have no partner and exit after the short
# wait without touching anything. The unit is not ordered against
# display-manager.service, so this wait never delays login.
found_port=0
for _ in $(seq 1 20); do
    if [ -d "$PORT" ]; then
        found_port=1
        if [ -d "$PARTNER" ] && dp_connected; then break; fi
    fi
    sleep 0.25
done

if [ "$found_port" -eq 0 ]; then
    log "typec port2 not found; skipping"
    exit 0
fi
if [ ! -d "$PARTNER" ]; then
    log "no Type-C partner on port2; skipping"
    exit 0
fi
if ! dp_connected; then
    log "partner on port2 is not a connected DisplayPort sink; skipping"
    exit 0
fi
if hub_present; then
    log "monitor hub 0bda:5411 already enumerated; skipping"
    exit 0
fi
if [ ! -e "$DRV/unbind" ] || [ ! -e "$DRV/bind" ]; then
    log "tps6598x driver sysfs missing; skipping"
    exit 0
fi

log "monitor attached on port2 but hub missing; rebinding $DEV"
if ! printf '%s\n' "$DEV" > "$DRV/unbind"; then
    log "unbind $DEV failed"
    exit 0
fi
sleep 1
if ! printf '%s\n' "$DEV" > "$DRV/bind"; then
    log "bind $DEV failed; trying drivers_probe"
    printf '%s\n' "$DEV" > /sys/bus/i2c/drivers_probe 2>/dev/null || true
fi

for _ in $(seq 1 40); do
    if hub_present; then
        log "monitor hub 0bda:5411 enumerated after rebind"
        exit 0
    fi
    sleep 0.25
done
log "monitor hub still missing after rebind"
exit 0
```

- [ ] **Step 2: Create the unit**

```ini
[Unit]
Description=Recover USB-C monitor hub after boot (tps6598x rebind workaround)
After=local-fs.target systemd-udevd.service systemd-modules-load.service
Conflicts=shutdown.target
Before=shutdown.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/monitor-usb-hub-rebind.sh
StandardOutput=journal
StandardError=journal
TimeoutStartSec=20

[Install]
WantedBy=multi-user.target
```

(No `Before=display-manager.service`: the unit runs in parallel with the display
manager. On laptop-only boots it exits immediately without delaying login; with
the monitor attached the rebind completes within a few seconds of boot, well
before authentication.)

- [ ] **Step 3: Create installer and run it**

```bash
#!/bin/bash
# Task: install the monitor USB hub boot recovery script and service.
set -euo pipefail
[ "${EUID:-$(id -u)}" -eq 0 ] || { echo "Run with sudo." >&2; exit 1; }
bash -n ~/asahi-fix/files/monitor-usb-hub-rebind.sh
install -D -m 0755 -o root -g root \
    ~/asahi-fix/files/monitor-usb-hub-rebind.sh \
    /usr/local/sbin/monitor-usb-hub-rebind.sh
install -D -m 0644 -o root -g root \
    ~/asahi-fix/files/monitor-usb-hub-rebind.service \
    /etc/systemd/system/monitor-usb-hub-rebind.service
systemctl daemon-reload
systemctl enable monitor-usb-hub-rebind.service
systemctl start monitor-usb-hub-rebind.service
systemctl status monitor-usb-hub-rebind.service --no-pager || true
journalctl -u monitor-usb-hub-rebind.service -b --no-pager
```

Run: `sudo bash ~/asahi-fix/10-install-monitor-hub-rebind.sh`
Expected: unit installed/enabled; current boot already has the hub present, so the log says `monitor hub 0bda:5411 already enumerated; skipping` (or if the hub were absent, it rebinds).

- [ ] **Step 4: Reboot and verify before login**

Run: `sudo reboot` with the monitor attached. After boot:
```bash
journalctl -b -o short-precise -u monitor-usb-hub-rebind.service -u display-manager.service --no-pager
lsusb | grep -E '0bda:5411|046d:c548'
cat /sys/class/drm/card2-DP-1/status
journalctl -b -k --no-pager -g 'xhci-hcd.3.auto|usb 1-1|oob_hotplug' | tail -40
```
Expected: service log shows `monitor attached on port2 but hub missing; rebinding 0-003f` then `monitor hub 0bda:5411 enumerated after rebind`, before the user logs in; `lsusb` shows the Realtek hub and Logitech receiver; external display `connected`; keyboard/mouse from the monitor hub work at the login screen. Confirm the display manager start timestamp is not delayed relative to a normal boot.

- [ ] **Step 5: Regression / edge-case tests**

- Reboot a second time with monitor attached: same automatic recovery.
- Reboot with the laptop alone (monitor disconnected): service logs `no Type-C partner on port2; skipping`, exits 0, performs no rebind, and `display-manager.service` start time is unchanged (no boot delay).
- Attach a non-DisplayPort USB-C device on port 2 at boot (e.g. SSD/phone): service logs `partner on port2 is not a connected DisplayPort sink; skipping` and does not disturb the device.
- Plug in monitor after login: hotplug works as before; service is not re-triggered.
- `systemctl is-enabled monitor-usb-hub-rebind.service` is `enabled`, `systemctl is-failed` is `inactive`/not `failed`.

- [ ] **Step 6: Record result**

Update `~/Desktop/monitor/asahi-fedora-stability.md` (or the debug findings doc) with the resolution and link to this plan.

## Rollback

```bash
sudo systemctl disable --now monitor-usb-hub-rebind.service
sudo rm -f /etc/systemd/system/monitor-usb-hub-rebind.service /usr/local/sbin/monitor-usb-hub-rebind.sh
sudo systemctl daemon-reload
```

No kernel, DTB, or boot files are changed.

## Optional long-term kernel fix

Patch `drivers/phy/apple/atc.c` / `drivers/usb/dwc3/dwc3-apple.c` so the USB2 PHY
is not powered on until after `phy_set_mode()` has programmed host/device mode
(e.g. defer `atcphy_usb2_power_on()` from `atcphy_power_on()` to the
`atcphy_dwc3_reset_deassert()` path, or power-cycle the USB2 PHY in
`atcphy_usb2_set_mode()` when it is already powered). Requires a fairydust kernel
rebuild and hardware validation across USB/DP/USB4 modes; not part of this fix.
