# Monitor USB hub missing after boot until USB-C replug

**Date:** 2026-12-20
**Machine:** Apple M2 MacBook Air 13" (`apple,j413`), Fedora Asahi Remix
**Kernel:** `7.3.8-fairydust-fairydust`
**Monitor connection:** USB-C port 2 (`hpm1`, `0-003f`, `apple,cd321x` / tps6598x, `typec1`, `dwc3_1` / `502280000.usb`)

## Symptom

With the USB-C monitor connected at boot:

- The external display comes up at the plasma login screen (after the fairydust DTB/pin fix).
- The monitor's built-in USB hub (`0bda:5411`, Realtek RTS5411 USB2.1 Hub) does **not**
  enumerate, so devices attached to the monitor (keyboard, Logitech receiver, etc.) are
  unavailable.
- Unplugging and replugging the same USB-C cable makes the hub enumerate immediately;
  the external display briefly disconnects and reconnects at the same time. After that
  everything works until the next boot.

## Reproduction

Happens on every warm reboot with the monitor attached. Confirmed in two boots:

- Current boot (2026-12-20 15:28): `oob_hotplug 0x2` at 15:28:34.666; xHCI bus
  registered at 15:28:34.688; external DCP connect at 15:28:34.704; display link up at
  15:28:36.8. No downstream USB device appears for 37 seconds. Manual replug at
  15:29:11 removes the xHCI controller and external display; replug at 15:29:15
  re-registers xHCI and at 15:29:15.790 `usb 1-1` enumerates as `0bda:5411 USB2.1 Hub`,
  followed by all hub downstream devices. Display reconnects at ~15:29:17.8.
- Previous boot (2026-12-20 13:42): identical pattern. xHCI registered 13:42:39 with
  no hub; manual replug 13:43:13 -> 13:43:18 enumerated `usb 1-1` (`0bda:5411`).

Current boot's Type-C state (after replug, for reference):

- `/sys/class/typec/port2-partner` exists; partner type `peripheral`; PD present.
- `/sys/class/typec/port2/data_role` = `[host] device`
- `/sys/class/typec/port2/power_role` = `source [sink]` (Mac is powered from monitor)
- `port2.0` (DisplayPort SVID `0xff01`, mode 1) is active.
- The monitor hub is USB2 only (480M); the USB3 bus has no devices (consistent with DP
  altmode using the SS lanes).

## Evidence

Relevant boot lines (15:28:34, current boot):

```
kernel: #### oob_hotplug status:0x2 ####
kernel: xhci-hcd xhci-hcd.3.auto: new USB bus registered, assigned bus number 1
kernel: xhci-hcd xhci-hcd.3.auto: new USB bus registered, assigned bus number 2
kernel: #### oob_hotplug status:0x1 ####
kernel: apple-dcp 271c00000.dcp: dcp_dptx_connect(port=0)
```

