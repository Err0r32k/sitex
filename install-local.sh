#!/bin/bash
# Install from THIS folder: the project's own files are served from localhost,
# so nothing is pulled from the original GitHub repo (third-party tools like Xray/acme.sh still download normally).
#   unzip vpn_script-fixed.zip -d /opt && cd /opt/vpn_script-fixed && bash install-local.sh
# NOTE: put the folder under /opt (not /root): the installer deletes /root/*.sh and /root/*.zip at the end.
[[ "${EUID:-$(id -u)}" -ne 0 ]] && { echo "Run as root"; exit 1; }
DIR="$(cd "$(dirname "$0")" && pwd)"
PORT=8999
if [[ -f "$DIR/vpn_script.env" ]]; then set -a; source "$DIR/vpn_script.env"; set +a; export VPN_ENV_FILE="$DIR/vpn_script.env"; fi
command -v python3 >/dev/null || { apt-get update -y && apt-get install -y python3; }
( cd "$DIR" && exec python3 -m http.server "$PORT" --bind 127.0.0.1 >/dev/null 2>&1 ) &
SRV=$!
trap 'kill $SRV 2>/dev/null' EXIT
sleep 1
wget -q -O /dev/null "http://127.0.0.1:$PORT/genz.sh" || { echo "local server failed"; exit 1; }
export VPN_REPO="http://127.0.0.1:$PORT/"
bash "$DIR/genz.sh" "$@"
