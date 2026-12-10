#!/usr/bin/env bash
# s0 睡眠循环：设 RTC 闹钟 → 休眠 → 到点自己醒
#
# 用法：
#   s0-sleep-cycle.sh                 # 读 /etc/s0/sleep-cycle.env
#   s0-sleep-cycle.sh --wake-in 5     # 现在睡，5 分钟后自醒（用于实测一轮）
#   s0-sleep-cycle.sh --wake-at 08:00 # 现在睡，今天/明天 08:00 自醒
#   s0-sleep-cycle.sh --mode hibernate
#   s0-sleep-cycle.sh --status        # 只读状态，不睡
#
# MODE=auto 时：内核支持 S4 且 swap >= 物理内存就用 hibernate，否则用 suspend。
# 理由：本机上网链路是 USB WiFi 网卡，S3 下 USB 口常掉电，resume 后网卡可能起不来
# （醒来但失联）；S4 休眠到磁盘 resume 像开机，USB 会重新枚举。
#
# 退出码：0 正常 / 2 参数缺失 / 3 该休眠档不支持 / 4 RTC 或 rtcwake 不可用
set -uo pipefail

ENV_FILE="${S0_SLEEP_ENV:-/etc/s0/sleep-cycle.env}"
LOG_TAG="s0-sleep-cycle"
CLI_MODE=""; CLI_WAKE_AT=""; CLI_WAKE_IN=""; DO_STATUS=0

log() { printf '%s [%s] %s\n' "$(date -Is)" "$LOG_TAG" "$*"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --mode)     CLI_MODE="${2:-}"; shift 2 ;;
    --wake-at)  CLI_WAKE_AT="${2:-}"; shift 2 ;;
    --wake-in)  CLI_WAKE_IN="${2:-}"; shift 2 ;;
    --status)   DO_STATUS=1; shift ;;
    -h|--help)  sed -n '2,16p' "$0"; exit 0 ;;
    *) log "未知参数: $1"; exit 2 ;;
  esac
done

if [ -f "$ENV_FILE" ]; then
  # shellcheck disable=SC1090
  . "$ENV_FILE"
  log "已加载配置 $ENV_FILE"
else
  log "无配置文件 $ENV_FILE，改用命令行参数"
fi
: "${MODE:=auto}"
: "${WAKE_AT:=}"
: "${WAKE_IN:=}"
MODE="${CLI_MODE:-$MODE}"
WAKE_AT="${CLI_WAKE_AT:-$WAKE_AT}"
WAKE_IN="${CLI_WAKE_IN:-$WAKE_IN}"

RTC_DIR="$(ls -d /sys/class/rtc/rtc* 2>/dev/null | head -n1)"
ALARM_FILE="${RTC_DIR}/wakealarm"

MEM_KB=$(awk '/MemTotal/{print $2}' /proc/meminfo)
SWAP_KB=$(awk '/SwapTotal/{print $2}' /proc/meminfo)

# 2) --status：只读
if [ "$DO_STATUS" = "1" ]; then
  ALARM="0"; [ -r "$ALARM_FILE" ] && ALARM="$(cat "$ALARM_FILE" 2>/dev/null || echo 0)"
  NEXT="none"; [ -n "$ALARM" ] && [ "$ALARM" != "0" ] && NEXT="$(date -Is -d "@$ALARM" 2>/dev/null || echo "epoch:$ALARM")"
  echo "STATUS mode=$MODE wake_at=$WAKE_AT wake_in=$WAKE_IN"
  echo "STATUS wakealarm=$ALARM next_wake=$NEXT"
  echo "STATUS state=$(tr '\n' ',' < /sys/power/state 2>/dev/null)"
  echo "STATUS swap_total_kb=$SWAP_KB mem_total_kb=$MEM_KB"
  echo "STATUS rtc=$RTC_DIR"
  exit 0
fi

# 取消标记：定时器路径（无 CLI 参数）下拒绝休眠；手动 sleep-now 不受此限制。
if [ -z "$CLI_MODE" ] && [ -z "$CLI_WAKE_AT" ] && [ -z "$CLI_WAKE_IN" ] && [ -f "${S0_SLEEP_CANCEL_FILE:-/etc/s0/sleep-canceled}" ]; then
  log "检测到取消标记 ${S0_SLEEP_CANCEL_FILE:-/etc/s0/sleep-canceled}，拒绝休眠"
  exit 0
fi

# 3) 前置检查
command -v rtcwake >/dev/null 2>&1 || { log "缺 rtcwake（apt-get install -y rtcwake）"; exit 4; }
[ -n "$RTC_DIR" ] || { log "无 RTC 设备"; exit 4; }

