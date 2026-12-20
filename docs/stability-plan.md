# Asahi Fedora (M2 MacBook Air) stability plan

Executed on 2026-12-20 on `apple,j413` (M2 MacBook Air 13", Fedora Asahi Remix).
This document records the plan that was executed and the resulting system state,
so future work can improve or optimise from a known baseline.

---

## 1. Goal

Restore USB-C external display output now, make it survive Fedora kernel updates, and fix the Bluetooth, mouse-scroll, captive-portal, and Ollama/embedding problems on this main machine without turning every kernel update into a manual recovery.

## 2. Current evidence at planning time (2026-12-20)

- Machine: Apple M2 MacBook Air 13" (`apple,j413`), Fedora Asahi Remix, running `7.3.7-fairydust+`.
- **Display failure root cause was proven:** the live device tree had `soc/dcp@271c00000` (the external display controller, `apple,t8112-dcpext`) set to `disabled` and had no `displayport` property; `/sys/class/drm` only exposed `card2-eDP-1`. The fairydust DTB at `/boot/dtbs/7.3.7-fairydust+/apple/t8112-j413.dtb` did contain `displayport` and `dp-xbar`, so the kernel was fine. The DTB baked into m1n1's `boot.bin` on the ESP was a stock Fedora DTB.
- **Why the DTB was wrong:** Fedora's `10-devicetree.install` repoints `/boot/dtb` at every kernel add/remove, and `15-update-m1n1.install` then bakes that stock DTB into m1n1. The original builder had no hook restoring `/boot/dtb`/m1n1 after a kernel transaction. The maintained fork (`rgvxsthi/asahi-fairydust-hdmi-suspend-fix`) documents this exact failure and ships a tested `96-fairydust-pin-default.install` hook.
- **Display cannot be split into a standalone module:** the fairydust delta is small (13 commits / ~17 files: USB-C alt-mode DTS hacks for t81xx/t6xxx, two `typec_tipd` commits, two config commits) but it changes the DTB and an existing kernel driver, and must match the kernel. The practical "permanent" solution is a pinned fairydust kernel + DTB, not an out-of-tree display module.
- **Bluetooth:** the running 7.3.7-fairydust+ tree already contained `b28ee18065cb` ("Bluetooth: Add Broadcom channel priority commands"). Remaining known BCM4377 issues are post-suspend firmware timeouts (hci0 command 0x0c01 tx timeout, adapter permanently "Powered: no") and rfkill/Wi-Fi coexistence wedges. `/sys/class/bluetooth/hci0/reset` exists and can reset the controller without a reboot.
- **Mouse scroll:** `~/.config/kcminputrc` has `NaturalScroll=true` for both `Logitech Signature M650 L` and `Logitech USB Receiver Mouse`. User preference is confirmed: **default to inverted/natural scroll (macOS-style) on the mouse as well as the touchpad**. Solaar config shows the M650 L is active through the Logitech receiver. The Apple MTP touchpad has no `NaturalScroll` override. The virtual trackpad from `linux-3-finger-drag` only emits relative motion, so it was not the cause.
- **Captive portal:** the vendor config `/usr/lib/NetworkManager/conf.d/20-connectivity-fedora.conf` uses `http://fedoraproject.org/static/hotspot.txt`. `fedoraproject.org` is HSTS-preloaded, so browsers upgrade the connectivity/login URL to HTTPS and the portal cannot intercept it; users land on fedora.org instead of the login page. This matches the known Fedora discussion issue.
- **Ollama / GPU:** Fedora `ollama` **0.24.0-4.fc45** (built July 2026) + `ollama-vulkan` were installed, together with Mesa 26.2.8 (Honeykrisp) and `/usr/share/vulkan/icd.d/asahi_icd.aarch64.json`; `/dev/dri/renderD128` is mode 666 and the service user is in `video,render`. So the GPU is visible to the OS; this is not a missing-driver problem. Real causes of the slowness:
  1. **Stale Ollama/backend.** Fedora 45 ships 0.24.0 while upstream is 0.40.25 (Dec 19) and Fedora Rawhide already has 0.40.18; COPR `ngompa/ollama-latest` has a Fedora 45 aarch64 build at 0.35.1. The installed `libggml-vulkan.so` is from July 16 and lacks newer Honeykrisp/Apple-GPU tuning; 0.40.17 specifically fixed Vulkan mmap allocation on integrated/shared-memory GPUs.
  2. **Wrong model offload.** Kilo indexes with `nomic-embed-text-half` (`FROM nomic-embed-text:latest`, `PARAMETER num_gpu 3`). That is not a half-precision model; it forces a partial GPU offload with most layers on CPU, which is the worst of both worlds.
  3. **Deliberate throttling/reloading.** Override set `OLLAMA_KEEP_ALIVE=30s`, `Nice=10`, `CPUWeight=20`, `IOWeight=20`, `OLLAMA_NUM_PARALLEL=1`. This unloaded the model between indexing bursts (reload + Vulkan shader recompile), lowered CPU priority, and serialised requests.
  4. **Userspace driver gap, not kernel.** Stock Mesa/Honeykrisp on M2 is behind Metal: llama.cpp/Ollama treat Honeykrisp as a generic Vulkan GPU (no Apple vendor ID), M2 does not get matrix-core acceleration, and there is no hardware compute preemption (heavy prefill can lag the desktop). Upstream llama.cpp patches and private Mesa Honeykrisp branches show gains, but they are experimental and target specific chips (M1/M2 Max/Ultra more than base M2).
  5. CPU boost was `0` because tuned's `balanced-battery` profile is active on battery while AC is offline; that is power policy, not a fault. For a 137M F16 embedding model, CPU may still beat a poorly tuned GPU path, so the backend must be chosen by benchmark.
- Disk: `/` and `/home` had ~249 GB free. `/boot` is a separate 974 MB partition with only ~323 MB free. `~/linux-fairydust` was already 32 GB.
- No `display-setup.sh`, fairydust autostart, or fairydust udev hotplug rule was present; KDE Wayland (KWin) handles outputs. Do not reintroduce the xrandr display script.

## 3. Plan — expected files changed

- `/boot/dtb` symlink and ESP `/run/.system-efi/m1n1/boot.bin` (via `update-m1n1`) — restore fairydust DTB now.
- `~/asahi-fairydust-hdmi-suspend-fix/` (new) and `~/linux-fairydust/` — maintained builder and refreshed fairydust source/build.
- `/etc/kernel/install.d/96-fairydust-pin-default.install` and `/etc/kernel/fairydust-pinned-kernel` — keep fairydust as GRUB default and keep its DTB in m1n1 across stock kernel transactions.
- `/etc/dnf/dnf.conf` (and any versionlock entry) — stop excluding stock kernels once the pin hook is verified.
- `/etc/systemd/system-sleep/50-bluetooth-reset` — recover a dead hci0 after suspend/resume.
- `~/.config/kcminputrc` (applied through KDE input settings) — make mouse scroll direction consistent for both Logitech identities.
- `/etc/NetworkManager/conf.d/20-connectivity-fedora.conf` (override vendor file) — HSTS-free connectivity check for captive portals.
- `/etc/systemd/system/ollama.service.d/override.conf`, `~/ollama-config/Modelfile`, and optionally `~/.config/kilo/kilo.jsonc` — remove deliberate throttling, keep the model warm, and choose the fastest backend.
- Newer Ollama build installed under `/opt/ollama-0.40.x/` (or rebuilt Fedora RPM) with its Vulkan backend — replace the stale 0.24.0 runtime only after benchmarking against the packaged fallback.
- Optional private Honeykrisp Mesa ICD directory under `~/` selected only by the Ollama service via `VK_DRIVER_FILES` — advanced performance experiment; system Mesa stays untouched.

## 4. Plan — tasks (in order)

### Task 1. Restore the external display immediately (no rebuild)

1. Connect the monitor to the **USB-C port closest to the trackpad** (the front-most USB-C port; this is the port used by fairydust for `j413` — only one USB-C port drives display) and keep it connected during boot.
2. Point `/boot/dtb` at the installed fairydust DTBs using a **relative** target (as Fedora writes it, `/boot` is its own partition): `dtbs/<kver>`.
3. Run `sudo update-m1n1` to rebake m1n1's `boot.bin` from that directory.
4. Reboot with the monitor attached. KDE Wayland should bring up DP-1 automatically; no xrandr/display script is needed.

Verification after reboot:

- `uname -r` is the fairydust kernel.
- `/proc/device-tree/soc/dcp@271c00000/status` reads `okay`.
- A recursive grep of `/proc/device-tree` finds `displayport`.
- `/sys/class/drm/card*-DP-1/status` reads `connected`; KWin shows the external output.
- If still black: collect `journalctl -b -k` lines matching `dcp|dptx|typec|tipd`, try one physical replug, and check whether the monitor is on the supported port. Do not debug by reinstalling the kernel first.

Known residual hiccup: fairydust is experimental and hotplug/re-boot power sequencing is not fully fixed upstream. Best practice is to boot with the cable already attached and avoid unnecessary replugging while running (hotplug can wedge `dcpext`). If boot occasionally misses the display, try toggling the output in KDE Display Configuration before a physical replug; capture logs if it becomes frequent.

### Task 2. Make the display survive kernel updates (pin hook + refreshed fairydust kernel)

1. Check `/boot` space before building/installing: remove the oldest unused stock kernel (`kernel-16k-core-7.2.12-402...`) with `dnf remove` if needed. Target at least ~150 MB free in `/boot`.
2. Clone/use the maintained builder `rgvxsthi/asahi-fairydust-hdmi-suspend-fix`. Re-run it against the existing checkout so it fetches the current fairydust tip; the local tree was behind the branch and its old builder could not rebuild while running a custom kernel (it looked for `/boot/config-7.3.7-fairydust+`, which does not exist; the fork falls back to a distro config correctly).
3. Run it with `BRANCH=fairydust`, `LOCALVERSION=-fairydust`, `PATCHES=0001,0003`, `SET_DEFAULT=1`, `PIN_HOOK=1`, `NO_REBOOT=1`. Accept the source update. Patch 0001 (HDMI resume) is harmless on this machine; patch 0003 is the USB-C delta and self-skips on the fairydust branch. Skip the optional BORE patch unless wanted. Review prompts instead of blindly using `ASSUME_YES=1` (the builder also touches GRUB timeout and `show_notch`).
4. Let the build install modules/DTBs, relink `/boot/dtb` relative, update m1n1, set the new fairydust kernel as GRUB default, and install `/etc/kernel/install.d/96-fairydust-pin-default.install` plus `/etc/kernel/fairydust-pinned-kernel`.
5. Reboot into the new kernel; re-run the Task 1 verification. Also verify `grubby --default-kernel` names the fairydust kernel, `/boot/dtb` resolves to its `dtbs/<kver>`, and the pin record contains that version.

How to update later: re-run the same builder and accept the source update; it is the update mechanism for the custom kernel. This "better kernel" is the latest fairydust branch with the maintained build/pin tooling; it fixes display and picks up newer Asahi fixes, but it is not a performance kernel for Ollama (that is Mesa/userspace work, Task 7).

### Task 3. Re-enable normal stock kernel updates safely

Do this only after Task 2's hook is installed and verified.

1. Remove `excludepkgs=kernel*` from `/etc/dnf/dnf.conf` (and remove any stale versionlock entry that pins the custom kernel) so Fedora security/kernel updates flow normally.
2. Confirm the pin hook runs after `95-set-boot-entry.install` and restores both the GRUB default and `/boot/dtb`/m1n1 after a stock kernel install. On the next stock kernel update, verify before rebooting that `grubby --default-kernel` is still fairydust and `/boot/dtb` points at its dtbs. If the hook ever fails, repair `/boot/dtb` and rerun `update-m1n1`.
3. Keep the hook and pin record in place while fairydust is the default. When the USB-C DisplayPort work lands in the Asahi/Fedora stock kernel, remove the custom kernel and hook and return to stock.

### Task 4. Bluetooth reliability

1. Capture the actual symptom on the next failure: `journalctl -b -u bluetooth -k` filtered for `hci0|hci_bcm4377|brcmfmac|tx timeout|firmware`, plus `bluetoothctl show` and `bluetoothctl devices`. The current kernel already carries the Broadcom ACL priority commit.
2. For the common post-suspend adapter death (tx timeout / adapter reports `Powered: no`): add an executable `/etc/systemd/system-sleep/50-bluetooth-reset` hook. On `post` for suspend/hibernate, wait briefly for `hci0`, check whether BlueZ reports the adapter powered; if not, write `1` to `/sys/class/bluetooth/hci0/reset` and log the result. Use module reload of `hci_bcm4377` only as fallback. Do not reset unconditionally on every resume unless testing shows it is needed.
3. Avoid toggling Bluetooth with rfkill or powering the adapter off/on; disconnect individual devices with `bluetoothctl disconnect`. If the controller is wedged, `echo 1 | sudo tee /sys/class/bluetooth/hci0/reset` is the emergency recovery (reboot is the last resort).
4. Only if the symptom is A2DP audio stutter: apply the Asahi `asahi-bt-a2dp-fix` systemd workaround (sends the Broadcom vendor command `0x3f 0x57`); the kernel support is present, but BlueZ may not mark audio sockets with the needed priority in this release.
5. If the symptom is tied to 2.4 GHz Wi-Fi coexistence (Wi-Fi firmware crash followed by Bluetooth loss), prefer 5 GHz Wi-Fi for audio use and keep both stacks updated via the fairydust rebuild; there is no complete userspace fix.

Verification: after a suspend/resume cycle, the adapter is powered and a paired device reconnects without a manual reset; repeat once after reboot.

### Task 5. Mouse scroll direction

1. In KDE System Settings → Mouse & Touchpad, explicitly set inverted/natural scrolling (`NaturalScroll=true`) for both `Logitech Signature M650 L` and `Logitech USB Receiver Mouse` so the setting persists under both device identities. Apply through the settings UI or KWin D-Bus so KWin persists it; avoid editing `kcminputrc` under a running session if KWin may overwrite it. This matches the current values and the user's confirmed macOS-style preference.
2. Keep the Apple MTP touchpad's macOS-style behavior as is; its `ScrollFactor=0.3` is intentional. The virtual trackpad's natural-scroll flag only affects relative motion during three-finger drag and can be ignored.
3. Test scrolling on a long page with the Logitech receiver, and again with the same mouse over Bluetooth if it is paired that way. Both identities must scroll in the same inverted/natural direction.

### Task 6. Captive portal login

1. Override the vendor connectivity snippet by creating `/etc/NetworkManager/conf.d/20-connectivity-fedora.conf` (same filename shadows `/usr/lib/NetworkManager/conf.d/20-connectivity-fedora.conf`): enable connectivity checking, use the plain-HTTP Firefox endpoint `http://detectportal.firefox.com/success.txt` with response `success` and a 300 s interval. Verify the endpoint returns exactly `success` and is HTTP-only/no HSTS before finalizing.
2. Restart NetworkManager and verify `NetworkManager --print-config` shows the new URI/response (not fedoraproject.org), and that runtime `ConnectivityCheckEnabled` is true with no override in `/var/lib/NetworkManager/NetworkManager-intern.conf`.
3. Keep DNS plain (no DNS-over-TLS is configured). On a public Wi-Fi, verify `nmcli general connectivity` reports `portal` and the Plasma login button opens the portal login page. If Plasma does not offer the button, open the plain-HTTP check URL (or `http://neverssl.com`) directly; never use an HTTPS/HSTS site to trigger the portal.
4. Package updates may replace the vendor `/usr/lib` file, but the `/etc` override remains.

### Task 7. Ollama / embedding performance and heat

Kernel decision: rebuilding the kernel (Task 2) is for display and stability; it is **not** the GPU performance lever. The Asahi kernel DRM driver already exposes the GPU; LLM performance is decided by Mesa's Honeykrisp Vulkan driver and Ollama's bundled llama.cpp Vulkan backend. Do not add speculative kernel patches for Ollama.

**Phase A — fix the self-inflicted slowdowns and establish a baseline**

1. Confirm the GPU stack: run `vulkaninfo --summary` as the `ollama` service user and inspect the `ollama` service journal at startup. It must show the Apple M2 Honeykrisp device, not llvmpipe/lavapipe. Do not assume `GGML_VK_VISIBLE_DEVICES=0` is correct until the device list confirms it.
2. Record a baseline with the current setup: warm `/api/embed` timing on representative chunks, `ollama ps` processor line, wall time, CPU load and `/sys/class/thermal/thermal_zone0/temp`.
3. Update `/etc/systemd/system/ollama.service.d/override.conf`: remove `Nice=10`, `CPUWeight=20`, `IOWeight=20`; set `OLLAMA_KEEP_ALIVE=-1` (or at least 30m) so Kilo indexing does not trigger a model reload and Vulkan shader recompile between bursts; keep `OLLAMA_MAX_LOADED_MODELS=1`; set `OLLAMA_NUM_PARALLEL` to 2–4 only if benchmark improves. Keep `OLLAMA_VULKAN=1` and `OLLAMA_IGPU_ENABLE=1` for now. Reload and restart Ollama.
4. Fix the model: replace the Modelfile with plain `FROM nomic-embed-text:latest` and remove `PARAMETER num_gpu 3`; recreate `nomic-embed-text-half`. Benchmark full GPU offload (auto or `num_gpu 99`) against CPU-only (`num_gpu 0`, Vulkan disabled for that run) with the model warm. Never keep a partial CPU/GPU split as the permanent setup; 274 MB fits entirely in unified memory.
5. Expected immediate result: multi-second pauses and needless CPU heat disappear because the model stays loaded and runs on one backend. If `ollama ps` still shows 100% CPU, slow times, or Vulkan errors, continue to Phase B.

**Phase B — upgrade Ollama (largest safe GPU performance win on this machine)**

6. Target Ollama **>= 0.40.17** (Fedora Rawhide has 0.40.18; upstream has 0.40.25), which includes newer llama.cpp Vulkan/Honeykrisp support and the 0.40.17 fix that uses mmap on integrated/shared-memory GPUs. Options, in order:
   - Quick tested uplift: Fedora 45 aarch64 packages from COPR `ngompa/ollama-latest` (currently 0.35.1); useful but predates the 0.40.17 mmap fix.
   - Preferred: build the upstream 0.40.x release from source with the Vulkan backend for aarch64 (Ollama development docs: CMake + `-DOLLAMA_LLAMA_BACKENDS="vulkan"`; prerequisites include Go, CMake, Ninja, GCC/Clang, `glslc`, `spirv-headers-devel`, `vulkan-headers`, `vulkan-loader-devel`), install under `/opt/ollama-0.40.x`, and point the service's `ExecStart` at that binary while keeping the Fedora 0.24.0 packages as fallback.
   - Alternative: rebuild Fedora Rawhide's 0.40.18 source RPM for Fedora 45 if the source build hits packaging problems.
7. Verify `ollama --version`, the service journal listing `Vulkan0 ... Apple M2`, and `ollama ps` showing 100% GPU for full offload. Repeat the Phase A benchmark on the new build (full GPU vs CPU); pick the faster backend and check the journal for GPU faults or pinned-memory errors.
8. Keep Kilo's embedding vector compatibility: either recreate `nomic-embed-text-half` from the fixed plain model and keep the name, or switch `kilo.jsonc` indexing to `nomic-embed-text` and rebuild the index; both are 768-dimensional.

**Phase C — only if stock Mesa + latest Ollama is still not good enough (advanced, experimental)**

9. Do not replace system Mesa because KDE and the display depend on it. If needed, build a private Honeykrisp Vulkan ICD from an M2-relevant performance branch (for example `omacom/mesa` or `aurora-silicon/mesa`) into a home directory with its own ICD JSON, and point **only the Ollama service** at it with `VK_DRIVER_FILES`. Confirm kernel UAPI compatibility with the running fairydust kernel and that the desktop remains on stock Mesa. Keep it only if benchmarks improve with no GPU faults, hangs, or wrong output; revert by unsetting `VK_DRIVER_FILES`. Base-M2 support in these branches is less validated than M2 Max/Ultra, and GPU compute preemption is limited, so this can cause desktop lag or wedges.
10. If Ollama still cannot use the GPU efficiently enough, evaluate a current upstream `llama.cpp` Vulkan build (release arm64 Vulkan archive or source) for embedding, or accept CPU-only for this small model with tuned threads on AC power. Do not mix Rawhide system libraries or replace system Mesa for this.

Verification: `ollama --version`; service journal device line; `ollama ps` backend; timed embedding and real Kilo index run faster than baseline; thermal/load recorded; no GPU faults or pinned-memory errors; desktop stays responsive during indexing.

## 5. Risks and assumptions (from planning)

- Fairydust is experimental: only one USB-C port drives display, `ps_atc1_common` is forced always-on (battery cost), hotplug can be flaky, and the custom kernel is built with module signing disabled.
- `/boot` was tight (~323 MB free) before cleanup; installing another kernel/initramfs is tight.
- A custom kernel installed by `make install` is not RPM-managed; re-running the maintained builder is the only update path. Removing the pin hook while fairydust is default will let the next stock kernel update break the display again.
- Bluetooth symptom was not yet backed by logs; the sleep-reset hook addresses the known BCM4377 resume timeout. The A2DP workaround should only be applied if stuttering audio is the symptom.
- Vulkan on Asahi for a 137M-parameter embedding model may lose to CPU on the stock 0.24.0 backend; benchmark full GPU vs CPU after fixing config and again after upgrading Ollama. Partial GPU offload is never the final state.
- Upgrading Ollama means building an aarch64 Vulkan binary (or using a COPR/Rawhide-rebuilt package); the upstream arm64 release tarball is CPU-only, so a source build is required for Vulkan.
- The refreshed kernel is a maintenance/display fix, not an Ollama speed fix; the GPU stack work is in Mesa/Ollama userspace.
- No portal can be tested off-site; validation relies on config checks and one real public-Wi-Fi login.

## 6. Execution record (2026-12-20)

### Completed

- **Display restored and verified:** `/boot/dtb` is a relative symlink to `dtbs/7.3.8-fairydust-fairydust`; `update-m1n1` rebaked m1n1's `boot.bin`. After reboot:
  - `uname -r` = `7.3.8-fairydust-fairydust`
  - `/proc/device-tree/soc/dcp@271c00000/status` = `okay`
  - `/sys/class/drm/card2-DP-1/status` = `connected`
- **Kernel rebuilt from the maintained fork** `~/asahi-fairydust-hdmi-suspend-fix` (source tip `aa80b0df8c5a`, Linux 7.3.8). Patches: `0001` applied (HDMI resume), `0003` already present in fairydust.
  - Note: the kernel version is `7.3.8-fairydust-fairydust` because `LOCALVERSION=-fairydust` was exported into the environment while `CONFIG_LOCALVERSION` was also `-fairydust`. The pin hook and uninstaller match on `fairydust`, so this is cosmetic. Do not change it without a full rebuild.
  - After the first build, install was completed without recompiling via `~/asahi-fix/resume-install.sh`.
- **Pin hook installed:** `/etc/kernel/install.d/96-fairydust-pin-default.install` and `/etc/kernel/fairydust-pinned-kernel` (currently `7.3.8-fairydust-fairydust`). GRUB menu timeout set to 5s.
- **Stock kernel updates re-enabled:** `excludepkgs=kernel*` removed from `/etc/dnf/dnf.conf`; backup at `/etc/dnf/dnf.conf.bak.pre-plan`. No versionlock entries.
- **Bluetooth resume hook installed:** `/etc/systemd/system-sleep/50-bluetooth-reset` (only resets when BlueZ reports `hci0` not powered; skips when rfkill soft-blocked; module reload fallback). Hook syntax checked and dry-run against a healthy adapter.
- **Mouse scroll:** already configured correctly in `~/.config/kcminputrc` for both Logitech identities (`NaturalScroll=true`); no change needed. Touchpad `ScrollFactor=0.3` preserved.
- **Captive portal override installed:** `/etc/NetworkManager/conf.d/20-connectivity-fedora.conf` uses `http://detectportal.firefox.com/success.txt` with `success`; endpoint verified to return `success`.
- **Ollama Phase A applied:** `/etc/systemd/system/ollama.service.d/override.conf` now has no Nice/CPUWeight/IOWeight throttling, adds `OLLAMA_KEEP_ALIVE=-1`, keeps `OLLAMA_VULKAN=1`, `GGML_VK_VISIBLE_DEVICES=0`, `OLLAMA_IGPU_ENABLE=1`, `OLLAMA_NUM_PARALLEL=1`, `OLLAMA_MAX_LOADED_MODELS=1`. Backup at `override.conf.bak.pre-plan`. `~/ollama-config/Modelfile` fixed to plain `FROM nomic-embed-text:latest` and `nomic-embed-text-half` recreated. Service active; journal shows `Vulkan0 ... Apple M2 (G14G B0)`.
- **Cleanup performed:** old custom kernel `7.3.7-fairydust+` (vmlinuz, initramfs, `/boot/dtbs/7.3.7-fairydust+`, `/usr/lib/modules/7.3.7-fairydust+`, loader entry) was removed; `/boot` gained ~176 MB (now ~530 MB free). `~/asahi-fix/09-cleanup-old-kernels.sh` was revised to also remove the stale `7.2.12` loader entry and the old `kernel-16k-devel` packages for 7.3.4/7.2.12.
  - The stock `7.3.4-401.asahi.fc45.aarch64+16k` kernel is intentionally **kept**: removing it fails because the protected `asahi-platform-metapackage-core` requires the unversioned `kernel-16k-modules-extra`. It remains as the boot fallback.
  - The stock 7.3.4 config was saved to `~/asahi-fix/stock-config-7.3.4-401.asahi.fc45.aarch64+16k` and `/boot/config-7.3.4-401.asahi.fc45.aarch64+16k.fallback` so future builder runs still have a distro config baseline.
- **Monitor USB-C hub boot issue — real root cause and fix (2026-12-20):** the monitor hub (`0bda:5411`) not enumerating at boot is an AsahiLinux/linux#554 bug at the **U-Boot → Linux handoff**: U-Boot `preboot=usb start` leaves the xHCI controller running because `xhci_dwc3` lacks `DM_FLAG_ACTIVE_DMA` (fixed in U-Boot commit `d610f703f937`, after the installed 2026.07 and 2026.10 releases). The earlier kernel-side hypothesis and the `monitor-usb-hub-rebind` service were wrong: unbinding/rebinding `tps6598x` does not fix it and can wedge the ATC PHY, so `11-install-uboot-env-fix.sh` removes that service. Fix via U-Boot environment file `/boot/efi/uboot.env` containing the compiled-in defaults with `bootcmd=usb stop; bootflow scan -b` (file `uboot.env` in `files/`, generated/verified by `scripts/usb-hub/gen-uboot-env.py`; ESP environment size `0x1f000`, filename `uboot.env`). Install with `sudo bash ~/asahi-fix/11-install-uboot-env-fix.sh`; roll back by deleting `/boot/efi/uboot.env`. Side effect: USB keyboard does not work in the U-Boot prompt (laptop keyboard still works). **Verified working after reboot:** monitor hub `0bda:5411` enumerates at boot, external DP `connected`, keyboard and mouse from the monitor hub usable at the login screen, old service gone. `uboot.env` appears as `-rwx------` because the ESP is mounted with `fmask=0077`; U-Boot reads it fine. When a future `uboot-images-armv8` includes the upstream fix (post-2026.10), delete `/boot/efi/uboot.env` and update; until then, regenerating it after a U-Boot update is not required unless the default env changes. Details: `docs/debug-monitor-usb-hub-boot.md`.

### Not done yet / follow-ups

- **Ollama Phase B not built:** `~/asahi-fix/build-ollama-0.40.25.sh` builds upstream v0.40.25 with Vulkan for aarch64 into `/opt/ollama-0.40.25`; `~/asahi-fix/08-switch-ollama-0.40.sh` switches the service and benchmarks. Needs `sudo dnf install golang cmake ninja-build gcc gcc-c++ glslc spirv-headers-devel vulkan-headers vulkan-loader-devel`. Keep Fedora 0.24 as fallback.
- **Ollama Phase C** (private Honeykrisp Mesa) intentionally not attempted; only if Phase B is still insufficient.
- **Suspend/resume test** with monitor and Bluetooth should be done once and logs captured if anything fails.
- **Real captive-portal login** still needs testing on public Wi-Fi.
- **Stock fallback kernel remains installed** (`7.3.4-401.asahi.fc45.aarch64+16k`) because it is required by the protected Asahi metapackage; it is not used day-to-day and the pin hook keeps fairydust as default. The stock config backup also allows future rebuilds.

### Improvement ideas for next time

- Fix the builder's `LOCALVERSION` handling (`export -n LOCALVERSION` after reading it) to avoid the doubled `-fairydust-fairydust` suffix.
- Add a true `--resume-install` path to the builder so a sudo timeout after a 1+ hour build does not require a separate script.
- Consider copying the stock config automatically before any stock kernel removal, or teach the builder to look in `~/asahi-fix/stock-config-*` as fallback.
- After Phase B, benchmark `/api/embed` GPU vs CPU with real Kilo index chunks and record numbers here for future comparison.
- If fairydust's USB-C DisplayPort support lands in the Asahi stock kernel, retire the custom kernel: remove the pin hook, delete `/etc/kernel/fairydust-pinned-kernel`, reinstall the stock kernel, and return to stock updates.
- Optional long-term fix for the monitor hub: patch `atcphy`/`dwc3-apple` so the USB2 PHY is powered on only after `phy_set_mode(usb2, HOST/DEVICE)` is applied; needs a fairydust rebuild and hardware validation, and allows removing the `monitor-usb-hub-rebind` service.

## 7. Key paths

- Maintained fork: `~/asahi-fairydust-hdmi-suspend-fix/`
- Kernel source: `~/linux-fairydust/`
- One-shot fix scripts and artifacts: `~/asahi-fix/`
- Ollama custom Modelfile: `~/ollama-config/Modelfile`
- Pin hook: `/etc/kernel/install.d/96-fairydust-pin-default.install`
- Pin record: `/etc/kernel/fairydust-pinned-kernel`
- Bluetooth sleep hook: `/etc/systemd/system-sleep/50-bluetooth-reset`
- NetworkManager override: `/etc/NetworkManager/conf.d/20-connectivity-fedora.conf`
- Ollama override: `/etc/systemd/system/ollama.service.d/override.conf`

## 8. Verification commands (summary)

- Display: `cat /proc/device-tree/soc/dcp@271c00000/status`; `cat /sys/class/drm/card*-DP-1/status`; `uname -r`; `grubby --default-kernel`; `ls -l /boot/dtb`; `cat /etc/kernel/fairydust-pinned-kernel`.
- Kernel update safety: after the next `dnf` kernel update, confirm the default kernel and `/boot/dtb` are still fairydust before reboot; after reboot confirm the display nodes still show `okay`/`connected`.
- Bluetooth: `bluetoothctl show`; `journalctl -b -u bluetooth -k | grep -Ei 'hci0|hci_bcm4377|tx timeout'`; suspend/resume and reconnect test.
- Input: `kreadconfig6 --file ~/.config/kcminputrc --group Libinput --group 1133 --group 45098 --group 'Logitech Signature M650 L' --key NaturalScroll` and the same for `Logitech USB Receiver Mouse`; both should return `true`.
- Portal: `NetworkManager --print-config | grep -A5 connectivity`; runtime `ConnectivityCheckEnabled`; `nmcli general connectivity` on a public Wi-Fi.
- Ollama: `ollama --version`; service journal Vulkan device line; `ollama ps`; timed `/api/embed` warm benchmark; Kilo index run; `/sys/class/thermal/thermal_zone0/temp`; journal checked for GPU faults/pinned-memory errors.
