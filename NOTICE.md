# Notices and credits

This repository collects the working configuration, scripts, and notes from
setting up a USB-C external monitor with a built-in USB hub on Fedora Asahi
Remix (Apple M2 MacBook Air 13", `apple,j413`).

## Upstream and third-party work

- **Original fairydust project:**
  [bharambetejas/asahi-fairydust-display](https://github.com/bharambetejas/asahi-fairydust-display)
  by **Tejas Bharambe** — original builder script, patches, and documentation
  for USB-C external displays on Fedora Asahi (MIT License, Copyright (c) 2026
  Tejas Bharambe). This repository builds on that work.
- **fairydust kernel / USB-C DisplayPort support:** Asahi Linux fairydust
  branches. The vendored builder and patches under
  `vendor/asahi-fairydust-hdmi-suspend-fix/` come from
  [rgvxsthi/asahi-fairydust-hdmi-suspend-fix](https://github.com/rgvxsthi/asahi-fairydust-hdmi-suspend-fix)
  (MIT License, Copyright (c) 2026 Tejas Bharambe), a fork of the original
  project that adds the HDMI resume fix, the `96-fairydust-pin-default.install`
  hook, and build fixes. Do not remove its `LICENSE` file.
- **USB hub boot issue / U-Boot workaround:**
  [AsahiLinux/linux#554](https://github.com/AsahiLinux/linux/issues/554).
  U-Boot fix: `u-boot/u-boot@d610f703f937` (`DM_FLAG_ACTIVE_DMA` on
  `xhci_dwc3`).
- **Bluetooth BCM4377 suspend/resume recovery:** hook written for this setup,
  using `/sys/class/bluetooth/hci0/reset`.
- **Ollama/Vulkan notes:** Fedora `ollama`, `ollama-vulkan`, Mesa Honeykrisp,
  and upstream Ollama/llama.cpp release notes; no third-party source is
  vendored here.
- **`files/96-fairydust-pin-default.install`:** from the maintained fairydust
  fork above (MIT).

## Tested environment

- Fedora Asahi Remix 45 (KDE Plasma) on Apple M2 MacBook Air 13" (`apple,j413`)
- Kernel: custom fairydust build (`7.3.8-fairydust-fairydust`, Linux 7.3.8)
- Monitor: USB-C DisplayPort monitor with built-in Realtek RTS5411 USB2 hub
  (`0bda:5411`)
- U-Boot: `uboot-images-armv8-1:2026.07-101.fc45` (before U-Boot fix
  `d610f703f937`)
