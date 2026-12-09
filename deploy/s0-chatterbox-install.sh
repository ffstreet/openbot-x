#!/usr/bin/env bash
# 在 s0 上安装 Chatterbox TTS（纯 CPU 推理；不需要 root / 不需要 apt）
# 用法: bash s0-chatterbox-install.sh [--model mtl|nano|turbo] [--base DIR]
#
# 说明:
#  - PyPI 上的 chatterbox-tts 0.1.7 是 2026-03 版，没有 nano、也没有多语言 V3；
#    中文必须用 GitHub master 版。
#  - master 版额外依赖 dicta-onnx（上游 pyproject 漏声明），必须显式装。
#  - s0 的 NVIDIA GTX 750 Ti 是 Kepler(sm_37)，CUDA 12 已不支持 → 只能 CPU 推理。
set -uo pipefail

MODEL="mtl"
BASE=""
LOG=""

while [ $# -gt 0 ]; do
  case "$1" in
    --model) MODEL="${2:-}"; shift 2 ;;
    --base)  BASE="${2:-}"; shift 2 ;;
    *) echo "unknown arg: $1"; exit 2 ;;
  esac
done

# ---------- 选落点：优先大盘，其次 /var/lib/openbot ----------
if [ -z "$BASE" ]; then
  for d in /mnt/s0data /mnt/data /mnt/ml /var/lib/openbot; do
    if [ -d "$d" ] && [ -w "$d" ]; then BASE="${d%/}/chatterbox"; break; fi
  done
fi
[ -n "$BASE" ] || { echo "找不到可写目录，请用 --base 指定"; exit 1; }

HF_HOME="${BASE}/hf"
VENV="${BASE}/venv"
LOG="${BASE}/chatterbox-install.log"
mkdir -p "$BASE" "$HF_HOME" || { echo "创建 $BASE 失败"; exit 1; }

log() { echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }

log "=== Chatterbox TTS 安装开始 (model=$MODEL) ==="
log "host=$(hostname) user=$(id -un) python=$(python3 -V 2>&1)"
log "BASE=$BASE  HF_HOME=$HF_HOME"
AVAIL_G=$(df -BG --output=avail "$BASE" 2>/dev/null | tail -1 | tr -dc '0-9')
log "落点可用空间: ${AVAIL_G}G"
if [ "${AVAIL_G}" -lt 7 ]; then
  log "空间不足 7G，终止（venv 约 1.9G + 权重约 3.0G）"
  exit 1
fi

# ---------- venv ----------
if [ ! -x "$VENV/bin/python" ]; then
  log "创建 venv: $VENV"
  python3 -m venv "$VENV" >>"$LOG" 2>&1 || { log "venv 创建失败"; exit 1; }
fi
PY="$VENV/bin/python"
log "venv python: $($PY -V 2>&1)"

PIP_ARGS=(--disable-pip-version-check --no-input --no-cache-dir)

# ---------- 索引：国内镜像优先，torch 走 CPU 源 ----------
PIP_INDEX="https://pypi.org/simple/"
for cand in "https://pypi.tuna.tsinghua.edu.cn/simple/" "https://mirrors.aliyun.com/pypi/simple/"; do
  curl -sS -m 12 -o /dev/null "$cand" 2>/dev/null && { PIP_INDEX="$cand"; break; }
done
TORCH_INDEX="https://download.pytorch.org/whl/cpu/"
if ! curl -sS -m 12 -o /dev/null "$TORCH_INDEX" 2>/dev/null; then
  for cand in "https://mirrors.tuna.tsinghua.edu.cn/pytorch-wheels/cpu/" "https://mirrors.aliyun.com/pytorch-wheels/cpu/"; do
    curl -sS -m 12 -o /dev/null "$cand" 2>/dev/null && { TORCH_INDEX="$cand"; break; }
  done
fi
log "pip index: $PIP_INDEX"
log "torch index: $TORCH_INDEX"

log "安装 torch/torchaudio (CPU wheels) ..."
if ! "$PY" -m pip install "${PIP_ARGS[@]}" --index-url "$TORCH_INDEX" torch==2.6.0 torchaudio==2.6.0 >"$LOG" 2>&1; then
  log "torch 安装失败"; tail -30 "$LOG"; exit 1
fi
log "torch 安装完成"