has_disk=0; grep -qw disk /sys/power/state && has_disk=1
has_mem=0;  grep -qw mem  /sys/power/state && has_mem=1

if [ "$MODE" = "auto" ]; then
  if [ "$has_disk" = "1" ] && [ "${SWAP_KB:-0}" -ge "${MEM_KB:-1}" ]; then
    MODE=hibernate
  else
    MODE=suspend
  fi
  log "MODE=auto 判定为 $MODE（has_disk=$has_disk swap=${SWAP_KB}kB mem=${MEM_KB}kB）"
fi

case "$MODE" in
  suspend)   [ "$has_mem" = "1" ]  || { log "内核不支持 S3(mem)";  exit 3; } ;;
  hibernate) [ "$has_disk" = "1" ] || { log "内核不支持 S4(disk)"; exit 3; } ;;
  *) log "MODE 只能是 auto/suspend/hibernate，收到: $MODE"; exit 2 ;;
esac

NOW=$(date +%s)
if [ -n "$WAKE_IN" ]; then
  case "$WAKE_IN" in ''|*[!0-9]*) log "--wake-in 必须是整数分钟"; exit 2 ;; esac
  TARGET=$((NOW + WAKE_IN * 60))
elif [ -n "$WAKE_AT" ]; then
  TARGET=$(date -d "today $WAKE_AT" +%s 2>/dev/null || echo 0)
  [ "$TARGET" -gt $((NOW + 60)) ] || TARGET=$(date -d "tomorrow $WAKE_AT" +%s 2>/dev/null || echo 0)
  [ "$TARGET" -gt $((NOW + 60)) ] || { log "无法解析 --wake-at $WAKE_AT"; exit 2; }
else
  log "既没有 --wake-at 也没有 --wake-in"; exit 2
fi

log "mode=$MODE target=$(date -Is -d "@$TARGET") (epoch $TARGET) ram=${MEM_KB}kB swap=${SWAP_KB}kB"
if [ "$MODE" = "hibernate" ] && [ "${SWAP_KB:-0}" -lt "${MEM_KB:-1}" ]; then
  log "swap(${SWAP_KB}kB) 小于物理内存(${MEM_KB}kB)，休眠镜像可能写不下，resume 会失败"
fi

# 4) 武装 RTC 闹钟
rtcwake -m no -t "$TARGET" || { log "设置 RTC 闹钟失败"; exit 4; }
# arm every RTC: rtcwake only writes /dev/rtc0, but the BIOS may honour a different RTC.
# so push the same target epoch into the wakealarm of every RTC device.
for wa in /sys/class/rtc/rtc*/wakealarm; do
  [ -w "$wa" ] || continue
  if echo "$TARGET" > "$wa" 2>/dev/null; then
    log "RTC alarm written to $wa = $(cat "$wa" 2>/dev/null)"
  else
    log "failed to write RTC alarm to $wa"
  fi
done
ALARM="$(cat "$ALARM_FILE" 2>/dev/null || echo 0)"
log "wakealarm=$ALARM"
if [ -z "$ALARM" ] || [ "$ALARM" = "0" ]; then
  log "RTC 闹钟未生效（wakealarm=0），放弃休眠"
  exit 4
fi

# 5) 睡
# rtcwake 只认 mem(S3)/disk(S4)，不认 suspend/hibernate，这里做一次映射
RTC_MODE=""
case "$MODE" in
  suspend)   RTC_MODE=mem ;;
  hibernate) RTC_MODE=disk ;;
  *)         RTC_MODE="$MODE" ;;
esac
log "进入休眠：$MODE（rtcwake -m $RTC_MODE）"
rtcwake -m "$RTC_MODE" -t "$TARGET"
RC=$?
log "已从休眠返回（rtcwake rc=$RC），当前时间 $(date -Is)"
log "resume 后网卡："
# after resume the USB NIC may not be enumerated (machine alive but unreachable):
# wait up to 30s, and if it still has no IPv4 reload rtl8192cu and restart NetworkManager.
for i in $(seq 1 30); do
  ip -4 addr show dev wlx04a1516b3598 2>/dev/null | grep -q 'inet ' && break
  sleep 1
done
if ! ip -4 addr show dev wlx04a1516b3598 2>/dev/null | grep -q 'inet '; then
  log "no IPv4 on wlx04a1516b3598 30s after resume: reload rtl8192cu and restart NetworkManager"
  modprobe -r rtl8192cu 2>/dev/null || true
  sleep 2
  modprobe rtl8192cu 2>/dev/null || true
  systemctl restart NetworkManager 2>/dev/null || true
  sleep 5
fi
ip -brief addr show 2>/dev/null | sed 's/^/  /'
exit 0
