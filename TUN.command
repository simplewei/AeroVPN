#!/bin/bash
# Build-time template only. No sudo, credentials or dynamic paths.
set -eu
IFS= read -r -d '' driver <<'SCRIPT' || true
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077
cd /
app="/Library/Application Support/Hiddify/AdminBgService/Hiddify.app"
core="$app/Contents/Helpers/Hiddify Core.app/Contents/MacOS/Hiddify"
config=$(cat <<'JSON'
{"log":{"disabled":true},
 "dns":{"servers":[{"type":"https","tag":"secure","server":"1.1.1.1","detour":"aero"}],"final":"secure"},
 "inbounds":[{"type":"tun","tag":"global","address":["172.29.252.1/30","fdca:6e72:6f::1/126"],"mtu":1400,"auto_route":true}],
 "outbounds":[{"type":"socks","tag":"aero","server":"127.0.0.1","server_port":18789,"version":"5"}],
 "route":{"rules":[{"port":53,"action":"hijack-dns"}],"final":"aero"}}
JSON
)
if [ "${1:-}" = --config ]; then printf '%s\n' "$config"; exit; fi
gui=$1
uid=$2
# The app passes only the two decimal identifiers above. No external commands
# or user-owned configuration files are accepted by the privileged bridge.
case "$gui:$uid" in *[!0-9:]*) exit 1;; esac
live() {
  [ "$(ps -p "$gui" -o uid= | tr -d ' ')" = "$uid" ] &&
  ps -ww -p "$gui" -o comm= | grep -q '/AeroVPN.app/Contents/MacOS/AeroVPN$'
}
live || exit 1
[ -x "$core" ] || { echo 'Missing Hiddify service'; exit 1; }
# Only the installed, root-owned copy is eligible.
p="$core"
while [ "$p" != / ]; do
  [ ! -L "$p" ] && [ "$(stat -f %u "$p")" = 0 ] && [ -z "$(find "$p" -prune \( -perm -002 -o -perm -020 \) -print)" ] || exit 1
  p=$(dirname "$p")
done
codesign --verify --deep "$app" || exit 1
owner() { lsof -nP -t -a -u "$uid" -iTCP@127.0.0.1:18789 -sTCP:LISTEN 2>/dev/null || true; }
request() {
  pid=$(owner)
  case "$pid" in ''|*[!0-9]*) return 1;; esac
  [ "$(ps -ww -p "$pid" -o comm=)" = "/Applications/Hiddify.app/Contents/Helpers/Hiddify Core.app/Contents/MacOS/Hiddify" ] || return 1
  parent=$(ps -p "$pid" -o ppid= | tr -d ' ')
  [ "$(ps -p "$parent" -o ppid= | tr -d ' ')" = "$gui" ] || return 1
  ps -ww -p "$parent" -o command= | grep -Eq '/AeroVPN.app/Contents/Resources/engine.pl (serve|cached) en0 (adaptive|fixed) global$'
}
occupied() {
  for addr in 1.1.1.1 200.1.1.1; do
    if route -n get "$addr" 2>/dev/null | grep -q 'interface: utun'; then return 0; fi
  done
  route -n get -inet6 2606:4700:4700::1111 2>/dev/null | grep -q 'interface: utun'
}
if [ "${3:-}" = --check ]; then request; echo verified; exit; fi
[ "$(id -u)" = 0 ] || exit 1
dir="/private/var/run/aerovpn-$gui"
mkdir -m 755 "$dir" || exit 1
state() { printf '%s\n' "$1" > "$dir/state"; chmod 644 "$dir/state"; }
child=''
stop_bridge() {
  if [ -n "$child" ]; then
    kill -TERM "$child" 2>/dev/null || true
    wait "$child" || true
    child=''
  fi
}
cleanup() {
  trap - EXIT INT TERM HUP
  stop_bridge
  rm -f "$dir/tun.json" "$dir/state"
  rmdir "$dir" || true
}
trap cleanup EXIT
trap 'exit 0' INT TERM HUP
printf '%s\n' "$config" > "$dir/tun.json"
state idle
last=''
while live; do
  if ! request; then
    if [ -n "$last" ]; then stop_bridge; last=''; state idle; fi
    sleep 2
    continue
  fi
  if [ "$last" = "$pid" ]; then sleep 1; continue; fi
  last=$pid
  state ready
  tries=180
  while occupied && live && kill -0 "$pid" 2>/dev/null && [ "$tries" -gt 0 ]; do
    tries=$((tries-1))
    sleep 1
  done
  if ! live || [ "$tries" = 0 ] || [ "$(owner)" != "$last" ] || occupied; then state failed; continue; fi
  state starting
  "$core" -D "$dir" srun -c "$dir/tun.json" </dev/null &
  child=$!
  sleep 2
  if kill -0 "$child" 2>/dev/null && route -n get 1.1.1.1 | grep -q 'interface: utun' && route -n get 200.1.1.1 | grep -q 'interface: utun'; then
    state active
    while live && kill -0 "$child" 2>/dev/null && kill -0 "$last" 2>/dev/null; do sleep 1; done
  fi
  stop_bridge
  state failed
done
SCRIPT
case "${1:-}" in
  --config) exec /bin/sh -c "$driver" aero --config;;
  --check) exec /bin/sh -c "$driver" aero "$2" "$(id -u)" --check;;
  --source) printf '%s\n' "$driver";;
  *) echo 'Use the Global TUN button in AeroVPN.';;
esac
