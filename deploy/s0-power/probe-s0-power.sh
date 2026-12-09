#!/usr/bin/env bash
# s0 休眠/唤醒能力体检 —— 在 s0 本机以 root 运行
set -uo pipefail
echo "===== 1. 网卡与 192.168.1.10 归属 ====="
ip -br addr
ip route
for i in $(ls /sys/class/net | grep -v "^lo$"); do
  echo "--- $i ---"
  echo "  mac=$(cat /sys/class/net/$i/address 2>/dev/null)  carrier=$(cat /sys/class/net/$i/carrier 2>/dev/null)  wol=$(cat /sys/class/net/$i/wol 2>/dev/null)"
  ethtool -i "$i" 2>&1 | sed 's/^/  /' | head -4
  ethtool "$i" 2>&1 | grep -Ei "wake-on|supports wake|link detected|speed|duplex" | sed 's/^/  /'
done
echo "--- USB 网卡（WiFi dongle 一般不支持魔术包）---"
lsusb 2>/dev/null | grep -Ei "net|wireless|realtek|ralink"

echo
echo "===== 2. 电源能力 ====="
echo "  mem_sleep: $(cat /sys/power/mem_sleep 2>&1)"
echo "  state:     $(cat /sys/power/state 2>&1)"
echo "  RTC:       $(ls /sys/class/rtc 2>&1)"
echo "  rtcwake:   $(command -v rtcwake || echo 'apt install rtcwake')"
echo "  wakealarm: $(cat /sys/class/rtc/rtc0/wakealarm 2>&1)"
free -h
echo "  swap:"; swapon --show 2>&1

echo
echo "===== 3. 关键服务 ====="
for u in ssh tailscaled nginx docker openbot; do
  echo "  $u: $(systemctl is-active $u 2>&1) / enabled=$(systemctl is-enabled $u 2>&1)"
done
echo "  openbot-serve-sync.timer: $(systemctl is-active openbot-serve-sync.timer 2>&1)"

echo
echo "===== 4. BIOS ====="
cat /sys/class/dmi/id/product_name /sys/class/dmi/id/board_name /sys/class/dmi/id/bios_version 2>&1 | sed "s/^/  /"
echo "  BIOS 需人工确认: Wake on LAN=Enabled, ErP Ready=Disabled, Resume by PCI-E/PME=Enabled"
