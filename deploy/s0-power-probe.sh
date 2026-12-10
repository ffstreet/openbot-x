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
dmesg 2>/dev/null | grep -Ei "usb [0-9]+-[0-9.]+: new|input:|hid-generic|Logitech" | tail -60
