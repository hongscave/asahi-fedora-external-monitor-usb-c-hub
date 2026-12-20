#!/usr/bin/env python3
"""Build a U-Boot FAT environment file (uboot.env) from the default
environment compiled into the installed U-Boot binary, with an optional
bootcmd override.

U-Boot on Apple Silicon (Asahi) uses CONFIG_ENV_IS_IN_FAT with
CONFIG_ENV_FAT_FILE="uboot.env" on the paired ESP and CONFIG_ENV_SIZE=0x1f000
(default for ARCH_APPLE in env/Kconfig; verified with apple_m1_defconfig).
File layout: 4-byte little-endian CRC32 over the zero-padded data, then
NUL-separated "name=value" strings with a double NUL terminator, padded to
CONFIG_ENV_SIZE.

Regenerate uboot.env after a uboot-images-armv8 / uboot-tools update if the
compiled-in defaults changed. If the new U-Boot already contains the fix
(d610f703f937, i.e. a release after 2026.10), simply delete
/boot/efi/uboot.env instead.
"""
import argparse
import pathlib
import struct
import sys
import zlib

ENV_SIZE = 0x1F000
HEADER = 4
DATA_SIZE = ENV_SIZE - HEADER

# Default environment compiled into uboot-images-armv8-2026.07-101.fc45
# (apple_m1 / mac). Extraction from the binary still verifies the exact set.
EXPECTED_KEYS = [
    "bootcmd",
    "bootdelay",
    "baudrate",
    "preboot",
    "loadaddr",
    "arch",
    "cpu",
    "board",
    "board_name",
    "vendor",
    "soc",
    "usb_ignorelist",
    "mtdids",
    "mtdparts",
    "boot_targets",
    "stderr",
    "stdin",
    "stdout",
]

START_MARKER = b"bootcmd=bootflow scan -b\x00"


def extract_default_env(binary: pathlib.Path) -> list[bytes]:
    data = binary.read_bytes()
    idx = data.find(START_MARKER)
    if idx < 0:
        raise SystemExit(f"error: {START_MARKER!r} not found in {binary}")
    start = idx
    while start > 0 and data[start - 1] != 0:
        start -= 1
    if start != idx:
        raise SystemExit("error: unexpected bytes before bootcmd in default env block")
    end = data.find(b"\x00\x00", idx)
    if end < 0:
        raise SystemExit("error: end of default environment not found")
    block = data[idx:end + 1]
    entries = [e for e in block.split(b"\x00") if e]
    keys = [e.split(b"=", 1)[0].decode() for e in entries]
    if keys != EXPECTED_KEYS:
        raise SystemExit(
            "error: default environment differs from the expected set\n"
            f"  expected: {EXPECTED_KEYS}\n  found:    {keys}"
        )
    return entries


def build_env(entries: list[bytes], bootcmd: str | None) -> bytes:
    out_entries = []
    for entry in entries:
        if bootcmd is not None and entry.startswith(b"bootcmd="):
            entry = b"bootcmd=" + bootcmd.encode()
        out_entries.append(entry)
    payload = b"\x00".join(out_entries) + b"\x00\x00"
    if len(payload) > DATA_SIZE:
        raise SystemExit("error: environment payload too large")
    data = payload.ljust(DATA_SIZE, b"\x00")
    crc = zlib.crc32(data) & 0xFFFFFFFF
    return struct.pack("<I", crc) + data


def main() -> int:
    default_out = pathlib.Path(__file__).resolve().parent.parent.parent / "files" / "uboot.env"
    ap = argparse.ArgumentParser()
    ap.add_argument("--binary", default="/usr/share/uboot/apple_m1/u-boot-nodtb.bin")
    ap.add_argument("--bootcmd", default="usb stop; bootflow scan -b")
    ap.add_argument("--output", default=str(default_out))
    args = ap.parse_args()

    entries = extract_default_env(pathlib.Path(args.binary))
    env = build_env(entries, args.bootcmd)
    out = pathlib.Path(args.output)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(env)

    check = out.read_bytes()
    if len(check) != ENV_SIZE:
        raise SystemExit(f"error: output size {len(check)} != 0x{ENV_SIZE:x}")
    crc, = struct.unpack("<I", check[:HEADER])
    if crc != (zlib.crc32(check[HEADER:]) & 0xFFFFFFFF):
        raise SystemExit("error: CRC self-check failed")
    data = check[HEADER:]
    term = data.find(b"\x00\x00")
    if term < 0:
        raise SystemExit("error: missing double-NUL terminator")
    parsed = [e for e in data[:term].split(b"\x00") if e]
    expected = [b"bootcmd=" + args.bootcmd.encode()] + [
        e for e in entries if not e.startswith(b"bootcmd=")
    ]
    if parsed != expected:
        raise SystemExit("error: parsed environment mismatch")
    print(f"wrote {out} ({len(env)} bytes, ENV_SIZE=0x{ENV_SIZE:x}, crc=0x{crc:08x})")
    for entry in expected:
        print(f"  {entry.decode()}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
