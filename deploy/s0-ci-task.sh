#!/usr/bin/env bash
# 在 s0 上执行的 CI 任务（由 .github/workflows/s0-ops.yml 通过 Tailscale SSH 送进来）
# 阶段 1：装 Chatterbox TTS 到大盘 /mnt/s0data/chatterbox 并自检。
set -uo pipefail

TASK_LOG=/var/log/s0-ci-task.log
mkdir -p /var/log
exec > >(tee -a "$TASK_LOG") 2>&1

echo "=== s0 CI task start $(date -Is) ==="
echo "host=$(hostname) user=$(id -un)"

# 等别处的安装跑完，避免两个 pip 同时写同一个 venv
for i in $(seq 1 80); do
  if pgrep -f "pip install" >/dev/null 2>&1 || pgrep -f "s0-chatterbox-install.sh" >/dev/null 2>&1; then
    echo "[wait] 另一个安装进程在跑（第 $i 次，30s 后再看）"
    sleep 30
  else
    echo "[wait] 没有其它安装进程在跑"
    break
  fi
done

echo "== 磁盘现状 =="
df -h / /mnt/data /mnt/s0data 2>&1
du -sh /mnt/s0data/chatterbox 2>/dev/null || true

echo "== 取安装脚本 =="
BRANCH=deploy/s0-chatterbox-x
curl -fsSL "https://raw.githubusercontent.com/ffstreet/openbot-x/${BRANCH}/deploy/s0-chatterbox-install.sh" -o /tmp/s0-chatterbox-install.sh
echo "sha256: $(sha256sum /tmp/s0-chatterbox-install.sh)"
bash -n /tmp/s0-chatterbox-install.sh && echo "syntax OK"

echo "== 跑安装 =="
bash /tmp/s0-chatterbox-install.sh --model mtl
echo "installer exit=$?"

echo "== 安装日志尾部 =="
tail -n 60 /mnt/s0data/chatterbox/chatterbox-install.log 2>/dev/null || true

echo "== 版本与导入自检 =="
/mnt/s0data/chatterbox/venv/bin/python - <<'PYEOF' 2>&1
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
ls -l /mnt/s0data/chatterbox/out/ 2>/dev/null || true
du -sh /mnt/s0data/chatterbox /mnt/s0data/chatterbox/venv /mnt/s0data/chatterbox/hf 2>/dev/null || true
df -h / /mnt/s0data 2>&1

echo "=== s0 CI task end $(date -Is) ==="