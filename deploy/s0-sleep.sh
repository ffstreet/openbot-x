#!/usr/bin/env bash
# s0 休眠：先检查能力，再执行（默认 dry-run）
# 用法: bash s0-sleep.sh            # 只报告能力
#       bash s0-sleep.sh suspend    # 挂起到内存(S3)
#       bash s0-sleep.sh hibernate  # 休眠到磁盘(S4)
set -uo pipefail
MODE="${1:-check}"

echo "== 电源能力 =="
echo "mem_sleep: $(cat /sys/power/mem_sleep 2>&1)"
echo "state: $(cat /sys/power/state 2>&1)"
echo "swap: $(swapon --show 2>&1 | tr '\n' ' ')"
echo "mem: $(free -h 2>/dev/null | awk '/^Mem:/{print $2" total, "$7" available"}')"

echo "== 网卡与 WoL =="
for i in $(ls /sys/class/net | grep -v "^lo$"); do
  ip=$(ip -4 -o addr show "$i" 2>/dev/null | awk '{print $4}' | tr '\n' ',')
  echo "--- $i  ip=$ip mac=$(cat /sys/class/net/$i/address) driver=$(ethtool -i $i 2>/dev/null | awk -F': ' '/driver/{print $2}')"
  echo "    supports_wake: $(ethtool $i 2>/dev/null | grep -i "supports wake-on" | tr -s ' ')"
  echo "    wake_on_now:   $(ethtool $i 2>/dev/null | grep -i "^ *Wake-on:" | tr -s ' ')"
done

if [ "$MODE" = "check" ]; then
  echo "== 只做能力检查，未执行任何状态变更 =="
  exit 0
fi

echo "== 启用魔术包接收（仅物理网卡）=="
for i in $(ls /sys/class/net | grep -v "^lo$"); do
  if ethtool $i 2>/dev/null | grep -qi "supports wake-on:.*g"; then
    ethtool -s $i wol g && echo "  $i -> wol g 已开启"
  fi
done

case "$MODE" in
  suspend)
    echo "== 执行 systemctl suspend =="
    systemctl suspend
    ;;
  hibernate)
    echo "== 执行 systemctl hibernate =="
    systemctl hibernate
    ;;
  *)
    echo "未知模式: $MODE" >&2; exit 2
    ;;
esac
