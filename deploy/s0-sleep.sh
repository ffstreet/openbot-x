#!/usr/bin/env bash
# s0 休眠（可定时自唤醒）
# 用法:
#   bash s0-sleep.sh check                  # 只报告能力，不改状态
#   bash s0-sleep.sh suspend                # 挂起到内存 S3
#   bash s0-sleep.sh hibernate              # 休眠到磁盘 S4
#   bash s0-sleep.sh suspend --wake-in 240  # 睡 240 分钟后由 RTC 自己唤醒
#   bash s0-sleep.sh hibernate --wake-in 240
# --wake-in 用 rtcwake 闹钟，属于"不依赖任何人的定时自醒"。
set -uo pipefail
MODE="${1:-check}"
WAKE_MIN=""
if [ "${2:-}" = "--wake-in" ]; then WAKE_MIN="${3:-}"; fi

log() { echo "[s0-sleep] $*"; }

log "mode=$MODE wake_in=${WAKE_MIN:-none}"
MS=$(cat /sys/power/mem_sleep 2>/dev/null)
MEM_B=$(awk '/MemTotal/{print $2*1024}' /proc/meminfo 2>/dev/null)
SWAP_B=$(swapon --show --bytes --noheadings 2>/dev/null | awk '{s+=$3} END {print s+0}')
log "mem_sleep=$MS"
log "mem_bytes=${MEM_B:-0} swap_bytes=${SWAP_B:-0}"

can_suspend() { case "$MS" in *s3*) return 0;; *) return 1;; esac; }
can_hibernate() {
  case "$MS" in *disk*|*s4*) ;; *) return 1;; esac
  [ "${SWAP_B:-0}" -ge "${MEM_B:-1}" ] && [ "${MEM_B:-0}" -gt 0 ]
}

# 魔术包只在物理网卡上有意义；USB WiFi 网卡不行。
for i in $(ls /sys/class/net 2>/dev/null | grep -v '^lo$'); do
  SYSFS=$(readlink -f "/sys/class/net/$i" 2>/dev/null)
  case "$SYSFS" in
    *usb*) log "跳过 $i（USB 设备，魔术包无效）"; continue;;
  esac
  if ethtool "$i" 2>/dev/null | grep -qi "supports wake-on:.*g"; then
    log "开启 $i 魔术包接收 (wol g)"
    ethtool -s "$i" wol g 2>/dev/null || true
  fi
done

if [ "$MODE" = "check" ]; then
  log "仅能力检查，未改变任何状态"
  can_suspend   && log "可用: systemctl suspend"   || log "不可用: suspend (mem_sleep 无 s3)"
  can_hibernate && log "可用: systemctl hibernate" || log "不可用: hibernate (需 swap>=内存且 mem_sleep 支持 disk)"
  command -v rtcwake >/dev/null 2>&1 && log "rtcwake 可用" || log "rtcwake 缺失 (apt install rtcwake)"
  exit 0
fi

if [ -n "$WAKE_MIN" ]; then
  if ! command -v rtcwake >/dev/null 2>&1; then
    log "缺少 rtcwake，无法设定 RTC 自唤醒"; exit 3
  fi
  if [ ! -e /dev/rtc0 ]; then
    log "没有 /dev/rtc0，无法设定 RTC 自唤醒"; exit 3
  fi
  TARGET=$(( $(date +%s) + WAKE_MIN * 60 ))
  log "设定 RTC 闹钟在 epoch $TARGET（$(date -d "@$TARGET" '+%F %T %Z' 2>/dev/null)）"
  rtcwake -m no -t "$TARGET" || { log "rtcwake 设置失败"; exit 4; }
fi

case "$MODE" in
  suspend)
    can_suspend || { log "本机 mem_sleep 不支持 s3: $MS"; exit 5; }
    log "执行 systemctl suspend"
    systemctl suspend
    ;;
  hibernate)
    can_hibernate || { log "hibernate 条件不满足（mem_sleep=$MS swap=${SWAP_B:-0} mem=${MEM_B:-0}）"; exit 5; }
    log "执行 systemctl hibernate"
    systemctl hibernate
    ;;
  *)
    log "未知模式: $MODE"; exit 2;;
esac
log "已下发，命令返回即表示机器已进入睡眠流程"
