#!/bin/bash
# Phase B: point the Ollama service at the source-built v0.40.25 binary under
# /opt, keeping the Fedora 0.24.0 package installed as fallback. Run as root.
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

NEW="${OLLAMA_NEW_BIN:-/opt/ollama-0.40.25/bin/ollama}"
OVERRIDE="/etc/systemd/system/ollama.service.d/override.conf"

if [ ! -x "$NEW" ]; then
    echo "ERROR: $NEW is missing; run build-ollama-0.40.25.sh as your user first." >&2
    exit 1
fi
if [ ! -e "$(dirname "$(dirname "$NEW")")/lib/ollama/libggml-vulkan.so" ]; then
    echo "ERROR: Vulkan backend library missing under $(dirname "$(dirname "$NEW")")/lib/ollama" >&2
    exit 1
fi

echo "== New binary version =="
"$NEW" --version

echo "== Backing up override.conf =="
cp -a "$OVERRIDE" "$OVERRIDE.bak.pre-0.40"

cat > "$OVERRIDE" <<EOF
[Service]
ExecStart=
ExecStart=$NEW serve
Environment="OLLAMA_VULKAN=1"
Environment="GGML_VK_VISIBLE_DEVICES=0"
Environment="OLLAMA_IGPU_ENABLE=1"
Environment="OLLAMA_NUM_PARALLEL=1"
Environment="OLLAMA_MAX_LOADED_MODELS=1"
Environment="OLLAMA_KEEP_ALIVE=-1"
EOF

systemctl daemon-reload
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
    echo "ERROR: upgraded Ollama did not become ready." >&2
    echo "Revert with: sudo cp -a $OVERRIDE.bak.pre-0.40 $OVERRIDE && sudo systemctl daemon-reload && sudo systemctl restart ollama" >&2
    exit 1
fi

echo "== API version =="
curl -s http://127.0.0.1:11434/api/version
echo

echo "== Ensuring nomic-embed-text-half exists on the new server =="
sudo -u "$TARGET_USER" -H /usr/bin/ollama stop nomic-embed-text-half >/dev/null 2>&1 || true
if ! sudo -u "$TARGET_USER" -H "$NEW" create nomic-embed-text-half -f "$MODELFILE"; then
    echo "create failed; pulling nomic-embed-text base again and retrying..."
    sudo -u "$TARGET_USER" -H "$NEW" pull nomic-embed-text
    sudo -u "$TARGET_USER" -H "$NEW" create nomic-embed-text-half -f "$MODELFILE"
fi

systemctl restart ollama
for _ in $(seq 1 60); do
    if curl -fsS --max-time 2 http://127.0.0.1:11434/api/version >/dev/null 2>&1; then
        break
    fi
    sleep 1
done

echo
echo "== Warm benchmark on 0.40.25 (GPU vs CPU) =="
sudo -u "$TARGET_USER" -H bash "$SCRIPT_DIR/bench-embed.sh"

echo
echo "== Device / backend journal lines =="
journalctl -u ollama -b --no-pager | grep -E "ggml_vulkan|Vulkan0|inference compute|loaded Vulkan|offloaded .* layers|Apple M2" | tail -n 40 || true
