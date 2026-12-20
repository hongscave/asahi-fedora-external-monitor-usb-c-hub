#!/bin/bash
# Phase A Ollama fix: remove deliberate throttling, keep the embedding model
# warm, recreate nomic-embed-text-half from a plain Modelfile (no partial
# num_gpu offload), and benchmark GPU vs CPU. Run as root; the service runs as
# the ollama user and CLI calls run as the invoking desktop user.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$SCRIPT_DIR/../.." && pwd)"
FILES_DIR="$REPO_DIR/files"
TARGET_USER="${TARGET_USER:-${SUDO_USER:-$(id -un)}}"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
MODELFILE="$FILES_DIR/Modelfile"

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "Run as root: sudo bash $0" >&2
    exit 1
fi

OVERRIDE="/etc/systemd/system/ollama.service.d/override.conf"
NEW_OVERRIDE="$FILES_DIR/ollama-override.conf"

echo "== Backing up current override.conf =="
if [ -f "$OVERRIDE" ]; then
    cp -a "$OVERRIDE" "$OVERRIDE.bak.pre-fix"
    cat "$OVERRIDE.bak.pre-fix"
else
    mkdir -p "$(dirname "$OVERRIDE")"
    echo "(none existed)"
fi
echo

install -D -m 0644 -o root -g root "$NEW_OVERRIDE" "$OVERRIDE"
echo "== New override.conf =="
cat "$OVERRIDE"
echo

systemctl daemon-reload
systemctl enable ollama
systemctl restart ollama

echo
echo "== Waiting for Ollama API =="
ready=0
for _ in $(seq 1 60); do
    if curl -fsS --max-time 2 http://127.0.0.1:11434/api/version >/dev/null 2>&1; then
        ready=1
        break
    fi
    sleep 1
done
if [ "$ready" -ne 1 ]; then
    echo "ERROR: Ollama did not become ready; check journalctl -u ollama" >&2
    exit 1
fi

echo
echo "== Modelfile =="
cat "$MODELFILE"

echo
echo "== Recreating nomic-embed-text-half from the fixed Modelfile =="
sudo -u "$TARGET_USER" -H /usr/bin/ollama stop nomic-embed-text-half >/dev/null 2>&1 || true
sudo -u "$TARGET_USER" -H /usr/bin/ollama create nomic-embed-text-half -f "$MODELFILE"

systemctl restart ollama
for _ in $(seq 1 60); do
    if curl -fsS --max-time 2 http://127.0.0.1:11434/api/version >/dev/null 2>&1; then
        break
    fi
    sleep 1
done

echo
echo "== Effective service properties =="
systemctl show ollama -p ExecStart -p User -p Environment -p Nice -p CPUWeight -p IOWeight

echo
echo "== Ollama version and model list =="
sudo -u "$TARGET_USER" -H /usr/bin/ollama --version
sudo -u "$TARGET_USER" -H /usr/bin/ollama list

echo
echo "== Warm benchmark (GPU vs CPU) =="
sudo -u "$TARGET_USER" -H bash "$SCRIPT_DIR/bench-embed.sh"

echo
echo "== Recent Vulkan/device journal lines =="
journalctl -u ollama -b --no-pager | grep -E "ggml_vulkan|Vulkan0|inference compute|loaded Vulkan|offloaded .* layers" | tail -n 30 || true
