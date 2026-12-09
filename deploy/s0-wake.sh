#!/usr/bin/env bash
# 从同网段另一台机器发魔术包唤醒 s0
# 用法: bash s0-wake.sh <目标MAC> [网卡]
# 依赖: etherwake (apt install etherwake) 或 wakeonlan
set -uo pipefail
MAC="${1:-}"
IFACE="${2:-eth0}"
[ -z "$MAC" ] && { echo "用法: $0 <MAC> [iface]" >&2; exit 2; }

if command -v etherwake >/dev/null 2>&1; then
  echo "etherwake -i $IFACE $MAC"; etherwake -i "$IFACE" "$MAC"
elif command -v wakeonlan >/dev/null 2>&1; then
  echo "wakeonlan -i $IFACE $MAC"; wakeonlan -i "$IFACE" "$MAC"
else
  echo "未安装 etherwake/wakeonlan" >&2
  python3 - "$MAC" <<'PY'
import socket, sys
mac = bytes.fromhex(sys.argv[1].replace(':',''))
pkt = b'\xff'*6 + mac*16
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
s.sendto(pkt, ('192.168.1.255', 9))
print("已广播魔术包到 192.168.1.255:9")
PY
fi
