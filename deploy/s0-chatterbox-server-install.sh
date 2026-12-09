#!/usr/bin/env bash
# 把 Chatterbox TTS 装成 systemd 服务，并暴露 OpenAI 兼容接口给 OpenBot 的 Voice Server。
# 前置：s0-chatterbox-install.sh 已经把 venv 装好（默认 /mnt/s0data/chatterbox/venv）。
set -euo pipefail

BASE="${BASE:-/mnt/s0data/chatterbox}"
PORT="${PORT:-8010}"
SVC_USER="${SVC_USER:-openbot}"
RAW="https://raw.githubusercontent.com/ffstreet/openbot-x/deploy/s0-chatterbox-x/deploy"

if [ ! -x "$BASE/venv/bin/python" ]; then
  echo "ERROR: $BASE/venv/bin/python 不存在，先跑 s0-chatterbox-install.sh" >&2
  exit 1
fi

echo "==> 准备 HuggingFace 缓存目录 $BASE/hf-cache"
mkdir -p "$BASE/hf-cache"
# 安装时以 root 跑的，权重落在 /root/.cache/huggingface；搬到大盘并交给 openbot 用户
if [ -d /root/.cache/huggingface ] && [ ! -d "$BASE/hf-cache/hub" ]; then
  echo "==> 搬 /root/.cache/huggingface 到 $BASE/hf-cache"
  cp -a /root/.cache/huggingface/. "$BASE/hf-cache/" || true
fi

echo "==> 取服务文件"
curl -fsSL "$RAW/s0-chatterbox-server.py" -o "$BASE/server.py"
curl -fsSL "$RAW/s0-chatterbox-server.service" -o /etc/systemd/system/chatterbox-tts.service
chmod 0755 "$BASE/server.py"

echo "==> 权限：让 $SVC_USER 读权重、跑 venv"
chown -R "$SVC_USER" "$BASE" || true
chmod -R u+rwX,go+rX "$BASE"

echo "==> 启用并启动服务"
systemctl daemon-reload
systemctl enable chatterbox-tts.service
systemctl restart chatterbox-tts.service

echo "==> 等待模型加载（CPU 首次加载可能要几分钟）"
ready=0
for _ in $(seq 1 240); do
  if curl -fsS --max-time 3 "http://127.0.0.1:$PORT/v1/health" >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 2
done

echo "==> /v1/models"
curl -fsS "http://127.0.0.1:$PORT/v1/models" || true
echo
echo "==> /v1/audio/voices"
curl -fsS "http://127.0.0.1:$PORT/v1/audio/voices" || true
echo

if [ "$ready" = "1" ]; then
  echo "==> 合成测试（中文）"
  curl -fsS --max-time 600 -X POST "http://127.0.0.1:$PORT/v1/audio/speech" \
    -H 'Content-Type: application/json' \
    -d '{"model":"chatterbox-tts-v3","input":"你好，这是 s0 上的 Chatterbox 语音测试。","voice":"chatterbox-tts-v3"}' \
    -o "$BASE/voice-server-test.wav" && ls -l "$BASE/voice-server-test.wav" || true
else
  echo "WARN: 服务 8 分钟内没就绪，看日志：" >&2
  journalctl -u chatterbox-tts.service --no-pager --lines=40 >&2 || true
fi

echo "==> OpenBot Voice Server 地址填：http://127.0.0.1:$PORT/v1"