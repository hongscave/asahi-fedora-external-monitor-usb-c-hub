# Preface - This Part is Hand Written

I installed Fedora Asahi through their official installer.  But external monitor via USB-C didn't work.  I searched online and found a comment on Reddit that guided me on a github repo using fairydust kernel can make it work.  Though it doesn't really work fully, after a reboot, with the cable already plugged in, the external monitor won't work.  I had to replug it everytime the laptop is rebooted.  So I created this fix (along with other minor fixes) with the help of DeepSeek.  It is stable enough as I've been using it as daily drive.  So far so good.  Here are the scripts and details.  Feel free to use it.  I have a M2 MacBook Air with 24GB Ram, 1TB storage.


# External Monitor + USB-C Hub on Fedora Asahi (Apple M2 MacBook Air)

Working notes, fixes, and scripts for using a **USB-C DisplayPort monitor with a
built-in USB hub** on **Fedora Asahi Remix 45 (KDE Plasma)**, Apple M2 MacBook
Air 13" (`apple,j413`).

The goal is a normal daily-driver experience:

- external monitor works at boot and at the login screen, every boot;
- the monitor's built-in USB hub (keyboard, mouse, Logitech receiver) is
  available at boot **without unplugging/replugging the USB-C cable**;
- the external display and the USB hub keep working across **Fedora kernel
  updates**;
- Bluetooth recovers after suspend/resume;
- captive portals open correctly;
- Ollama/Kilo embeddings stay loaded on the GPU instead of stalling and heating
  the machine.

> **Monitor port:** plug the monitor into the **USB-C port closest to the
> trackpad** (the front-most USB-C port). On this M2 Air only that port is wired
> for DisplayPort by the fairydust DTS; the other USB-C port does not drive an
> external display.

This is a collection of configurations and scripts that worked on one machine.
Read the risks before applying it to yours.

