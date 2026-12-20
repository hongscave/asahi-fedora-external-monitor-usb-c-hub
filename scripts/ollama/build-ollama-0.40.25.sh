#!/bin/bash
# Phase B: build upstream Ollama v0.40.25 from source with the Vulkan backend
# for aarch64 and install it under /opt/ollama-0.40.25.
#
# The official aarch64 release tarball is CPU-only (the upstream release
# workflow only builds llama-server-vulkan for amd64), which is why this builds
# from source instead of unpacking the tarball.
#
# Run as your normal user (sudo is used for dnf and the final install).
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
VER="${VER:-v0.40.25}"
SRC="${SRC:-$HOME/ollama-src-$VER}"
PREFIX="${PREFIX:-/opt/ollama-${VER#v}}"
JOBS="${JOBS:-$(nproc)}"

if [ "${EUID:-$(id -u)}" -eq 0 ]; then
    echo "Do not run as root; run as your normal user (sudo is used only where needed)." >&2
    exit 1
fi

echo "== Installing build dependencies =="
sudo dnf install -y \
    golang cmake ninja-build gcc gcc-c++ make git \
    glslc spirv-headers-devel vulkan-headers vulkan-loader-devel

if [ ! -d "$SRC/.git" ]; then
    echo "== Cloning Ollama $VER into $SRC =="
    git clone --depth 1 --branch "$VER" \
        https://github.com/ollama/ollama.git "$SRC"
else
    echo "== Reusing existing source at $SRC =="
fi

cd "$SRC"

echo "== Configuring (Vulkan backend) =="
cmake -B build . \
    -DOLLAMA_LLAMA_BACKENDS="vulkan" \
    -DOLLAMA_VERSION="$VER"

echo "== Building with $JOBS jobs (this takes a while) =="
cmake --build build --parallel "$JOBS"

echo "== Installing to $PREFIX =="
sudo cmake --install build --prefix "$PREFIX"

echo
echo "== Installed payload =="
ls -la "$PREFIX/bin/ollama" "$PREFIX/lib/ollama"
"$PREFIX/bin/ollama" --version

echo
echo "Next: review the installed Vulkan library, then run"
echo "  sudo bash $SCRIPT_DIR/switch-to-0.40.sh"
