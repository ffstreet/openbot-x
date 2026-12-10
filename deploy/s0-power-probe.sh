#!/usr/bin/env bash
# s0 电源/网卡/WoL 只读探测 v5
# 2026-12-10 修订：新增 WoL 可行性判定与休眠档位判定；v5 新增 USB 设备身份与端口明细。
set -uo pipefail

echo "=== 1. NIC 与链路 ==="
ip -br addr 2>&1
ip route 2>&1
command -v ethtool || echo "NO ethtool"
for i in $(ls /sys/class/net | grep -v "^lo$"); do
  echo "--- $i ---"
  echo "mac=$(cat /sys/class/net/$i/address 2>/dev/null) carrier=$(cat /sys/class/net/$i/carrier 2>/dev/null) wol=$(cat /sys/class/net/$i/wol 2>/dev/null)"
  echo "sysfs: $(readlink -f /sys/class/net/$i 2>/dev/null)"
  ethtool -i "$i" 2>&1 | head -4
  ethtool "$i" 2>&1 | grep -Ei "wake-on|supports wake|link detected"
done
lspci -nn 2>/dev/null | grep -Ei "ethernet|network"
lsusb 2>/dev/null | grep -Ei "net|wireless|realtek"
lsusb -t 2>&1 | head -30

echo
echo "=== 2. 电源状态 ==="
cat /sys/power/state 2>&1
cat /sys/power/mem_sleep 2>&1

echo
echo "=== 3. RTC 闹钟 ==="
ls -l /dev/rtc* 2>&1
ls /sys/class/rtc 2>&1
cat /sys/class/rtc/rtc0/wakealarm 2>&1
command -v rtcwake || echo "NO rtcwake"

echo
echo "=== 4. 内存与交换 ==="
free -h 2>&1
swapon --show 2>&1

echo
echo "=== 5. 关键服务 ==="
for u in ssh tailscaled nginx docker openbot; do echo "$u: $(systemctl is-active $u 2>&1)"; done

echo
echo "=== 6. BIOS / ACPI ==="
cat /sys/class/dmi/id/product_name /sys/class/dmi/id/bios_version /sys/class/dmi/id/board_name 2>&1

echo
echo "=== 7. 局域网常开主机 ==="
ip neigh show 2>&1 | head -30

echo
echo "=== 8. WoL 可行性判定 ==="
LAN_IF=$(ip -4 -o addr show 2>/dev/null | awk '$4 ~ /^192\.168\.1\./ {print $2; exit}')
echo "承载 192.168.1.10 的接口: ${LAN_IF:-未找到}"
if [ -n "${LAN_IF:-}" ]; then
  SYSFS=$(readlink -f "/sys/class/net/$LAN_IF" 2>/dev/null)
  case "$SYSFS" in
    *usb*) echo "VERDICT_WOL=不可用 该地址在 USB 设备上，USB WiFi 不支持魔术包唤醒";;
    *)    echo "VERDICT_WOL=可能可用 该地址在 PCI/板载网卡上，需 ethtool 支持 wake-on:g 且 BIOS 开启 Wake on LAN";;
  esac
  echo "  mac=$(cat /sys/class/net/$LAN_IF/address)"
  echo "  wol_flag=$(cat /sys/class/net/$LAN_IF/wol 2>/dev/null)"
fi
echo "VERDICT_WOL_ANY=$(for i in $(ls /sys/class/net | grep -v '^lo$'); do ethtool $i 2>/dev/null | grep -qi 'supports wake-on:.*g' && echo $i; done | tr '\n' ',')"

echo
echo "=== 9. 休眠档位判定 ==="
MS=$(cat /sys/power/mem_sleep 2>/dev/null)
echo "mem_sleep=$MS"
case "$MS" in
  *s3*) echo "VERDICT_S3=支持 suspend-to-RAM";;
  *)    echo "VERDICT_S3=不支持 suspend-to-RAM";;
esac
case "$MS" in
  *disk*|*s4*) echo "VERDICT_S4=支持 hibernate-to-disk";;
  *)    echo "VERDICT_S4=不支持 hibernate-to-disk";;
esac
SWAP_B=$(swapon --show --bytes --noheadings 2>/dev/null | awk '{s+=$3} END {print s+0}')
MEM_B=$(awk '/MemTotal/{print $2*1024}' /proc/meminfo 2>/dev/null)
echo "swap_bytes=${SWAP_B:-0} mem_bytes=${MEM_B:-0}"
if [ "${SWAP_B:-0}" -ge "${MEM_B:-1}" ] && [ "${MEM_B:-0}" -gt 0 ]; then
  echo "VERDICT_HIBERNATE=swap 足够，hibernate 可用"
else
  echo "VERDICT_HIBERNATE=swap 不足，hibernate 会失败；只能用 suspend"
fi

