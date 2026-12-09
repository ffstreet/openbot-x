#!/usr/bin/env bash
# 从同网段常开机器向 s0 发魔术包
# 用法: bash send-wol.sh <MAC> [iface] [target-ip]
set -uo pipefail
MAC="${1:-}"
IFACE="${2:-eth0}"
TARGET="${3:-192.168.1.255}"
[ -z "$MAC" ] && { echo "用法: $0 <MAC> [iface] [target]" >&2; exit 2; }
echo "target=$TARGET mac=$MAC iface=$IFACE"
if command -v etherwake >/dev/null 2>&1; then
  etherwake -i "$IFACE" "$MAC" && echo "etherwake 已发送"
elif command -v wakeonlan >/dev/null 2>&1; then
  wakeonlan -i "$IFACE" "$MAC" && echo "wakeonlan 已发送"
else
python3 - "$MAC" "$TARGET" <<'PY'
import socket, sys
mac = bytes.fromhex(sys.argv[1].replace(':',''))
pkt = b'\xff'*6 + mac*16
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
s.sendto(pkt, (sys.argv[2], 9))
print("魔术包已发往", sys.argv[2], ":9")
PY
fi
