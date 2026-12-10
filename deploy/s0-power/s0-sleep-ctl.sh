#!/usr/bin/env bash
# s0 睡眠循环的远程控制面（在 s0 上执行；通常由 CI 通过 tailscale ssh 调用）。
#
# 用法：ACTION=install|status|disarm|sleep-now bash s0-sleep-ctl.sh
# 可用环境变量：
#   ACTION      install | status | disarm | sleep-now
#   MODE        auto | suspend | hibernate
#   SLEEP_AT    每天几点睡（HH:MM，本地时区）
#   WAKE_AT     每天几点醒（HH:MM，本地时区）
#   WAKE_IN     sleep-now 时用：多少分钟后醒
#   SRC_DIR     脚本与 unit 所在目录，默认 /tmp/s0-sleep
set -uo pipefail

ACTION="${ACTION:-status}"
SRC_DIR="${SRC_DIR:-/tmp/s0-sleep}"
TAG="s0-sleep-ctl"
ENV_FILE="${S0_SLEEP_ENV:-/etc/s0/sleep-cycle.env}"
CANCEL_FILE="${S0_SLEEP_CANCEL_FILE:-/etc/s0/sleep-canceled}"

log() { printf '%s [%s] %s\n' "$(date -Is)" "$TAG" "$*"; }
die() { log "错误: $*"; exit 1; }

# set_env <键> <值>：配置项有则替换，无则追加；值为空则不动
set_env() {
  local k="$1" v="$2"
  [ -n "$v" ] || return 0
  if grep -q "^${k}=" "$ENV_FILE"; then
    sed -i "s|^${k}=.*|${k}=${v}|" "$ENV_FILE"
  else
    echo "${k}=${v}" >> "$ENV_FILE"
  fi
}

[ "$(id -u)" = "0" ] || die "需要 root"

case "$ACTION" in
  install)
    [ -f "$CANCEL_FILE" ] && die "已取消自动休眠（$CANCEL_FILE 存在），拒绝安装定时睡眠"
    [ -f "$SRC_DIR/s0-sleep-cycle.sh" ] || die "缺 $SRC_DIR/s0-sleep-cycle.sh"
    log "安装 s0-sleep-cycle.sh -> /usr/local/sbin/"
    install -Dm755 "$SRC_DIR/s0-sleep-cycle.sh" /usr/local/sbin/s0-sleep-cycle.sh

    mkdir -p /etc/s0
    if [ -f "$ENV_FILE" ]; then
      log "保留已有配置 $ENV_FILE（旧值备份）"
      cp -a "$ENV_FILE" "$ENV_FILE.bak.$(date +%s)"
    else
      install -Dm644 "$SRC_DIR/sleep-cycle.env.example" "$ENV_FILE"
      log "写入默认配置 $ENV_FILE"
    fi

    set_env MODE "${MODE:-}"
    set_env SLEEP_AT "${SLEEP_AT:-}"
    set_env WAKE_AT "${WAKE_AT:-}"

    SLEEP_AT_EFF="$(sed -n 's/^SLEEP_AT=//p' "$ENV_FILE" | tail -n1)"
    SLEEP_AT_EFF="${SLEEP_AT_EFF:-02:00}"
    WAKE_AT_EFF="$(sed -n 's/^WAKE_AT=//p' "$ENV_FILE" | tail -n1)"
    WAKE_AT_EFF="${WAKE_AT_EFF:-07:30}"

    log "安装 systemd unit"
    install -Dm644 "$SRC_DIR/s0-sleep-cycle.service" /etc/systemd/system/s0-sleep-cycle.service
    cat > /etc/systemd/system/s0-sleep-cycle.timer <<EOF
[Unit]
Description=s0 定时休眠（到点睡，RTC 闹钟到点自醒）

[Timer]
OnCalendar=*-*-* ${SLEEP_AT_EFF}
Persistent=false
Unit=s0-sleep-cycle.service

[Install]
WantedBy=timers.target
EOF

    systemctl daemon-reload
    systemctl enable --now s0-sleep-cycle.timer
    log "定时器已启用：睡 ${SLEEP_AT_EFF}，醒 ${WAKE_AT_EFF}"
    systemctl list-timers s0-sleep-cycle.timer --no-pager || true
    bash /usr/local/sbin/s0-sleep-cycle.sh --status
    log "完成。要立刻实测一轮：ACTION=sleep-now WAKE_IN=5 bash $0"
    ;;

  status)
    log "== 定时器 =="
    systemctl list-timers s0-sleep-cycle.timer --no-pager || true
    echo "enabled=$(systemctl is-enabled s0-sleep-cycle.timer 2>/dev/null || echo unknown)"
    echo "active=$(systemctl is-active s0-sleep-cycle.timer 2>/dev/null || echo unknown)"
    log "== 配置 =="
    if [ -f "$ENV_FILE" ]; then
      cat "$ENV_FILE"
    else
      log "无 $ENV_FILE"
    fi
    log "== RTC 闹钟与硬件 =="
    if [ -x /usr/local/sbin/s0-sleep-cycle.sh ]; then
      bash /usr/local/sbin/s0-sleep-cycle.sh --status
    else
      log "未安装 s0-sleep-cycle.sh"
      cat /sys/class/rtc/rtc*/wakealarm 2>/dev/null || true
    fi
    ;;

  disarm)
    log "停用定时器"
    systemctl disable --now s0-sleep-cycle.timer 2>/dev/null || true
    systemctl stop s0-sleep-cycle.service 2>/dev/null || true
    for f in /sys/class/rtc/rtc*/wakealarm; do
      [ -w "$f" ] && echo 0 > "$f" 2>/dev/null
    done
    log "已停用，RTC 闹钟已清零"
    ;;

  cancel)
    log "取消自动休眠：停用、移除并屏蔽定时器"
    systemctl disable --now s0-sleep-cycle.timer 2>/dev/null || true
    systemctl stop s0-sleep-cycle.service 2>/dev/null || true
    rm -f /etc/systemd/system/s0-sleep-cycle.timer /etc/systemd/system/s0-sleep-cycle.service
    systemctl mask s0-sleep-cycle.timer s0-sleep-cycle.service 2>/dev/null || true
    systemctl daemon-reload
    mkdir -p /etc/s0
    printf 'canceled %s\n' "$(date -Is)" > "$CANCEL_FILE"
    for f in /sys/class/rtc/rtc*/wakealarm; do
      [ -w "$f" ] && echo 0 > "$f" 2>/dev/null
    done
    log "已取消：定时器已停用并屏蔽，RTC 闹钟已清零"
    ;;
  sleep-now)
    ARGS=()
    [ -n "${MODE:-}" ] && ARGS+=(--mode "$MODE")
    if [ -n "${WAKE_IN:-}" ]; then
      ARGS+=(--wake-in "$WAKE_IN")
    elif [ -n "${WAKE_AT:-}" ]; then
      ARGS+=(--wake-at "$WAKE_AT")
    else
      die "sleep-now 需要 WAKE_IN（分钟）或 WAKE_AT（HH:MM）"
    fi
    log "立即进入睡眠循环：${ARGS[*]}"
    exec bash /usr/local/sbin/s0-sleep-cycle.sh "${ARGS[@]}"
    ;;

  *)
    die "未知 ACTION=$ACTION（可用 install/status/disarm/cancel/sleep-now）"
    ;;
esac