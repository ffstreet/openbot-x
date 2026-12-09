#!/usr/bin/env bash
# 在 s0 上执行的 CI 任务（由 .github/workflows/s0-ops.yml 通过 Tailscale SSH 送进来）
# STAGE 环境变量选阶段: install | service | migrate | verify
set -uo pipefail

STAGE="${STAGE:-verify}"
BRANCH=deploy/s0-chatterbox-x
RAW="https://raw.githubusercontent.com/ffstreet/openbot-x/${BRANCH}/deploy"
BASE=/mnt/s0data/chatterbox
TASK_LOG=/var/log/s0-ci-task.log

mkdir -p /var/log
exec > >(tee -a "$TASK_LOG") 2>&1

echo "=== s0 CI task start $(date -Is) stage=$STAGE ==="
echo "host=$(hostname) user=$(id -un)"

stage_install() {
  echo "== 等别的安装进程跑完 =="
  for i in $(seq 1 80); do
    if pgrep -f "pip install" >/dev/null 2>&1 || pgrep -f "s0-chatterbox-install.sh" >/dev/null 2>&1; then
      echo "[wait] 还有安装进程在跑（第 $i 次，30s 后再看）"
      sleep 30
    else
      echo "[wait] 没有别的安装进程"
      break
    fi
  done
  echo "== 磁盘现状 =="
  df -h / /mnt/data /mnt/s0data 2>&1
  du -sh "$BASE" 2>/dev/null || true
  echo "== 取安装脚本 =="
  curl -fsSL "$RAW/s0-chatterbox-install.sh" -o /tmp/s0-chatterbox-install.sh
  echo "sha256: $(sha256sum /tmp/s0-chatterbox-install.sh)"
  bash -n /tmp/s0-chatterbox-install.sh && echo "syntax OK"
  echo "== 跑安装 =="
  bash /tmp/s0-chatterbox-install.sh --model mtl
  echo "installer exit=$?"
  echo "== 安装日志尾部 =="
  tail -n 60 "$BASE/chatterbox-install.log" 2>/dev/null || true
  echo "== 版本与导入自检 =="
  "$BASE/venv/bin/python" - <<'PYEOF'
import importlib, pkgutil
import torch, torchaudio, numpy
print("torch", torch.__version__, "cuda_avail", torch.cuda.is_available())
print("torchaudio", torchaudio.__version__, "numpy", numpy.__version__)
try:
    import chatterbox
    mods = [m.name for m in pkgutil.iter_modules(chatterbox.__path__)]
    print("chatterbox modules:", mods)
    for name in mods:
        try:
            mod = importlib.import_module("chatterbox." + name)
        except Exception as exc:
            print("  import fail", name, repr(exc))
            continue
        for cls in ("ChatterboxMultilingualTTS", "ChatterboxTurboTTS"):
            if hasattr(mod, cls):
                print("  found chatterbox.%s.%s" % (name, cls))
except Exception as exc:
    print("chatterbox import failed:", repr(exc))
PYEOF
  echo "== 产出 =="
  ls -l "$BASE/out/" 2>/dev/null || true
  du -sh "$BASE" "$BASE/venv" "$BASE/hf" 2>/dev/null || true
  df -h / /mnt/s0data 2>&1
}

stage_service() {
  echo "== 取服务安装脚本 =="
  curl -fsSL "$RAW/s0-chatterbox-server-install.sh" -o /tmp/cb-server-install.sh
  bash -n /tmp/cb-server-install.sh && echo "syntax OK"
  echo "== 跑服务安装 =="
  bash /tmp/cb-server-install.sh
  echo "server installer exit=$?"
  echo "== 服务状态 =="
  systemctl status chatterbox-tts.service --no-pager 2>&1 | head -30
  journalctl -u chatterbox-tts.service --no-pager --lines=25 2>&1
  echo "== 接口自检 =="
  curl -sS --max-time 20 http://127.0.0.1:8010/v1/models; echo
  curl -sS --max-time 20 http://127.0.0.1:8010/v1/audio/voices; echo
  echo "== 中文合成 =="
  time curl -sS --max-time 900 -X POST http://127.0.0.1:8010/v1/audio/speech \
    -H "Content-Type: application/json" \
    -d "{\"model\":\"chatterbox-tts-v3\",\"input\":\"你好，这是 s0 上的 Chatterbox 语音测试。\",\"voice\":\"chatterbox-tts-v3\"}" \
    -o /tmp/zh.wav
  ls -l /tmp/zh.wav
  python3 - <<'PYEOF'
import wave
try:
    w = wave.open('/tmp/zh.wav')
    print('wav channels', w.getnchannels(), 'rate', w.getframerate(), 'width', w.getsampwidth(), 'frames', w.getnframes())
except Exception as exc:
    print('wav read failed', repr(exc))
PYEOF
  echo "== 写 OpenBot Voice Server 配置 =="
  curl -fsSL "$RAW/s0-chatterbox-config.sh" -o /tmp/cb-config.sh
  bash -n /tmp/cb-config.sh && echo "syntax OK"
  bash /tmp/cb-config.sh
  echo "config exit=$?"
  cat /var/lib/openbot/.config/OpenBot/voice-server.json 2>/dev/null || true
  echo "== OpenBot 状态 =="
  systemctl status openbot.service --no-pager 2>&1 | head -25
  journalctl -u openbot --no-pager --lines=30 2>&1
}

