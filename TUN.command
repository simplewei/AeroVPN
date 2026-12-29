#!/bin/bash
# Interactive launcher. No node credentials or user-provided config go to root.
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
cd /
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
[ "$(id -u)" = 0 ] || exit 1
[ -x "$core" ] || { echo '缺少 Hiddify 系统组件'; exit 1; }
# Only the installed, root-owned copy is eligible.
p="$core"
while [ "$p" != / ]; do
  [ ! -L "$p" ] && [ "$(stat -f %u "$p")" = 0 ] && [ -z "$(find "$p" -prune \( -perm -002 -o -perm -020 \) -print)" ] || exit 1
  p=$(dirname "$p")
done
codesign --verify --deep "$app" || exit 1
owner() { lsof -nP -t -a -u "$SUDO_UID" -iTCP@127.0.0.1:18789 -sTCP:LISTEN 2>/dev/null || true; }
pid=$(owner)
case "$pid" in ''|*[!0-9]*) echo '请先启动 AeroVPN 代理'; exit 3;; esac
[ "$(ps -ww -p "$pid" -o comm=)" = "/Applications/Hiddify.app/Contents/Helpers/Hiddify Core.app/Contents/MacOS/Hiddify" ] || exit 3
parent=$(ps -p "$pid" -o ppid= | tr -d ' ')
ps -ww -p "$parent" -o command= | grep -Fq 'AeroVPN.app/Contents/Resources/engine.pl' || exit 3
dir=$(mktemp -d /private/var/tmp/aerotun.XXXXXXXX)
child=''
cleanup() {
  trap - EXIT INT TERM HUP
  if [ -n "$child" ]; then kill -TERM "$child" 2>/dev/null || true; wait "$child" || true; fi
  rm -f "$dir/tun.json"
  rmdir "$dir" || true
  echo 'AeroVPN TUN 已停止。如需保护系统流量，请立即重连原 VPN。'
}
trap cleanup EXIT
trap 'exit 0' INT TERM HUP
printf '%s\n' "$config" > "$dir/tun.json"
occupied() {
  for addr in 1.1.1.1 200.1.1.1; do
    if route -n get "$addr" 2>/dev/null | grep -q 'interface: utun'; then return 0; fi
  done
  route -n get -inet6 2606:4700:4700::1111 2>/dev/null | grep -q 'interface: utun'
}
if occupied; then
  echo '就绪。请在 90 秒内手动断开其他 VPN。检测到路由释放后立即建立 TUN。'
  tries=90
  while occupied; do
    [ "$tries" -gt 0 ] && kill -0 "$pid" 2>/dev/null || exit 2
    tries=$((tries-1))
    sleep 1
  done
fi
[ "$(owner)" = "$pid" ] || exit 3
"$core" -D "$dir" srun -c "$dir/tun.json" </dev/null &
child=$!
sleep 2
kill -0 "$child" || exit 4
for ip in 1.1.1.1 200.1.1.1; do
  route -n get "$ip" | grep -q 'interface: utun' || exit 4
done
echo 'TUN 已接管路由。保持此窗口打开，按 Control-C 或断开 AeroVPN 即退出。'
while kill -0 "$child" 2>/dev/null && kill -0 "$pid" 2>/dev/null && [ "$(owner)" = "$pid" ]; do sleep 1; done
SCRIPT
if [ "${1:-}" = --config ]; then exec /bin/sh -c "$driver" aero --config; fi
echo 'AeroVPN 将临时建立全局 TUN，经本机代理转发。请先授权，等就绪提示再手动断开其他 VPN。按 Control-C 取消。'
exec /usr/bin/sudo -k /bin/sh -c "$driver" aero