At 15:29:11-15 (the user's replug):

```
kernel: xhci-hcd xhci-hcd.3.auto: remove, state 4
kernel: #### oob_hotplug status:0x2 ####
... 4.5 seconds later ...
kernel: #### oob_hotplug status:0x2 ####
kernel: xhci-hcd xhci-hcd.3.auto: xHCI Host Controller
kernel: #### oob_hotplug status:0x1 ####
kernel: apple-dcp 271c00000.dcp: dcp_dptx_connect(port=0)
kernel: usb 1-1: new high-speed USB device number 2 using xhci-hcd
kernel: usb 1-1: New USB device found, idVendor=0bda, idProduct=5411
```

Driver code path (`drivers/usb/typec/tipd/core.c` `cd321x_update_work()`):

1. On a connect event, `typec_set_orientation()` is called.
2. `cd321x_typec_update_mode()` calls `typec_mux_set()` with DisplayPort altmode
   state (`typec_mux_set(cd321x->mux, &cd321x->state)`), which reaches
   `atcphy_mux_set()` (`drivers/phy/apple/atc.c`).
3. Then `usb_role_switch_set_role(tps->role_sw, USB_ROLE_HOST)` is called, which
   reaches `dwc3_usb_role_switch_set()` -> `dwc3_apple_init()` ->
   `phy_set_mode(usb2_generic_phy[0], PHY_MODE_USB_HOST)`.

`atcphy_mux_set()` for DP calls `atcphy_configure()` -> `atcphy_power_on()` ->
`atcphy_usb2_power_on()`, i.e. **the USB2 PHY is powered on before the DWC3 glue
sets USB2 host mode**. `dwc3-apple.c` explicitly documents that the USB2 PHY must
be configured for host/device mode while still powered off:

```
The USB2 PHY on this platform must be configured for host or device mode while it
is still powered off and before dwc3 tries to access it. Otherwise, the new
configuration will sometimes only take affect after the *next* time dwc3 is
brought up which causes the connected device to just not work.
```

At cold boot `USB2PHY_SIG` (host bit field `USB2PHY_SIG_HOST`) starts at 0, the PHY
is powered on by `atcphy_configure(DP)`, and only afterwards `phy_set_mode()` sets
the host bits. On replug, the disconnect path calls
`typec_set_mode(port, TYPEC_STATE_SAFE)` -> `typec_mux_set(SAFE)` ->
`atcphy_configure(OFF)` -> `atcphy_power_off()` (USB2 PHY powered off). On
reconnect, `atcphy_configure(DP)` powers the USB2 PHY back on while
`USB2PHY_SIG_HOST` is still set from the previous boot's `phy_set_mode()`, so this
time the host configuration is applied at power-on and the hub enumerates.

The driver comment also explains why the PHY is not simply left up on unplug and
why replug works.

## Root cause

Ordering bug in the Apple Type-C / ATC PHY + DWC3 glue bring-up: for a monitor
already attached at boot, `typec_mux_set(DP)` powers on the USB2 PHY before
`dwc3_apple_init()` configures it for host mode. The host-mode register bits do not
take effect until the next USB2 PHY power cycle, so the USB2 hub never sees an
active host and does not enumerate. A cable replug forces the SAFE (off) -> DP
(power on) sequence with the host bits already latched, which is why replugging
fixes it.

## Rejected hypotheses

- **DP altmode / Type-C mux not active** — rejected: `port2.0` DP altmode is active
  and the external display works at boot.
- **`ps_atc1_common` / port power off** — rejected: fairydust already forces
  `ps_atc1_common` always-on; the hub works after a replug without any power change.
- **Missing xHCI or USB driver** — rejected: xHCI registers normally at boot and the
  same controller enumerates the hub after rolereprobe on replug.
- **Hub needs a physical power cycle** — unlikely: the failure is in the Mac-side
  USB2 PHY configuration; the hub is self-powered and enumerates when the host port
  works.
- **USB autosuspend/runtime PM** — rejected: the hub never enumerated once; not a
  runtime-suspend drop.
- **DP hotplug OOB race only** — rejected: display hotplug events fire at boot and
  the DCP connects; the USB hub never appears regardless.

## Proposed fix plan

Short-term (no kernel rebuild, reversible): an early-boot systemd oneshot that
only acts when **all** of these are true: the monitor is attached on port 2, a
DisplayPort sink is connected on the external DCP connector
(`/sys/class/drm/card*-DP-1/status` = `connected`), and hub `0bda:5411` is
missing. It then unbinds and rebinds the port2 `tps6598x` i2c device once.
(The i2c adapter number and the typec `portN` index are both dynamic: the
monitor PD controller appeared as `0-003f`/`port2`, then `3-003f`/`port2`, then
`0-003f`/`port1` across boots. They are discovered from the fixed hardware I2C
address `0x3f` via `/sys/bus/i2c/devices/*-003f/typec/port*` rather than
hardcoded.)
This performs the same SAFE -> DP -> HOST software sequence as a physical replug
(driver `tipd_remove()` calls `tps6598x_disconnect()` -> role NONE / SAFE /
atcphy power-off; re-probe reschedules `cd321x_update_work()` which sends mux
DP and role HOST, with `USB2PHY_SIG_HOST` already set).

Laptop-only boots (no monitor) are a no-op: no partner/DP sink, the script logs
a skip and exits 0 without touching the PD controller. The unit is not ordered
against `display-manager.service`, so it never delays the login screen in either
case. With a monitor attached it completes within a few seconds of boot, before
authentication, so the hub keyboard/mouse are available at login.

Long-term: fix the ordering in `phy_apple_atc` / `dwc3-apple` (do not power on the
USB2 PHY until after `phy_set_mode(usb2)` / host-or-device configuration, or make
`atcphy_usb2_power_on()` wait for the mode) and submit upstream. This needs a
fairydust kernel rebuild and is not required for the immediate fix.

See the implementation plan at
`docs/superpowers/plans/2026-12-20-monitor-usb-hub-boot.md`.

## Update after testing: real root cause (U-Boot handoff)

The kernel-side ordering hypothesis above was falsified: a software rebind of
the port 2 `tps6598x` PD controller (tried both on the wrong port initially and
then on the correct `0-003f`/`port1`) re-registered xHCI and reconnected the
display but the hub still did not enumerate. Upstream issue
[AsahiLinux/linux#554](https://github.com/AsahiLinux/linux/issues/554) describes
this exact symptom and its actual cause:

- U-Boot's `preboot=usb start` initializes the xHCI controller with the attached
  monitor/dock hub.
- U-Boot's `xhci_dwc3` driver lacks `DM_FLAG_ACTIVE_DMA` (or
  `DM_FLAG_OS_PREPARE`), so the controller is still running at handoff to
  Linux; devices present at boot (USB2 hub/dock/storage) then fail to enumerate
  until a cable replug.
- Fixed in U-Boot `d610f703f937` (merged Oct 2026, after the installed
  `uboot-images-armv8-1:2026.07-101.fc45` and Fedora 2026.10).
- Working distribution workaround: put a `uboot.env` on the ESP containing
  the compiled-in default environment with `bootcmd=usb stop; bootflow scan -b`
  (U-Boot reads `uboot.env` from the paired ESP; `CONFIG_ENV_SIZE=0x1f000` in
  the `apple_m1_defconfig` build). Side effect: USB keyboard does not work in
  the U-Boot prompt; the internal keyboard still works.

The `monitor-usb-hub-rebind` systemd service is therefore removed by
`~/asahi-fix/11-install-uboot-env-fix.sh` (rebinding `tps6598x` was
harmful/unhelpful). The fix and rollback are described in that script;
generated env: `~/asahi-fix/files/uboot.env` (from
`~/asahi-fix/gen-uboot-env.py`), installed to `/boot/efi/uboot.env`.

**Verified 2026-12-20 after reboot:** `lsusb` shows `0bda:5411 Realtek RTS5411
Hub`, `card2-DP-1` is `connected`, the monitor-hub keyboard and mouse work at the
plasma login page without any replug, and `monitor-usb-hub-rebind.service` is
gone. `ls -l /boot/efi/uboot.env` shows `-rwx------` due to ESP `fmask=0077`;
U-Boot read it correctly.

## Verification / falsification

- Confirm manually on a fresh boot with the hub missing: soft-rebind `0-003f`,
  then `lsusb` shows `0bda:5411`, `card2-DP-1` returns to `connected`, journal shows
  xHCI re-registration and `usb 1-1 ... USB2.1 Hub`.
- Falsifier for the root cause: if the soft-rebind does **not** make the hub
  enumerate, or if it enumerates but the PHY ordering explanation is wrong, we
  stop and test a kernel-side PHY power-cycle patch instead.

## Rollback

Disable/remove the systemd unit and script; no kernel or boot files are modified.
