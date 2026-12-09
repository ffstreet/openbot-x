#!/usr/bin/env python3
"""Chatterbox TTS on s0, exposed as an OpenAI-compatible speech endpoint for OpenBot.

OpenBot's Voice Server (packages/contracts/src/voice-server.ts) talks to any
OpenAI-compatible server:

    GET  {base}/models        -> {"data":[{"id":"...","task":"text-to-speech"}]}
    GET  {base}/audio/voices  -> {"voices":[...]} | [{"id":"..."}] | {"data":[...]}
    POST {base}/audio/speech  -> {"model","input","voice"} -> audio/wav

Its model classifier (/tts|kokoro|piper|...|chatterbox|.../i) treats a model id
containing "chatterbox" as text-to-speech, so the ids below are picked up as
speak models. The reply is decoded as WAV (packages/contracts/src/ipc-voice.ts
expects 16 kHz / mono / 16-bit), so we resample and encode accordingly.

Base URL for OpenBot: http://127.0.0.1:8010/v1
"""

import argparse
import importlib
import io
import json
import logging
import os
import pkgutil
import threading
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOG = logging.getLogger("chatterbox-tts")

MODEL_IDS = ["chatterbox-tts", "chatterbox-tts-v3"]
TARGET_SR = 16000
DEFAULT_LANGUAGE = "zh"   # multilingual 模型的默认语言

_model = None
_model_lock = threading.Lock()


def _candidate_classes():
    """Known entry points first, then a scan of the chatterbox package."""
    known = [
        ("chatterbox.multilingual", "ChatterboxMultilingualTTS"),
        ("chatterbox.mtl_tts", "ChatterboxMultilingualTTS"),
        ("chatterbox.tts_turbo", "ChatterboxTurboTTS"),
    ]
    seen = []
    for mod, cls in known:
        seen.append((mod, cls))
    try:
        import chatterbox as pkg

        for info in pkgutil.iter_modules(getattr(pkg, "__path__", [])):
            mod = "chatterbox." + info.name
            for cls in ("ChatterboxMultilingualTTS", "ChatterboxTurboTTS"):
                if (mod, cls) not in seen:
                    seen.append((mod, cls))
    except Exception as exc:  # pragma: no cover - best effort scan
        LOG.warning("chatterbox package scan failed: %r", exc)
    return seen


def _load_model():
    """Load Chatterbox once; multilingual (Chinese) is preferred over English turbo."""
    global _model
    if _model is not None:
        return _model
    with _model_lock:
        if _model is not None:
            return _model
        attempts = []
        last = None
        for mod, cls in _candidate_classes():
            try:
                module = importlib.import_module(mod)
            except Exception as exc:
                attempts.append("%s import: %r" % (mod, exc))
                continue
            klass = getattr(module, cls, None)
            if klass is None or not hasattr(klass, "from_pretrained"):
                attempts.append("%s.%s missing" % (mod, cls))
                continue
            for kwargs in ({"t3_model": "v3"}, {}):
                try:
                    obj = klass.from_pretrained(device="cpu", **kwargs)
                except Exception as exc:
                    attempts.append("%s.%s.from_pretrained(%s): %r" % (mod, cls, kwargs, exc))
                    last = exc
                    continue
                LOG.info("loaded %s.%s kwargs=%s", mod, cls, kwargs)
                _model = (obj, mod, cls)
                return _model
        raise RuntimeError("no chatterbox model could be loaded: " + " | ".join(attempts)) from last


def _synthesize(text, voice=None, language=None):
    obj, mod, cls = _load_model()
    kwargs = {}
    if voice and os.path.isfile(voice):
        # voice cloning: a path to a reference wav
        kwargs["audio_prompt"] = voice
    # 多语言模型必须显式给 language_id，否则中文会按别的语言念
    if "Multilingual" in cls:
        try:
            import inspect
            supports_lang = "language_id" in inspect.signature(obj.generate).parameters
        except Exception:
            supports_lang = True
        if supports_lang:
            kwargs["language_id"] = language or DEFAULT_LANGUAGE
    try:
        wav = obj.generate(text, **kwargs)
    except TypeError:
        kwargs.pop("language_id", None)
        wav = obj.generate(text, **kwargs)
    sr = getattr(obj, "sr", None) or getattr(obj, "sampling_rate", None) or 24000
    return wav, int(sr)


