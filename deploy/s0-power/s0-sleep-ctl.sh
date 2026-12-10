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
ENV=/etc/s0/sleep-cycle.env

log() { printf '%s [%s] %s\n' "$(date -Is)" "$TAG" "$*"; }
die() { log "错误: $*"; exit 1; }

[ "$(id -u)" = "0" ] || die "需要 root"

case "$ACTION" in
  install)
    [ -f "$SRC_DIR/s0-sleep-cycle.sh" ] || die "缺 $SRC_DIR/s0-sleep-cycle.sh"
    log "安装 s0-sleep-cycle.sh -> /usr/local/sbin/"
    install -Dm755 "$SRC_DIR/s0-sleep-cycle.sh" /usr/local/sbin/s0-sleep-cycle.sh

    mkdir -p /etc/s0
    if [ -f "$ENV" ]; then
      log "保留已有配置 $ENV（旧值备份到 $ENV.bak）"
      cp -a "$ENV" "$ENV.bak.$(date +%s)"
    else
      install -Dm644 "$SRC_DIR/sleep-cycle.env.example" "$ENV"
      log "写入默认配置 $ENV"
    fi

    # 命令行/环境变量覆盖配置文件（只覆盖给了值的项）
    if [ -n "${MODE:-}" ]; then     then grep -q '^MODE=' "$ENV" && sed -i "s|^MODE=.*|MODE=$MODE|" "$ENV" || echo "MODE=$MODE" >> "$ENV"; fi
    if [ -n "${SLEEP_AT:-}" ]; then then grep -q '^SLEEP_AT=' "$ENV" && sed -i "s|^SLEEP_AT=.*|SLEEP_AT=$SLEEP_AT|" "$ENV" || echo "SLEEP_AT=$SLEEP_AT" >> "$ENV"; fi
    if [ -n "${WAKE_AT:-}" ]; then  then grep -q '^WAKE_AT=' "$ENV"  && sed -i "s|^WAKE_AT=.*|WAKE_AT=$WAKE_AT|" "$ENV"  || echo "WAKE_AT=$WAKE_AT" >> "$ENV"; fi

    SLEEP_AT_EFF="$(sed -n 's/^SLEEP_AT=//p' "$ENV" | tail -n1)"; SLEEP_AT_EFF="${SLEEP_AT_EFF:-02:00}"

    log "安装 systemd unit"
    install -Dm644 "$SRC_DIR/s0-sleep-cycle.service" /etc/systemd/system/s0-sleep-cycle.service
    cat > /etc/systemd/system/s0-sleep-cycle.timer <<EOF
[Unit]
Description=s0 定时休眠（到点睡，RTC 闹钟到点自醒）

[Timer]
OnCalendar=*-*-* ${SLEEP_AT_EFF}
Persistent=true
Unit=s0-sleep-cycle.service

[Install]
WantedBy=timers.target
EOF

    systemctl daemon-reload
    systemctl enable --now s0-sleep-cycle.timer
    log "定时器已启用：睡 ${SLEEP_AT_EFF}，醒 $(sed -n 's/^WAKE_AT=//p' "$ENV" | tail -n1)"
    systemctl list-timers s0-sleep-cycle.timer --no-pager || true
    bash /usr/local/sbin/s0-sleep-cycle.sh --status
    log "完成。要立刻实测一轮：ACTION=sleep-now WAKE_IN=5 bash $0"
    ;;

  status)
    log "== 定时器 =="
    systemctl list-timers s0-sleep-cycle.timer --no-pager || true
    systemctl is-enabled s0-sleep-cycle.timer 2>/dev/null || true
    systemctl is-active  s0-sleep-cycle.timer 2>/dev/null || true
    log "== 配置 =="
    [ -f "$ENV" ] && cat "$ENV" || log "无 $ENV"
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
    for f in /sys/class/rtc/rtc*/wakealarm; do [ -w "$f" ] && echo 0 > "$f" 2>/dev/null; done
    log "已停用，RTC 闹钟已清零"
    ;;

  sleep-now)
    ARGS=()
    [ -n "${MODE:-}" ]    && ARGS+=(--mode "$MODE")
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
    die "未知 ACTION=$ACTION（可用 install/status/disarm/sleep-now）"
    ;;
esac
