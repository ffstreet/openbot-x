#!/usr/bin/env bash
# 在 s0 上安装 Chatterbox TTS（纯 CPU 推理）
# 用法: bash s0-chatterbox-install.sh [--model mtl|nano|turbo] [--base DIR]
#
# 2026-12-09 实测修正的四个点:
#  1) 落点: 默认 /mnt/s0data/chatterbox（374G 空）。旧版按「第一个可写目录」挑，
#     openbot 用户不可写 /mnt/s0data → 掉回根分区 /var/lib/openbot（/ 只剩 9G），会撑爆。
#  2) 镜像探测必须用 HEAD: GET tuna 的 simple/ 整页约 49MB，12s 必超时 → 误回落 pypi.org。
#  3) torch 轮子走 aliyun(mirrors.aliyun.com/pytorch-wheels/cpu): tuna 同路径 404，
#     download.pytorch.org 实测只有 6MB/min。
#  4) 装 master 版 chatterbox 时用约束文件钉住 torch==2.6.0+cpu,
#     否则 pip 会从 PyPI 换掉 CPU 轮子、拖进 CUDA 依赖。
# 另外: master 版额外依赖 dicta-onnx（上游 pyproject 漏声明）；s0 的 GTX 750 Ti 是
# Kepler(sm_37)，CUDA 12 已不支持 → 只能 CPU 推理。
set -uo pipefail

MODEL="${MODEL:-mtl}"
BASE="${BASE_DIR:-}"
RUN_AS="${SUDO_USER:-$(id -un)}"
OWNER="${CHATTERBOX_OWNER:-}"

while [ $# -gt 0 ]; do
  case "$1" in
    --model) MODEL="${2:-}"; shift 2 ;;
    --base)  BASE="${2:-}"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

# ---------- 落点 ----------
if [ -z "$BASE" ]; then
  for d in /mnt/s0data /mnt/data /mnt/ml; do
    if [ -d "$d" ]; then BASE="${d%/}/chatterbox"; break; fi
  done
fi
BASE="${BASE%/}"
[ -n "$BASE" ] || { echo "找不到大盘落点，请用 --base 指定" >&2; exit 1; }

if [ -z "$OWNER" ]; then
  if id openbot >/dev/null 2>&1; then OWNER="openbot"; else OWNER="$(id -un)"; fi
fi

HF_HOME="${HF_HOME:-$BASE/hf}"
VENV="${BASE}/venv"
LOG="${BASE}/chatterbox-install.log"

mkdir -p "$BASE" "$HF_HOME" 2>/dev/null || true
if [ "$(id -u)" = "0" ]; then
  chown -R "$OWNER":"$OWNER" "$BASE" 2>/dev/null || true
fi
if [ "$(id -u)" != "0" ] && [ ! -w "$BASE" ]; then
  echo "落点 $BASE 不可写（当前 $(id -un)）。请用 root 运行，或 --base 指定可写目录。" >&2
  exit 1
fi

log()  { echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }
logf() { echo "[$(date '+%F %T')] $*" >>"$LOG"; }

log "=== Chatterbox TTS 安装开始 (model=$MODEL) ==="
log "host=$(hostname) user=$(id -un) python=$(python3 -V 2>&1)"
log "BASE=$BASE  HF_HOME=$HF_HOME  OWNER=$OWNER"
AVAIL_G=$(df -BG --output=avail "$BASE" 2>/dev/null | tail -1 | tr -dc '0-9')
log "落点可用空间: ${AVAIL_G}G"
if [ "${AVAIL_G:-0}" -lt 7 ]; then
  log "空间不足 7G，终止（venv 约 1.9G + 权重约 3.0G）"
  exit 1
fi

# ---------- 系统依赖 ----------
if [ "$(id -u)" = "0" ]; then
  if ! command -v git >/dev/null 2>&1 || ! python3 -m venv --help >/dev/null 2>&1; then
    log "安装系统依赖 git / python3-venv ..."
    apt-get update >/dev/null 2>&1 && apt-get install -y git python3-venv curl >/dev/null 2>&1
  fi
fi
command -v git >/dev/null 2>&1 || { log "缺 git（master 版必须从 GitHub 装）"; exit 1; }

# ---------- venv ----------
if [ ! -x "$VENV/bin/python" ]; then
  log "创建 venv: $VENV"
  python3 -m venv "$VENV" >>"$LOG" 2>&1 || { log "venv 创建失败"; tail -20 "$LOG"; exit 1; }
