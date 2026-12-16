"""Standalone v5-live-A-2000 inference service. Bind to loopback behind SSH."""

import argparse
import asyncio
import hashlib
import json
import os
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np
import soxr
from aiohttp import WSMsgType, web

MODEL = "v5-live-A-2000"
PROTOCOL = "mimi-asr/1"
STEP = "3b95d609ce034735202c4e690c9ef18b8c1428998738e94ef7c10d3aca2cf970"
LANGS = ("zh", "en", "ja", "ko", "yue")
MAX_SECONDS = 30


def load_decoder(root):
    import torch

    os.environ.update(
        USE_HUB_KERNELS="NO", HF_HUB_OFFLINE="1", TOKENIZERS_PARALLELISM="false"
    )
    base = root / "Mimi5090/model"
    parent = root / "joint04/trials/J13-b-73/epoch2.pt"
    checkpoint = (
        root / "v5_live_run/p0_v5_j13_asr_only_out" / f"step-000000002000-{STEP}.pt"
    )
    for path, expected in (
        (checkpoint, STEP),
        (
            base / "model.safetensors",
            "fa297096a0ca09110b7d21c89a8987ed5e8bfbd377809221dd45f0da11319e30",
        ),
        (parent, "4207fc3241053d98d680fd1daeca7d2652e7d5657cc3f1850d48070155683691"),
        (
            root / "runtime_v5/runtime/jev/s04/adapter.py",
            "2f9397bfba945c68a3c120fc104b0de316891a4ad1f90f82f1888ff00c1ed858",
        ),
    ):
        with path.open("rb") as f:
            if hashlib.file_digest(f, "sha256").hexdigest() != expected:
                raise ValueError(f"unexpected v5 asset: {path.name}")
    sys.path.insert(0, str(root / "runtime_v5"))
    from runtime.jev.s04.adapter import (
        YUE_PROMPT_TOKEN_ID,
        ZH_PROMPT_TOKEN_ID,
        Residual,
    )
    from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor

    processor = AutoProcessor.from_pretrained(
        base, local_files_only=True, trust_remote_code=False
    )
    model = (
        AutoModelForSpeechSeq2Seq.from_pretrained(
            base,
            local_files_only=True,
            trust_remote_code=False,
            dtype=torch.bfloat16,
            attn_implementation="sdpa",
        )
        .eval()
        .requires_grad_(False)
        .cuda()
    )
    params = dict(model.named_parameters())
    blocks = torch.load(parent, map_location="cpu", weights_only=True)["blocks"]
    state = torch.load(checkpoint, map_location="cpu", weights_only=True)
    ident = state["identity"]
    if not ident["decouple_yue_prompt"]:
        raise ValueError("expected decoupled V5 checkpoint")
    delta = state["delta"]
    head = (
        Residual(
            model.config.decoder_config.hidden_size,
            rank=32,
            yue_rank=ident.get("yue_residual_rank", 64),
        )
        .cuda()
        .float()
        .eval()
    )
    head.load_state_dict(
        {
            k.split("asr.", 1)[1]: v
            for k, v in delta.items()
            if k.startswith(("asr.", "heads.asr."))
        },
        strict=True,
    )
    model.proj_out.register_forward_pre_hook(head.before_projection)
    model.model.decoder.embed_tokens.register_forward_hook(head.after_embed_tokens)
    with torch.no_grad():
        for name, t in blocks.items():
            params[name].copy_(t)
        # Match the original V5 evaluation: J13 first, then last two layers and output norm.
        for name, t in delta.items():
            if name.startswith("encoder."):
                _, idx, suffix = name.split(".", 2)
                prefix = (
                    "model.encoder.out_norm."
                    if idx == "2"
                    else f"model.encoder.layers.{len(model.model.encoder.layers) - 2 + int(idx)}."
                )
                if prefix + suffix in params:
                    params[prefix + suffix].copy_(t)

    @torch.inference_mode()
    def decode(wave, language):
        yue = language == "yue"
        x = processor.apply_transcription_request(
            [wave], language="zh" if yue else language, transcript_mode="verbatim"
        )
        prompt = x["decoder_input_ids"].cuda()
        if yue:
            prompt = torch.where(
                prompt == ZH_PROMPT_TOKEN_ID, YUE_PROMPT_TOKEN_ID, prompt
            )
        z = model.model.encoder(
            input_features=x["input_features"].to("cuda", torch.bfloat16),
            attention_mask=x["attention_mask"].cuda(),
        )
        ids = model.generate(
            encoder_outputs=z,
            decoder_input_ids=prompt,
            num_beams=1,
            do_sample=False,
            max_new_tokens=512,
        )
        if yue:
            ids = torch.where(ids == YUE_PROMPT_TOKEN_ID, ZH_PROMPT_TOKEN_ID, ids)
        return processor.decode(
            ids, skip_special_tokens=True, audio_chunk_index=x["audio_chunk_index"]
        )[0].strip()

    return decode