# ---------- master 版（含 nano / 多语言 V3）+ dicta-onnx ----------
log "安装 chatterbox (GitHub master) + dicta-onnx ..."
if ! "$PY" -m pip install "${PIP_ARGS[@]}" --index-url "$PIP_INDEX" --extra-index-url "$TORCH_INDEX" \
      "git+https://github.com/resemble-ai/chatterbox.git@master" "dicta-onnx==1.0.9" >"$LOG" 2>&1; then
  log "chatterbox 安装失败"; tail -40 "$LOG"; exit 1
fi
log "chatterbox 安装完成"

log "导入校验 ..."
"$PY" - <<'PYEOF' 2>&1 | tee -a "$LOG"
import inspect, torch, torchaudio, transformers, numpy, librosa
print("torch", torch.__version__, "cuda_avail", torch.cuda.is_available())
print("torchaudio", torchaudio.__version__, "transformers", transformers.__version__)
print("numpy", numpy.__version__, "librosa", librosa.__version__)
from chatterbox.tts_turbo import ChatterboxTurboTTS
from chatterbox.mtl_tts import ChatterboxMultilingualTTS
print("turbo sig:", inspect.signature(ChatterboxTurboTTS.from_pretrained))
print("mtl   sig:", inspect.signature(ChatterboxMultilingualTTS.from_pretrained))
print("chatterbox import OK")
PYEOF

export HF_HOME="$HF_HOME"
export HF_ENDPOINT="${HF_ENDPOINT:-https://hf-mirror.com}"
curl -sS -m 12 -o /dev/null "$HF_ENDPOINT" 2>/dev/null || export HF_ENDPOINT="https://huggingface.co"
log "HF_ENDPOINT=$HF_ENDPOINT"

# ---------- 合成验证 ----------
cat > "${BASE}/smoke_test.py" <<'PYEOF'
import os, sys, time, json
import torch, torchaudio as ta
from chatterbox.tts_turbo import ChatterboxTurboTTS
from chatterbox.mtl_tts import ChatterboxMultilingualTTS

mode = sys.argv[1] if len(sys.argv) > 1 else "mtl"
base = os.path.dirname(os.path.abspath(__file__))
os.makedirs(os.path.join(base, "out"), exist_ok=True)
rep = {"mode": mode, "device": "cpu", "torch": torch.__version__, "cpu_count": os.cpu_count()}

t0 = time.time()
if mode == "mtl":
    m = ChatterboxMultilingualTTS.from_pretrained(device="cpu", t3_model="v3")
    rep["load_seconds"] = round(time.time() - t0, 1)
    text = "你好，这是在 s0 上第一次跑 Chatterbox 多语言模型。"
    t1 = time.time(); wav = m.generate(text, language_id="zh"); gen = time.time() - t1
    sr = m.sr; path = os.path.join(base, "out", "test-mtl-zh.wav")
elif mode == "nano":
    m = ChatterboxTurboTTS.from_pretrained(device="cpu", nano=True)
    rep["load_seconds"] = round(time.time() - t0, 1)
    text = "Hello from Chatterbox running on s0. This is a CPU synthesis test."
    t1 = time.time(); wav = m.generate(text); gen = time.time() - t1
    sr = m.sr; path = os.path.join(base, "out", "test-nano.wav")
else:
    m = ChatterboxTurboTTS.from_pretrained(device="cpu")
    rep["load_seconds"] = round(time.time() - t0, 1)
    text = "Hello from Chatterbox Turbo running on s0."
    t1 = time.time(); wav = m.generate(text); gen = time.time() - t1
    sr = m.sr; path = os.path.join(base, "out", "test-turbo.wav")

ta.save(path, wav, sr)
dur = len(wav) / float(sr)
rep.update({"text": text, "wav": path, "sr": sr, "audio_seconds": round(dur, 2),
            "gen_seconds": round(gen, 1),
            "realtime_factor": round(dur / gen, 3) if gen > 0 else None,
            "size_bytes": os.path.getsize(path)})
print("REPORT_JSON " + json.dumps(rep, ensure_ascii=False))
PYEOF

log "下载模型并合成（master 版 V3 权重约 3.0G，nano 约 3.0G，turbo 约 4.0G）..."
HF_ENDPOINT="$HF_ENDPOINT" "$PY" "${BASE}/smoke_test.py" "$MODEL" 2>&1 | tail -30 | tee -a "$LOG"

log "=== 安装结束 ==="
df -h "$BASE" 2>&1 | tee -a "$LOG"
du -sh "$BASE" "$VENV" "$HF_HOME" 2>/dev/null | tee -a "$LOG"