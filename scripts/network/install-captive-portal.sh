#!/bin/bash
# Override NetworkManager's connectivity check with a plain-HTTP captive-portal
# endpoint (detectportal.firefox.com). Shadows the vendor snippet at
# /usr/lib/NetworkManager/conf.d/20-connectivity-fedora.conf, which uses
# fedoraproject.org (HSTS-preloaded and therefore not interceptable by portals).
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$SCRIPT_DIR/../.." && pwd)"
FILES_DIR="$REPO_DIR/files"

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "Run as root: sudo bash $0" >&2
    exit 1
fi

SRC="$FILES_DIR/20-connectivity-fedora.conf"
DST="/etc/NetworkManager/conf.d/20-connectivity-fedora.conf"

echo "== Endpoint check =="
echo "response: $(curl -fsS --max-time 10 http://detectportal.firefox.com/success.txt || echo FAILED)"
echo

install -D -m 0644 -o root -g root "$SRC" "$DST"

echo "== Restarting NetworkManager =="
systemctl restart NetworkManager
sleep 2

echo
echo "== Effective [connectivity] config =="
NetworkManager --print-config | sed -n '/^\[connectivity\]/,/^\[/p'

echo
echo "== Runtime overrides in NetworkManager-intern.conf (expect none) =="
if [ -f /var/lib/NetworkManager/NetworkManager-intern.conf ]; then
    grep -n -i connectivity /var/lib/NetworkManager/NetworkManager-intern.conf || echo "no connectivity override present"
else
    echo "NetworkManager-intern.conf not present"
fi

echo
echo "== Current connectivity status =="
nmcli general status || true