class Audio:
    def __init__(self, rate):
        if type(rate) is not int or not 8000 <= rate <= 192000:
            raise ValueError("invalid rate")
        self.rate = rate
        self.resampler = (
            soxr.ResampleStream(rate, 16000, 1, dtype="float32")
            if rate != 16000
            else None
        )
        self.count = 0
        self.wave = np.empty(MAX_SECONDS * 16000, dtype=np.float32)
        self.size = 0

    def append(self, raw, final=False):
        samples = np.frombuffer(raw, dtype="<f4").copy()
        self.count += len(samples)
        if (
            self.count > self.rate * MAX_SECONDS
            or (not final and not samples.size)
            or not np.isfinite(samples).all()
        ):
            raise ValueError("invalid PCM")
        if self.resampler:
            samples = self.resampler.resample_chunk(samples, last=final)
        self.wave[self.size : self.size + samples.size] = samples
        self.size += samples.size


async def recognize(ws, decode, pool):
    start = await ws.receive_json(timeout=5)
    if (
        not isinstance(start, dict)
        or start.get("op") != "start"
        or start.get("language") not in LANGS
        or start.get("format") != "f32le"
    ):
        raise ValueError("invalid start")
    audio = Audio(start.get("rate"))
    language = start["language"]
    ready = asyncio.Event()
    final = False
    seq = 0
    await ws.send_json(
        {"type": "ready", "model": MODEL, "protocol": PROTOCOL, "language": language}
    )

    async def send_results():
        nonlocal seq
        decoded_size = -1
        text = ""
        while True:
            await ready.wait()
            ready.clear()
            n = audio.size
            before = time.monotonic()
            # Collapse backlog to the newest prefix. Never overlap mutable decoder hooks.
            # Append-only waveform, fixed language and decoder per turn. Check
            # the post-flush sample count, including end received during decode.
            if n != decoded_size:
                wave = audio.wave[:n].copy()
                text = ""
                if n >= 1600 and np.max(np.abs(wave)) > 1e-5:
                    text = await asyncio.get_running_loop().run_in_executor(
                        pool, decode, wave, language
                    )
                decoded_size = n
            last = final
            if last and n != audio.size:
                continue
            seq += 1
            await ws.send_json(
                {
                    "type": "final" if last else "partial",
                    "seq": seq,
                    "text": text,
                    "audio_ms": round(n / 16),
                    "decode_ms": round(1000 * (time.monotonic() - before), 2),
                }
            )
            if last:
                return

    async def receive():
        nonlocal final
        threshold = 9600
        while True:
            msg = await ws.receive(timeout=10)
            if msg.type == WSMsgType.BINARY:
                audio.append(msg.data)
                if audio.size >= threshold:
                    ready.set()
                    threshold = audio.size + 6400
            elif msg.type == WSMsgType.TEXT:
                command = json.loads(msg.data)
                if command == {"op": "cancel"}:
                    return
                if command != {"op": "end"} or not audio.count:
                    raise ValueError("invalid command")
                audio.append(b"", True)
                final = True
                ready.set()
                return
            else:
                return

    reader = asyncio.create_task(receive())
    writer = asyncio.create_task(send_results())
    try:
        done, _ = await asyncio.wait(
            (reader, writer), return_when=asyncio.FIRST_COMPLETED
        )
        for task in done:
            task.result()
        if final:
            await writer
    finally:
        for task in (reader, writer):
            task.cancel()
        await asyncio.gather(reader, writer, return_exceptions=True)


def application(decode):
    app = web.Application()
    pool = ThreadPoolExecutor(1, thread_name_prefix="v5")
    active = False

    async def health(req):
        return web.json_response(
            {
                "model": MODEL,
                "protocol": PROTOCOL,
                "busy": active,
                "max_seconds": MAX_SECONDS,
                "languages": LANGS,
                "mode": "prefix_redecode",
            }
        )

    async def stream(req):
        nonlocal active
        if req.headers.get("Origin"):
            raise web.HTTPForbidden()
        if active:
            raise web.HTTPServiceUnavailable(text="busy")
        active = True
        ws = web.WebSocketResponse(max_msg_size=65536, compress=False)
        try:
            await ws.prepare(req)
            try:
                async with asyncio.timeout(60):
                    await recognize(ws, decode, pool)
            except (ValueError, TypeError, TimeoutError):
                await ws.close(code=1008, message=b"invalid audio, command or timeout")
            except ConnectionError:
                pass
            except Exception as exc:  # noqa: BLE001 - never send private transcripts or stack traces
                print("decoder failure", type(exc).__name__, flush=True)
                await ws.close(code=1011, message=b"decoder unavailable")
        finally:
            active = False
        return ws

    async def cleanup(app):
        pool.shutdown(wait=True, cancel_futures=True)

    app.on_cleanup.append(cleanup)
    app.router.add_get("/health", health)
    app.router.add_get("/v1/asr", stream)
    return app


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--port", type=int, default=18766)
    args = parser.parse_args()
    web.run_app(
        application(load_decoder(args.root.resolve())),
        host="127.0.0.1",
        port=args.port,
        access_log=None,
    )