fi
PY="$VENV/bin/python"
log "venv python: $($PY -V 2>&1)"

PIP_ARGS=(--disable-pip-version-check --no-input --no-cache-dir)

# ---------- 镜像探测（HEAD，别 GET 整页）----------
probe() { curl -sS -m 8 -I -o /dev/null -w '%{http_code}' "$1" 2>/dev/null || echo 000; }
pick() {
  local path="$1"; shift
  for root in "$@"; do
    code=$(probe "${root%/}${path}")
    logf "probe ${root%/}${path} -> $code"
    if [ "$code" = "200" ]; then echo "$root"; return 0; fi
  done
  return 1
}

PIP_INDEX=$(pick "/torch/" \
  "https://mirrors.tuna.tsinghua.edu.cn/simple/" \
  "https://mirrors.aliyun.com/pypi/simple/" \
  "https://pypi.org/simple/") || PIP_INDEX="https://pypi.org/simple/"

TORCH_INDEX=$(pick "/torch/" \
  "https://mirrors.aliyun.com/pytorch-wheels/cpu/" \
  "https://mirrors.tuna.tsinghua.edu.cn/pytorch-wheels/cpu/" \
  "https://download.pytorch.org/whl/cpu/") || TORCH_INDEX="https://download.pytorch.org/whl/cpu/"

log "pip index: $PIP_INDEX"
log "torch index: $TORCH_INDEX"

CONSTRAINTS="${BASE}/constraints.txt"
printf 'torch==2.6.0+cpu\ntorchaudio==2.6.0+cpu\n' > "$CONSTRAINTS"

install_torch() {
  "$PY" -m pip install "${PIP_ARGS[@]}" -c "$CONSTRAINTS" \
    --index-url "$1" --extra-index-url "$PIP_INDEX" \
    torch==2.6.0 torchaudio==2.6.0
}

log "安装 torch/torchaudio (CPU wheels) ..."
if ! install_torch "$TORCH_INDEX" >>"$LOG" 2>&1; then
  log "torch 从 $TORCH_INDEX 安装失败，回退 download.pytorch.org"
  if ! install_torch "https://download.pytorch.org/whl/cpu/" >>"$LOG" 2>&1; then
    log "torch 安装失败"
    tail -40 "$LOG"
    exit 1
  fi
fi
log "torch 安装完成: $("$PY" -c 'import torch;print(torch.__version__)' 2>&1)"

# ---------- chatterbox master + dicta-onnx ----------
GIT_URL="git+https://github.com/resemble-ai/chatterbox.git@master"
GIT_MIRROR="git+https://ghproxy.net/https://github.com/resemble-ai/chatterbox.git@master"

install_chatterbox() {
  "$PY" -m pip install "${PIP_ARGS[@]}" -c "$CONSTRAINTS" \
    --index-url "$PIP_INDEX" --extra-index-url "$TORCH_INDEX" "$1"
}

log "安装 chatterbox (GitHub master) ..."
if ! install_chatterbox "$GIT_URL" >>"$LOG" 2>&1; then
  log "直连 GitHub 失败，改用 ghproxy"
  if ! install_chatterbox "$GIT_MIRROR" >>"$LOG" 2>&1; then
    log "chatterbox 安装失败"
    tail -40 "$LOG"
    exit 1
  fi
fi
if ! "$PY" -m pip install "${PIP_ARGS[@]}" --index-url "$PIP_INDEX" dicta-onnx >>"$LOG" 2>&1; then
  log "dicta-onnx 安装失败（上游 pyproject 漏声明）"
  tail -20 "$LOG"
fi
log "chatterbox 安装完成"

# ---------- 导入校验（容错: 真实模块名以包内为准）----------
log "导入校验 ..."
"$PY" - <<'PYEOF' 2>&1 | tee -a "$LOG"
import importlib, inspect, pkgutil
import torch, torchaudio, numpy
print("torch", torch.__version__, "cuda_avail", torch.cuda.is_available())
print("torchaudio", torchaudio.__version__, "numpy", numpy.__version__)
mods = []
try:
    import chatterbox as pkg
    mods = [m.name for m in pkgutil.iter_modules(pkg.__path__)]
    print("chatterbox modules:", mods)
except Exception as exc:
    print("chatterbox import failed:", repr(exc))