echo
echo "=== 10. USB 设备身份与端口 ==="
lsusb 2>/dev/null
for d in /sys/bus/usb/devices/*/; do
  echo "== $d"
  echo "  product=$(cat "$d/product" 2>/dev/null)"
  echo "  manufacturer=$(cat "$d/manufacturer" 2>/dev/null)"
  echo "  idVendor=$(cat "$d/idVendor" 2>/dev/null) idProduct=$(cat "$d/idProduct" 2>/dev/null)"
  echo "  busnum=$(cat "$d/busnum" 2>/dev/null) portnum=$(cat "$d/portnum" 2>/dev/null)"
  echo "  devpath=$(cat "$d/devpath" 2>/dev/null)"
done
echo "--- dmesg: USB 枚举与输入设备 ---"
dmesg 2>/dev/null | grep -Ei "usb [0-9]+-[0-9.]+: new|input:|hid-generic|Logitech" | tail -60 || true

echo
echo "=== 11. 网络连通性 ==="
echo "--- 默认路由 / DNS ---"
ip route show default 2>&1
GW=$(ip route show default 2>/dev/null | awk '{print $3; exit}')
echo "gateway=$GW"
echo "resolv.conf:"; cat /etc/resolv.conf 2>&1
echo "--- ping 网关 ---"
ping -c 3 -W 2 "${GW:-192.168.1.1}" 2>&1 | tail -3
echo "--- ping 外网 ---"
for h in 223.5.5.5 114.114.114.114 1.1.1.1 8.8.8.8; do
  echo "[$h] $(ping -c 3 -W 2 "$h" 2>&1 | tail -2 | tr '\n' ' ')"
done
echo "--- DNS 解析 ---"
for d in github.com api.github.com controlplane.tailscale.com login.tailscale.com; do
  echo "$d -> $(getent hosts "$d" 2>&1 | head -2 | tr '\n' ' ')"
done
echo "--- HTTPS 出网 ---"
for u in https://api.github.com https://controlplane.tailscale.com https://www.baidu.com; do
  echo "[$u] $(curl -sS -o /dev/null -w 'http=%{http_code} dns=%{time_namelookup}s conn=%{time_connect}s total=%{time_total}s' --max-time 10 "$u" 2>&1)"
done
echo "--- tailscale 自检 ---"
tailscale ip -4 2>&1
tailscale status 2>&1 | head -25
command -v tailscale >/dev/null && tailscale netcheck 2>&1 | head -30
echo "--- tailscale ping 对端 s4 (100.83.128.67) ---"
tailscale ping --c 3 --timeout=8s 100.83.128.67 2>&1 | tail -4 || true
echo "--- 网卡计数 / 错误 ---"
for i in $(ls /sys/class/net | grep -v '^lo$'); do
  echo "$i rx=$(cat /sys/class/net/$i/statistics/rx_bytes 2>/dev/null) tx=$(cat /sys/class/net/$i/statistics/tx_bytes 2>/dev/null) errs=$(cat /sys/class/net/$i/statistics/rx_errors 2>/dev/null)/$(cat /sys/class/net/$i/statistics/tx_errors 2>/dev/null) carrier=$(cat /sys/class/net/$i/carrier 2>/dev/null)"
done
echo "--- 无线链路 ---"
if command -v iw >/dev/null; then
  for i in $(ls /sys/class/net); do
    if [ -d "/sys/class/net/$i/wireless" ]; then
      echo "wireless iface=$i"
      iw dev "$i" link 2>&1 | head -12
      iw dev "$i" station dump 2>&1 | grep -Ei 'signal|bitrate|tx bytes|rx bytes|connected time' | head -10
    fi
  done
else
  echo "NO iw"
fi
echo "--- 路由表全览 ---"
ip route 2>&1
echo "--- 监听端口 ---"
ss -tulpn 2>&1 | head -30 || true

echo
echo "=== 12. TCP 出网诊断 ==="
echo "--- 策略路由 / 路由决策 ---"
ip rule show 2>&1
for t in 20.6.7.17 223.5.5.5 104.16.0.1; do echo "route get $t -> $(ip route get "$t" 2>&1 | head -1)"; done
echo "--- nftables ---"
nft list ruleset 2>&1 | head -60 || echo "NO nft"
echo "--- iptables nat ---"
iptables -t nat -S 2>&1 | head -30 || echo "NO iptables"
echo "--- TCP 直连测试（不经 DNS）---"
for tgt in "192.168.1.1 80" "223.5.5.5 53" "20.6.7.17 443" "20.205.243.168 443" "1.1.1.1 443" "104.16.0.1 443"; do
  set -- $tgt
  if timeout 6 bash -c "cat < /dev/null > /dev/tcp/$1/$2" 2>/dev/null; then echo "TCP $1:$2 OK"; else echo "TCP $1:$2 FAIL/timeout"; fi
done
echo "--- TCP 指定源接口出网（绕 TUN 源绑定）---"
timeout 8 curl -sS -o /dev/null -w "if_bind http=%{http_code} conn=%{time_connect} total=%{time_total}\n" --interface wlx04a1516b3598 --max-time 8 https://www.baidu.com 2>&1 || true
echo "--- 代理环境 / systemd 代理配置 ---"
env | grep -i proxy || echo "no proxy env"
systemctl list-units --type=service --state=running 2>&1 | grep -Ei "xray|tun2socks|clash|sing-box|v2ray|proxy" || true
echo "--- xray / tun2socks 进程与最近日志 ---"
ps -eo pid,etime,cmd 2>&1 | grep -Ei "xray|tun2socks" | grep -v grep
journalctl -u xray --no-pager -n 25 2>&1 | tail -25 || true
echo "--- tailscaled 日志里的连接问题 ---"
journalctl -u tailscaled --no-pager -n 40 2>&1 | grep -Ei "error|timeout|unable|dial" | tail -20 || true