stage_migrate() {
  echo "== 现状 =="
  df -h / /mnt/data /mnt/s0data
  du -sh /opt/OpenBot /var/lib/openbot 2>/dev/null
  id openbot
  ls -ld /mnt/s0data /var/lib/openbot /opt/OpenBot
  systemctl cat openbot.service 2>&1 | head -40
  grep -rn "/opt/OpenBot" /etc/systemd/system/ 2>/dev/null | head -20
  if mountpoint -q /var/lib/openbot; then
    echo "== 已经是 bind mount，跳过搬运 =="
  else
    echo "== 搬 userData: /var/lib/openbot -> /mnt/s0data/openbot-data =="
    mkdir -p /mnt/s0data/openbot-data
    cp -a /var/lib/openbot/. /mnt/s0data/openbot-data/
    chown --reference=/var/lib/openbot /mnt/s0data/openbot-data
    chmod --reference=/var/lib/openbot /mnt/s0data/openbot-data
    cat > /etc/systemd/system/mnt-s0data-openbot-data.mount <<'MOUNT'
[Unit]
Description=OpenBot userData bind mount onto /mnt/s0data
Before=openbot.service

[Mount]
What=/mnt/s0data/openbot-data
Where=/var/lib/openbot
Type=bind
Options=bind

[Install]
WantedBy=multi-user.target
MOUNT
    mkdir -p /etc/systemd/system/openbot.service.d
    cat > /etc/systemd/system/openbot.service.d/override.conf <<'OVERRIDE'
[Unit]
RequiresMountsFor=/var/lib/openbot
OVERRIDE
    systemctl daemon-reload
    systemctl enable mnt-s0data-openbot-data.mount
    systemctl stop openbot.service
    systemctl start mnt-s0data-openbot-data.mount
    systemctl start openbot.service
    sleep 5
    if ! systemctl is-active --quiet openbot.service; then
      echo "!! openbot 起不来，回滚 =="
      systemctl stop openbot.service 2>&1 || true
      systemctl unmount /var/lib/openbot 2>&1 || true
      systemctl disable mnt-s0data-openbot-data.mount 2>&1 || true
      rm -f /etc/systemd/system/mnt-s0data-openbot-data.mount
      rm -rf /etc/systemd/system/openbot.service.d
      systemctl daemon-reload
      systemctl start openbot.service
      journalctl -u openbot --no-pager --lines=30
      return 1
    fi
  fi
  echo "== 校验 =="
  systemctl status mnt-s0data-openbot-data.mount --no-pager 2>&1 | head -12
  mountpoint /var/lib/openbot && echo MOUNT_OK || echo MOUNT_MISSING
  ls -ld /var/lib/openbot
  ls -la /var/lib/openbot 2>&1 | head -20
  systemctl is-active openbot.service
  journalctl -u openbot --no-pager --lines=25 2>&1
  df -h / /mnt/s0data
}

stage_verify() {
  echo "== 磁盘 =="
  df -h / /mnt/data /mnt/s0data
  echo "== 服务状态 =="
  for u in openbot.service chatterbox-tts.service openbot-update.timer mnt-s0data-openbot-data.mount; do
    printf "%s => " "$u"
    systemctl is-active "$u" 2>&1 || true
  done
  echo "== tailscale serve =="
  tailscale serve status 2>&1 | head -20
  echo "== 8444 / 8445 =="
  curl -k -s -o /dev/null -w "8444 => %{http_code}\n" --max-time 20 https://s0.bombay-char.ts.net:8444/
  curl -k -s -o /dev/null -w "8445 => %{http_code}\n" --max-time 20 https://s0.bombay-char.ts.net:8445/app
  echo "== Voice Server =="
  curl -sS --max-time 20 http://127.0.0.1:8010/v1/models 2>&1; echo
  cat /var/lib/openbot/.config/OpenBot/voice-server.json 2>/dev/null || true
  echo "== 产物 =="
  ls -l "$BASE/out/" "$BASE/voice-server-test.wav" 2>/dev/null || true
  du -sh "$BASE" /mnt/s0data/openbot-data /opt/OpenBot 2>/dev/null
  echo "== openbot 日志尾部 =="
  journalctl -u openbot --no-pager --lines=20 2>&1
}

case "$STAGE" in
  install) stage_install ;;
  service) stage_service ;;
  migrate) stage_migrate ;;
  verify) stage_verify ;;
  *) echo "未知阶段: $STAGE"; exit 2 ;;
esac

echo "=== s0 CI task end $(date -Is) stage=$STAGE ==="