for name in mods:
    try:
        mod = importlib.import_module("chatterbox." + name)
    except Exception as exc:
        print("  import", name, "failed:", repr(exc))
        continue
    for cls in ("ChatterboxMultilingualTTS", "ChatterboxTurboTTS"):
        k = getattr(mod, cls, None)
        if k is not None:
            try:
                sig = str(inspect.signature(k.from_pretrained))
            except Exception:
                sig = "?"
            print("  found chatterbox.%s.%s from_pretrained%s" % (name, cls, sig))
PYEOF

export HF_HOME="$HF_HOME"
export HF_ENDPOINT="${HF_ENDPOINT:-https://hf-mirror.com}"
if [ "$(curl -sS -m 10 -I -o /dev/null -w '%{http_code}' "$HF_ENDPOINT" 2>/dev/null)" != "200" ]; then
  export HF_ENDPOINT="https://huggingface.co"
fi
log "HF_ENDPOINT=$HF_ENDPOINT"

# ---------- 合成验证 ----------
cat > "${BASE}/smoke_test.py" <<'PYEOF'
import importlib, json, os, sys, time
import torch, torchaudio as ta

CANDIDATES = [
    ("chatterbox.multilingual", "ChatterboxMultilingualTTS"),
    ("chatterbox.mtl_tts", "ChatterboxMultilingualTTS"),
    ("chatterbox.tts_multilingual", "ChatterboxMultilingualTTS"),
    ("chatterbox.tts_turbo", "ChatterboxTurboTTS"),
    ("chatterbox.tts", "ChatterboxTurboTTS"),
]


def resolve():
    for mod, cls in CANDIDATES:
        try:
            m = importlib.import_module(mod)
        except Exception:
            continue
        k = getattr(m, cls, None)
        if k is not None and hasattr(k, "from_pretrained"):
            return mod, cls, k
    return None, None, None


mode = sys.argv[1] if len(sys.argv) > 1 else "mtl"
base = os.path.dirname(os.path.abspath(__file__))
os.makedirs(os.path.join(base, "out"), exist_ok=True)
rep = {"mode": mode, "device": "cpu", "torch": torch.__version__}

mod, cls, klass = resolve()
if klass is None:
    print("REPORT_JSON " + json.dumps({"error": "no chatterbox class found",
                                       "candidates": CANDIDATES}, ensure_ascii=False))
    raise SystemExit(2)
rep["class"] = mod + "." + cls

t0 = time.time()
kwargs = {"device": "cpu"}
if mode == "mtl" and "Multilingual" in cls:
    kwargs["t3_model"] = "v3"
if mode == "nano":
    kwargs["nano"] = True
try:
    obj = klass.from_pretrained(**kwargs)
except TypeError:
    obj = klass.from_pretrained(device="cpu")
rep["load_seconds"] = round(time.time() - t0, 1)

if mode == "mtl":
    text = "你好，这是在 s0 上第一次跑 Chatterbox 多语言模型。"
else:
    text = "Hello from Chatterbox running on s0. This is a CPU synthesis test."

t1 = time.time()
try:
    wav = obj.generate(text, language_id="zh") if mode == "mtl" else obj.generate(text)
except TypeError:
    wav = obj.generate(text)
gen = time.time() - t1

sr = getattr(obj, "sr", None) or getattr(obj, "sampling_rate", None) or 24000
path = os.path.join(base, "out", "test-%s.wav" % mode)
ta.save(path, wav, sr)
dur = len(wav) / float(sr)
rep.update({"text": text, "wav": path, "sr": sr, "audio_seconds": round(dur, 2),
            "gen_seconds": round(gen, 1),
            "realtime_factor": round(dur / gen, 3) if gen > 0 else None,
            "size_bytes": os.path.getsize(path)})
print("REPORT_JSON " + json.dumps(rep, ensure_ascii=False))
PYEOF

log "下载模型并合成（master 版 V3 权重约 3.0G，nano 约 3.0G，turbo 约 4.0G）..."
HF_ENDPOINT="$HF_ENDPOINT" "$PY" "${BASE}/smoke_test.py" "$MODEL" 2>&1 | tail -40 | tee -a "$LOG"

log "=== 安装结束 ==="
df -h "$BASE" 2>&1 | tee -a "$LOG"
du -sh "$BASE" "$VENV" "$HF_HOME" 2>/dev/null | tee -a "$LOG"