Built on the original [bharambetejas/asahi-fairydust-display](https://github.com/bharambetejas/asahi-fairydust-display)
by Tejas Bharambe and its maintained fork
[rgvxsthi/asahi-fairydust-hdmi-suspend-fix](https://github.com/rgvxsthi/asahi-fairydust-hdmi-suspend-fix);
see [Credits](#credits).

## Tested configuration

- Hardware: Apple M2 MacBook Air 13" (`apple,j413`), external USB-C monitor with
  DisplayPort alt-mode and a built-in Realtek RTS5411 USB2 hub (`0bda:5411`)
- Monitor port: **USB-C port closest to the trackpad** (front-most USB-C port);
  this is the only port wired for DisplayPort in the fairydust DTS
- OS: Fedora Asahi Remix 45, KDE Plasma, Wayland
- Kernel: custom fairydust build `7.3.8-fairydust-fairydust` (Linux 7.3.8,
  built from the fairydust branch with patch 0001 HDMI resume fix)
- U-Boot: `uboot-images-armv8-1:2026.07-101.fc45` (predates the upstream fix
  `d610f703f937`)

## What this fixes

| Problem | Fix | Files |
|---|---|---|
| External monitor missing / `dcp@271c00000` disabled because m1n1 holds a stock DTB | Pin `/boot/dtb` + m1n1 to the fairydust DTB and install a `kernel-install` hook that restores both after stock kernel updates | `scripts/display/01-restore-display-and-pin.sh`, `files/96-fairydust-pin-default.install` |
| Display breaks after `dnf` stock kernel updates | `96-fairydust-pin-default.install` runs after `95-set-boot-entry.install`; keeps fairydust GRUB default and re-runs `update-m1n1` | `files/96-fairydust-pin-default.install`, `scripts/display/03-enable-stock-kernel-updates.sh` |
| Monitor's USB hub never enumerates until a cable replug | U-Boot environment workaround `bootcmd=usb stop; bootflow scan -b` on the ESP (root cause: U-Boot leaves xHCI running at Linux handoff) | `scripts/usb-hub/install-uboot-env.sh`, `scripts/usb-hub/gen-uboot-env.py`, `files/uboot.env` |
| Bluetooth BCM4377 `hci0` dead after suspend/resume | `systemd-sleep` hook resets `hci0` only when BlueZ reports it not powered | `files/50-bluetooth-reset`, `scripts/bluetooth/install-sleep-hook.sh` |
| Captive portal redirects to fedora.org instead of the login page | NetworkManager connectivity override using plain-HTTP `detectportal.firefox.com` | `files/20-connectivity-fedora.conf`, `scripts/network/install-captive-portal.sh` |
| Ollama/Kilo embedding slow, reloading every burst, CPU heat | Remove service throttling, keep the model loaded, remove partial `num_gpu 3` offload from `nomic-embed-text-half`; optional Ollama 0.40.x Vulkan build | `files/ollama-override.conf`, `files/Modelfile`, `scripts/ollama/*` |
| `/boot` filled with old kernels; stock updates blocked | Cleanup helper + re-enable stock kernel updates while retaining a stock fallback | `scripts/display/02-free-boot-space.sh`, `03-enable-stock-kernel-updates.sh`, `05-cleanup-old-kernels.example.sh` |

## How it works

### 1. External display: fairydust DTB and m1n1

The stock Fedora Asahi DTB does not wire the second USB-C port to the external
display controller. The fairydust kernel branch adds the USB-C DisplayPort
alt-mode DTS hacks and the Type-C changes. On this M2 Air, the fairydust DTB
enables `dcp@271c00000` (`apple,t8112-dcpext`) and exposes `card2-DP-1`.

The display failure is not in the kernel: `update-m1n1` bakes the DTBs linked
from `/boot/dtb` into m1n1's `boot.bin` on the ESP. Fedora's
`10-devicetree.install` repoints `/boot/dtb` at every kernel add/remove and
`15-update-m1n1.install` rebakes m1n1 from that, so a stock kernel update or
removal replaces the fairydust DTB with a stock one and the display stops
working on the next boot. `96-fairydust-pin-default.install` runs after
`95-set-boot-entry.install`, restores the fairydust GRUB default,
repoints `/boot/dtb` (relative `dtbs/<kver>`) and reruns `update-m1n1`.

Only **one** USB-C port is wired for DisplayPort by the fairydust DTS hack: the
**USB-C port closest to the trackpad** (the front-most USB-C port). Connect the
monitor there; the other USB-C port will not drive the external display even
when the kernel and DTB are correct.

### 2. Monitor USB hub: U-Boot handoff workaround

On this machine the monitor's Realtek USB2 hub is absent at boot and appears
only after unplugging/replugging the USB-C cable. This is
[AsahiLinux/linux#554](https://github.com/AsahiLinux/linux/issues/554):

- U-Boot's `preboot=usb start` initializes the xHCI controller.
- U-Boot's `xhci_dwc3` driver lacks `DM_FLAG_ACTIVE_DMA`, so the controller is
  still running when Linux starts; devices attached at boot (USB2 hubs/docks)
  then fail to enumerate until a replug.
- U-Boot fixed it in commit `d610f703f937` (merged after release 2026.10).

The working distribution workaround is a `/boot/efi/uboot.env` file on the
paired ESP containing U-Boot's compiled-in default environment with one
change:

```text
bootcmd=usb stop; bootflow scan -b
```

On Apple Silicon, U-Boot stores its environment in the FAT ESP
(`CONFIG_ENV_IS_IN_FAT`, `CONFIG_ENV_FAT_FILE="uboot.env"`,
`CONFIG_ENV_SIZE=0x1f000`). `uboot.env` is 4-byte little-endian CRC32 over the
zero-padded NUL-separated `name=value` strings.

`files/uboot.env` was generated from the installed
`/usr/share/uboot/apple_m1/u-boot-nodtb.bin` defaults by
`scripts/usb-hub/gen-uboot-env.py` (which verifies size, CRC, and contents).
Regenerate it after a U-Boot update if the defaults change. Once a
`uboot-images-armv8` package includes the upstream fix, delete
`/boot/efi/uboot.env` and reboot.

Side effect: a USB keyboard does not work in the U-Boot prompt itself; the
built-in laptop keyboard still works, and Linux/GRUB input works normally.

### 3. Bluetooth recovery after suspend

The Broadcom BCM4377 (`hci0`) can time out after suspend/resume and stay
`Powered: no`. `/etc/systemd/system-sleep/50-bluetooth-reset` runs on `post`
for suspend/hibernate, waits briefly, checks `bluetoothctl show`, and if the
adapter is not powered, writes `1` to
`/sys/class/bluetooth/hci0/reset` (with an `hci_bcm4377` module reload
fallback). It never acts on `pre`, never acts when rfkill has Bluetooth
soft-blocked, and never fails the sleep operation.

### 4. Captive portal

NetworkManager's vendor snippet uses
`http://fedoraproject.org/static/hotspot.txt`. `fedoraproject.org` is
HSTS-preloaded, so browsers upgrade the portal URL to HTTPS and the portal
cannot intercept it. `/etc/NetworkManager/conf.d/20-connectivity-fedora.conf`
shadows the vendor file (same filename in `/etc` wins) and uses the plain-HTTP
`http://detectportal.firefox.com/success.txt` with response `success`.

### 5. Ollama / Kilo embeddings

The Fedora `ollama` 0.24 package and the previous service override caused
several problems:

- partial GPU offload from `PARAMETER num_gpu 3` in `nomic-embed-text-half`
  (it is not a half-precision model), forcing a CPU/GPU split;
- `OLLAMA_KEEP_ALIVE=30s`, `Nice=10`, `CPUWeight=20`, `IOWeight=20` caused
  reloads/shader recompiles between indexing bursts and low priority;
- the old Vulkan backend lacks newer shared-memory iGPU and Honeykrisp fixes.

Phase A (`scripts/ollama/phase-a-config-and-model.sh`) removes the throttling,
sets `OLLAMA_KEEP_ALIVE=-1`, keeps `OLLAMA_VULKAN=1`,
`GGML_VK_VISIBLE_DEVICES=0`, `OLLAMA_IGPU_ENABLE=1`,
`OLLAMA_MAX_LOADED_MODELS=1`, `OLLAMA_NUM_PARALLEL=1`, and recreates
`nomic-embed-text-half` from the plain `files/Modelfile`. The benchmark
(`bench-embed.sh`) compares full GPU offload (`num_gpu: 99`) against CPU-only
(`num_gpu: 0`) and prints `/api/ps`, thermal and CPU pressure. The Ollama
service runs as the `ollama` user, so model creation is done over the API as
the invoking desktop user.

Phase B upgrades to upstream Ollama 0.40.x, which includes newer Vulkan
Honeykrisp support and the 0.40.17 mmap fix for integrated GPUs. The upstream
`ollama-linux-arm64` release tarball is CPU-only, so
`build-ollama-0.40.25.sh` builds from source with
`-DOLLAMA_LLAMA_BACKENDS="vulkan"` into `/opt/ollama-0.40.25`, and
`switch-to-0.40.sh` points the service there while keeping the Fedora package
as fallback. A system GPU driver update (Mesa/Honeykrisp) is not part of this
repo; kernel changes are not the Ollama performance lever.

## Repository layout

```text
├── README.md
├── LICENSE
├── NOTICE.md
├── docs/
│   ├── stability-plan.md                  # full plan + execution record
│   ├── debug-monitor-usb-hub-boot.md      # root-cause investigation (incl. dead ends)
│   └── plan-monitor-usb-hub-boot.md       # early investigations/plan
├── files/
│   ├── 96-fairydust-pin-default.install   # kernel-install hook
│   ├── 50-bluetooth-reset                 # systemd-sleep hook
│   ├── 20-connectivity-fedora.conf        # NetworkManager captive portal
│   ├── ollama-override.conf               # Ollama systemd override
│   ├── Modelfile                          # plain nomic-embed-text model
│   └── uboot.env                          # patched U-Boot environment (0x1f000)
├── scripts/
│   ├── display/                           # fairydust kernel restore/pin/resume/cleanup
│   ├── usb-hub/                           # U-Boot environment workaround
│   ├── bluetooth/                         # sleep hook installer
│   ├── network/                           # captive portal installer
│   └── ollama/                            # Phase A/B config, benchmark, build
└── vendor/
    └── asahi-fairydust-hdmi-suspend-fix/  # maintained fairydust builder + patches (MIT)
```

`vendor/asahi-fairydust-hdmi-suspend-fix/` is copied from
[rgvxsthi/asahi-fairydust-hdmi-suspend-fix](https://github.com/rgvxsthi/asahi-fairydust-hdmi-suspend-fix),
the maintained fork of
[bharambetejas/asahi-fairydust-display](https://github.com/bharambetejas/asahi-fairydust-display)
by Tejas Bharambe, and keeps its MIT license. The original repository contains
the initial build script and patches; the fork adds the HDMI resume patch, the
DTB/pin hook, and build fixes.

## Prerequisites

- Fedora Asahi Remix on Apple Silicon (tested on M2 Air `j413`; other Apple
  chips may differ in DTS names, PD controller addresses, and USB topology).
- Root access via `sudo`; a USB-C monitor with DisplayPort alt-mode (and hub).
- The monitor connected to the **USB-C port closest to the trackpad**
  (front-most port), which is the port wired for DisplayPort.
- For the kernel step: the fairydust build prerequisites (`gcc`, `make`,
  `flex`, `bison`, `bc`, `perl`, `openssl-devel`, `elfutils-libelf-devel`,
  `dwarves`, `dtc`, `python3`, kernel build deps as needed by the builder).
- For optional Ollama Phase B: `scripts/ollama/build-ollama-0.40.25.sh` installs
  Go, CMake, Ninja, gcc/g++, git, `glslc`, `spirv-headers-devel`,
  `vulkan-headers`, `vulkan-loader-devel`.

## Usage

Clone/copy this repository somewhere under your home directory (the scripts
resolve paths relative to their own location). Run the sections you need.

### A. External display and fairydust kernel

If you do **not** already have a fairydust kernel installed, build and install
it with the maintained builder:

```bash
cd ~/asahi-fedora-external-monitor-usb-c-hub/vendor/asahi-fairydust-hdmi-suspend-fix
BRANCH=fairydust LOCALVERSION=-fairydust PATCHES=0001,0003 \
  SET_DEFAULT=1 PIN_HOOK=1 NO_REBOOT=1 JOBS=6 \
  ./asahi-fairydust-build.sh
```

- Accept the source update (the fairydust branch is force-pushed/rebased).
- Patch `0001` adds the HDMI/DP resume reconnect fix; patch `0003` is the USB-C
  DisplayPort delta and reports "already in fairydust" on this branch.
- The builder installs modules, DTBs, kernel, points `/boot/dtb` at the new
  DTBs, runs `update-m1n1`, sets GRUB default, and installs the pin hook.
- Do not blindly pass `ASSUME_YES=1`; review prompts (GRUB timeout, notch).
- Note: exporting `LOCALVERSION=-fairydust` while the kernel also has
  `CONFIG_LOCALVERSION="-fairydust"` produces a doubled name like
  `7.3.8-fairydust-fairydust`; it is cosmetic and the hook/uninstaller match on
  `fairydust`.

If the kernel is already installed but m1n1 has a stock DTB, or you just need
to repair `/boot/dtb` and the pin hook for the running fairydust kernel:

```bash
sudo bash scripts/display/01-restore-display-and-pin.sh
```

If `sudo` times out during install after a long kernel build (the build is
already complete), continue without recompiling:

```bash
EXPECTED_KVER=7.3.8-fairydust-fairydust bash scripts/display/04-resume-kernel-install.sh
```

Reboot with the monitor attached and verify:

```bash
uname -r
cat /proc/device-tree/soc/dcp@271c00000/status      # expect: okay
ls -l /sys/class/drm                                 # expect a card*-DP-1 connector
cat /sys/class/drm/card*-DP-1/status                # expect: connected
readlink /boot/dtb                                   # dtbs/<fairydust-kver>
grubby --default-kernel                              # /boot/vmlinuz-<fairydust-kver>
cat /etc/kernel/fairydust-pinned-kernel
```

Only after the pin hook/default/DTB are verified, re-enable stock kernel
updates:

```bash
sudo bash scripts/display/03-enable-stock-kernel-updates.sh
```

### B. Monitor USB hub at boot (U-Boot environment workaround)

```bash
sudo bash scripts/usb-hub/install-uboot-env.sh
sudo reboot
```

The script verifies `files/uboot.env`, installs it to `/boot/efi/uboot.env`
(backing up any existing file), and removes the obsolete
`monitor-usb-hub-rebind` service if present. After reboot, keep the cable
plugged in:

```bash
lsusb | grep 0bda:5411
cat /sys/class/drm/card*-DP-1/status
```

Expected: hub present and display `connected` at the login screen, with no
replug. If `lsusb` still shows only root hubs, verify
`/boot/efi/uboot.env` exists and check that `uboot-images-armv8` has not been
updated in a way that changed defaults; regenerate with:

```bash
python3 scripts/usb-hub/gen-uboot-env.py
sudo bash scripts/usb-hub/install-uboot-env.sh
```

When a future `uboot-images-armv8` includes U-Boot `d610f703f937` (newer than
2026.10), remove `/boot/efi/uboot.env` and reboot to use stock behavior.

### C. Bluetooth and captive portal

```bash
sudo bash scripts/bluetooth/install-sleep-hook.sh
sudo bash scripts/network/install-captive-portal.sh
```

Suspend/resume once to verify Bluetooth returns, and test the portal on a
public Wi-Fi. Roll back by deleting
`/etc/systemd/system-sleep/50-bluetooth-reset` or
`/etc/NetworkManager/conf.d/20-connectivity-fedora.conf`.

### D. Ollama / Kilo embeddings

Phase A (safe, no rebuild):

```bash
sudo bash scripts/ollama/phase-a-config-and-model.sh
```

Optional Phase B (source build with Vulkan, run as your normal user):

```bash
bash scripts/ollama/build-ollama-0.40.25.sh
sudo bash scripts/ollama/switch-to-0.40.sh
```

Verify:

```bash
ollama --version
ollama ps
journalctl -u ollama -b --no-pager | grep -E 'Vulkan|ggml_vulkan|inference compute'
```

The benchmark compares GPU vs CPU warm embedding latency; keep the faster
backend. The Fedora 0.24 packages remain installed as fallback; restore the
saved `override.conf.bak.*` and `systemctl restart ollama` to revert.

### E. Cleanup (optional, machine-specific values)

`scripts/display/05-cleanup-old-kernels.example.sh` removes an old custom
fairydust kernel, stale loader entries, and old kernel-devel packages while
keeping the running/pinned kernel and the stock fallback. **Edit/override the
version variables at the top for your system before running.** The stock
Fedora Asahi kernel is kept because the protected
`asahi-platform-metapackage-core` requires `kernel-16k-modules-extra`;
removing it fails or breaks the metapackage.

## Rollback

- **U-Boot env workaround:** `sudo rm -f /boot/efi/uboot.env && sudo reboot`
  (restore `/boot/efi/uboot.env.pre-fix-backup` if one exists).
- **Fairydust pin hook:** `sudo rm -f /etc/kernel/install.d/96-fairydust-pin-default.install /etc/kernel/fairydust-pinned-kernel`,
  then reinstall a stock kernel and select it in GRUB. The vendored
  `asahi-fairydust-uninstall.sh` can remove custom kernels too.
- **Bluetooth hook:** `sudo rm -f /etc/systemd/system-sleep/50-bluetooth-reset`.
- **Captive portal:** `sudo rm -f /etc/NetworkManager/conf.d/20-connectivity-fedora.conf && sudo systemctl restart NetworkManager`.
- **Ollama:** restore `/etc/systemd/system/ollama.service.d/override.conf.bak.*`
  (or `.bak.pre-0.40`) and `sudo systemctl daemon-reload && sudo systemctl restart ollama`.

## Risks and caveats

- fairydust is an experimental branch. Only one USB-C port is wired for
  DisplayPort in the DTS hack; `ps_atc1_common` is forced always-on (small
  battery impact); hotplug can be less robust than a stock platform; the custom
  kernel is built with module signing disabled and is not RPM-managed.
- Rebuilding the fairydust kernel takes a long time (1h+ on this machine with
  `JOBS=6`); re-running the builder is the update path. Plan for `/boot` space
  (~200MB per kernel).
- `uboot.env` replaces U-Boot's whole compiled-in default environment. If a
  future `uboot-images-armv8` changes its default environment and you edit
  `/boot/efi/uboot.env` manually, regenerate it from the new binary with
  `gen-uboot-env.py`; or better, delete it once the package contains
  `d610f703f937`. The workaround disables USB keyboard input in the U-Boot
  prompt.
- The earlier idea of rebinding the Type-C PD controller (`tps6598x`) does
  **not** fix the hub bug and can wedge the Apple ATC PHY; see
  `docs/debug-monitor-usb-hub-boot.md`. It is intentionally not included here.
- Ollama Phase B requires a long source build and network access; the
  prebuilt upstream arm64 tarball is CPU-only. GPU performance on base M2
  depends on Mesa Honeykrisp and may vary with Fedora updates; always benchmark
  GPU vs CPU.
- Scripts contain values specific to the tested machine (kernel versions,
  `apple,j413` DTB names, `0bda:5411` hub, PD controller address `0x3f`). Check
  them before running on different hardware.

## Further reading

- `docs/stability-plan.md` — full plan, reasoning, execution record and
  verification commands from the actual setup session.
- `docs/debug-monitor-usb-hub-boot.md` — how the hub issue was diagnosed and
  the U-Boot root cause.
- Upstream fairydust builder and patches:
  <https://github.com/rgvxsthi/asahi-fairydust-hdmi-suspend-fix>
- AsahiLinux/linux#554 (USB device attached at boot not enumerated):
  <https://github.com/AsahiLinux/linux/issues/554>

## Credits

- **Original project:** [bharambetejas/asahi-fairydust-display](https://github.com/bharambetejas/asahi-fairydust-display)
  by **Tejas Bharambe** — the original fairydust build script, patches, and
  approach for USB-C external displays on Fedora Asahi (MIT License). This
  repository is a follow-up that builds on that work.
- **Maintained fork (vendored here):** [rgvxsthi/asahi-fairydust-hdmi-suspend-fix](https://github.com/rgvxsthi/asahi-fairydust-hdmi-suspend-fix)
  by **Tejas Bharambe** — adds the DP2HDMI resume reconnect patch (0001), the
  `96-fairydust-pin-default.install` DTB/GRUB pin hook, the uninstaller, and
  build fixes (MIT License).
- **Asahi Linux team** (marcan, Sven Peter, Janne Grunau, and contributors) for
  the kernel, the `fairydust` branch, m1n1, and the Apple Silicon drivers.
- **U-Boot xHCI fix:** `u-boot/u-boot@d610f703f937` (`DM_FLAG_ACTIVE_DMA` on
  `xhci_dwc3`), and the reporters in
  [AsahiLinux/linux#554](https://github.com/AsahiLinux/linux/issues/554) who
  documented the `uboot.env` workaround.
- **Fedora Asahi Remix** packaging and community for `uboot-images-armv8`, m1n1
  and kernel-install integration.

## License

MIT — see `LICENSE` and `NOTICE.md`. The vendored fairydust tooling retains its
own MIT license under `vendor/asahi-fairydust-hdmi-suspend-fix/LICENSE`.
