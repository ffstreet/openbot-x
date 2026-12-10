#!/usr/bin/env bash
# 在局域网内的另一台机器上运行，向 s0 发魔术包唤醒
# 用法:
#   bash s0-wake.sh probe                 # 只探测本机 ARP 表里 s0 的 MAC
#   bash s0-wake.sh <MAC> [iface]         # 向指定 MAC 发魔术包
#   bash s0-wake.sh --target 192.168.1.10 # 先查 ARP 拿 MAC，再发
set -uo pipefail
S0_IP="${S0_IP:-192.168.1.10}"
BROADCAST="${BROADCAST:-192.168.1.255}"
MAC="${1:-}"
IFACE="${2:-}"

probe_mac() {
  ip neigh show "$1" 2>/dev/null | awk '$NF=="REACHABLE" || $NF=="STALE" || $NF=="DELAY" {print $5}' | head -1
}

if [ "$MAC" = "probe" ] || [ "$MAC" = "--target" ]; then
  TARGET_IP="${2:-$S0_IP}"
  [ "$MAC" = "--target" ] && TARGET_IP="${2:-$S0_IP}"
  echo "[s0-wake] 在本机 ARP 表里找 $TARGET_IP"
  FOUND=$(probe_mac "$TARGET_IP")
  if [ -z "$FOUND" ]; then
    echo "[s0-wake] 本机没有 $TARGET_IP 的 ARP 记录，先 ping 一下再试"
    ping -c1 -W1 "$TARGET_IP" >/dev/null 2>&1 || true
    FOUND=$(probe_mac "$TARGET_IP")
  fi
  [ -z "$FOUND" ] && { echo "[s0-wake] 仍未找到 MAC"; exit 2; }
  echo "[s0-wake] $TARGET_IP -> $FOUND"
  MAC="$FOUND"
  if [ "${1:-}" = "--target" ]; then shift; fi
  [ -n "${1:-}" ] && IFACE="$1"
fi

[ -z "$MAC" ] && { echo "用法: $0 probe | $0 <MAC> [iface]"; exit 2; }

if [ -z "$IFACE" ]; then
  IFACE=$(ip -4 -o route get "$S0_IP" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") {print $(i+1); exit}}')
fi
[ -z "$IFACE" ] && { echo "[s0-wake] 判断不出出口网卡，请显式给出"; exit 2; }
echo "[s0-wake] target=$S0_IP mac=$MAC iface=$IFACE broadcast=$BROADCAST"

if command -v etherwake >/dev/null 2>&1; then
  etherwake -i "$IFACE" "$MAC" && echo "[s0-wake] etherwake 已发送"
elif command -v wakeonlan >/dev/null 2>&1; then
  wakeonlan -i "$IFACE" "$MAC" && echo "[s0-wake] wakeonlan 已发送"
else
  python3 - "$MAC" "$BROADCAST" <<'PY'
import socket, sys
mac = bytes.fromhex(sys.argv[1].replace(':',''))
pkt = b'\xff'*6 + mac*16
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
s.sendto(pkt, (sys.argv[2], 9))
print("[s0-wake] 魔术包已发往", sys.argv[2], ":9")
PY
fi