def _to_wav_bytes(wav, sr):
    """Chatterbox tensor -> 16-bit PCM mono WAV at 16 kHz."""
    import numpy as np
    import torch

    if isinstance(wav, torch.Tensor):
        data = wav.detach().to("cpu").float()
    else:
        data = torch.as_tensor(wav, dtype=torch.float32)
    if data.dim() == 2:
        data = data[0] if data.shape[0] <= 8 else data.mean(dim=0)
    if data.dim() > 1:
        data = data.reshape(-1)
    if sr != TARGET_SR and data.numel() > 0:
        try:
            import torchaudio

            data = torchaudio.functional.resample(data, sr, TARGET_SR)
        except Exception as exc:
            LOG.warning("torchaudio resample failed (%r), using linear interpolation", exc)
            n = int(round(data.numel() * TARGET_SR / float(sr)))
            data = torch.nn.functional.interpolate(
                data[None, None], size=n, mode="linear"
            )[0, 0]
    pcm = (data.clamp(-1.0, 1.0) * 32767.0).to(torch.int16).numpy()
    buf = io.BytesIO()
    with wave.open(buf, "wb") as handle:
        handle.setnchannels(1)
        handle.setsampwidth(2)
        handle.setframerate(TARGET_SR)
        handle.writeframes(pcm.tobytes())
    return buf.getvalue()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "chatterbox-tts/1.0"

    def _json(self, payload, status=200):
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = self.path.split("?")[0].rstrip("/")
        if path in ("/v1/models", "/models"):
            self._json(
                {
                    "object": "list",
                    "data": [
                        {
                            "id": mid,
                            "object": "model",
                            "task": "text-to-speech",
                            "owned_by": "chatterbox",
                        }
                        for mid in MODEL_IDS
                    ],
                }
            )
        elif path in (
            "/v1/audio/voices",
            "/audio/voices",
            "/v1/audio/speech/voices",
            "/audio/speech/voices",
        ):
            self._json(
                {
                    "voices": MODEL_IDS,
                    "data": [{"id": mid, "object": "voice"} for mid in MODEL_IDS],
                }
            )
        elif path in ("/v1/health", "/health"):
            self._json(
                {
                    "ok": True,
                    "model_loaded": _model is not None,
                    "device": "cpu",
                    "sample_rate": TARGET_SR,
                }
            )
        else:
            self._json({"error": {"message": "not found", "type": "invalid_request_error"}}, 404)

    def do_POST(self):
        path = self.path.split("?")[0].rstrip("/")
        if path not in ("/v1/audio/speech", "/audio/speech"):
            self._json({"error": {"message": "not found", "type": "invalid_request_error"}}, 404)
            return
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b"{}"
        try:
            payload = json.loads(raw.decode("utf-8") or "{}")
        except Exception:
            payload = {}
        if not isinstance(payload, dict):
            payload = {}
        text = str(payload.get("input") or payload.get("text") or "").strip()
        if not text:
            self._json(
                {"error": {"message": "input is required", "type": "invalid_request_error"}},
                400,
            )
            return
        voice = payload.get("voice")
        try:
            wav, sr = _synthesize(
                text,
                voice if isinstance(voice, str) else None,
                payload.get("language_id") or payload.get("language"),
            )
            data = _to_wav_bytes(wav, sr)
        except Exception as exc:
            LOG.exception("synthesis failed")
            self._json({"error": {"message": str(exc), "type": "server_error"}}, 500)
            return
        self.send_response(200)
        self.send_header("Content-Type", "audio/wav")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, fmt, *args):
        LOG.info("%s %s", self.address_string(), fmt % args)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8010)
    parser.add_argument("--preload", action="store_true")
    args = parser.parse_args()
    logging.basicConfig(
        level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s"
    )
    if args.preload:
        try:
            _load_model()
        except Exception:
            LOG.exception("preload failed, the service will retry on the first request")
    server = ThreadingHTTPServer((args.host, args.port), Handler)
    LOG.info("chatterbox-tts listening on %s:%d", args.host, args.port)
    server.serve_forever()


if __name__ == "__main__":
    main()