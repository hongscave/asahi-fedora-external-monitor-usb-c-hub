#!/bin/bash
# Warm embedding benchmark for the local Ollama service.
# Compares full GPU offload (num_gpu 99) with CPU-only (num_gpu 0) on the same
# already-pulled nomic-embed-text model store.
set -u

MODEL="nomic-embed-text-half"
URL="http://127.0.0.1:11434"
INPUT="$(printf 'The quick brown fox jumps over the lazy dog. %.0s' $(seq 1 40))"

embed_once() {
    local gpu="$1"
    curl -s -o /dev/null -w '%{http_code} %{time_total}' --max-time 180 \
        -H 'Content-Type: application/json' \
        -d "{\"model\":\"$MODEL\",\"input\":\"$INPUT\",\"options\":{\"num_gpu\":$gpu}}" \
        "$URL/api/embed"
}

run_mode() {
    local mode="$1" gpu="$2"
    echo "== $mode (options.num_gpu=$gpu) =="
    echo -n "warmup (load): "; embed_once "$gpu"; echo ""
    echo -n "warm 1:        "; embed_once "$gpu"; echo ""
    echo -n "warm 2:        "; embed_once "$gpu"; echo ""
    echo -n "warm 3:        "; embed_once "$gpu"; echo ""
    echo "-- /api/ps --"
    curl -s "$URL/api/ps"
    echo
    echo -n "thermal_zone0 (millidegC): "; cat /sys/class/thermal/thermal_zone0/temp
    echo "-- /proc/pressure/cpu --"
    cat /proc/pressure/cpu
    echo
}

if ! curl -fsS --max-time 5 "$URL/api/version" >/dev/null 2>&1; then
    echo "Ollama is not reachable at $URL; start the service first."
    exit 1
fi

run_mode "GPU" 99
run_mode "CPU" 0

echo "== Leaving the model on GPU =="
embed_once 99; echo ""
curl -s "$URL/api/ps"
echo
