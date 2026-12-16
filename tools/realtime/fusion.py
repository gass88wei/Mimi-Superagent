"""VIP5 streaming CTC. Input Float32 mono PCM, output cumulative hypotheses."""

import hashlib
import json
import re
import tomllib
from pathlib import Path

import numpy as np


class VIP5Model:
    def __init__(self, config: Path, assets: Path, checkpoint: Path, device: str):
        import torch
        from vip5.model import VIP5

        raw = config.read_bytes()
        kwargs = tomllib.loads(raw.decode())["model"]
        kwargs.pop("streaming_probability", None)
        # The trusted local VIP5 training snapshot contains optimizer and NumPy RNG state.
        state = torch.load(checkpoint, map_location="cpu", weights_only=False)
        identity = state["identity"]
        if identity["config_sha256"] != hashlib.sha256(raw).hexdigest() or identity[
            "model"
        ] != json.loads((assets / "vip5-upstream.json").read_text()):
            raise ValueError("VIP5 model/config mismatch")
        model, proc = VIP5.load(
            assets,
            torch.device(device),
            torch.bfloat16 if device.startswith("cuda") else torch.float32,
            **kwargs,
        )
        params = {n: p for n, p in model.named_parameters() if p.requires_grad}
        if params.keys() != state["parameters"].keys():
            raise ValueError("VIP5 checkpoint parameter mismatch")
        with torch.no_grad():
            for n, tensor in state["parameters"].items():
                if params[n].shape != tensor.shape:
                    raise ValueError("VIP5 shape mismatch")
                params[n].copy_(tensor)
        self.model = model.eval()
        self.proc = proc
        self.step = state["step"]

    def start(self):
        from vip5.stream import EncoderState, GreedyCTC, WaveState

        return Utterance(
            WaveState(self.model.frontend),
            EncoderState(self.model),
            GreedyCTC(self.model.blank),
            self.proc.tokenizer,
            self.proc.feature_extractor.sampling_rate,
        )


class Utterance:
    def __init__(self, wave, encoder, decoder, tokenizer, rate):
        self.wave, self.encoder, self.decoder, self.tokenizer = (
            wave,
            encoder,
            decoder,
            tokenizer,
        )
        self.rate = rate
        self.source = None
        self.resampler = None
        self.samples = 0
        self.text = ""

    def push(self, data, rate, final=False):
        if not 8000 <= rate <= 192000 or self.source not in (None, rate):
            raise ValueError("unexpected PCM rate")
        if self.source is None and rate != self.rate:
            import soxr

            self.resampler = soxr.ResampleStream(rate, self.rate, 1, dtype="float32")
        self.source = rate
        samples = np.frombuffer(data, dtype="<f4").copy()
        self.samples += len(samples)
        if self.samples > rate * 30 or not np.isfinite(samples).all():
            raise ValueError("invalid or overlong utterance")
        if self.resampler:
            samples = self.resampler.resample_chunk(samples, last=final)
        chunks = self.wave.push(samples, final=final)
        for i, chunk in enumerate(chunks):
            _, logits, _ = self.encoder.push(
                chunk, final=final and i == len(chunks) - 1
            )
            ids = self.decoder.push(logits)
            self.text = self.tokenizer.decode(ids, skip_special_tokens=True).strip()
        return self.text


_CLICK_SCRIPT = str.maketrans("點擊藍紅綠黃圓", "点击蓝红绿黄圆")
_SINGLE_CLICK = re.compile(r"点击([蓝红绿黄])色(圆点?|方块)")


def click_intent(text):
    """Only complete, unmodified single-target clicks can warm a decision."""
    match = _SINGLE_CLICK.fullmatch(text.strip().translate(_CLICK_SCRIPT))
    if match:
        return match[1], match[2].removesuffix("点")
    return None


def stop_requested(text):
    return any(
        word in text.lower()
        for word in (
            "停一下",
            "停下",
            "停止",
            "别点",
            "别发",
            "別發",
            "別點",
            "等等",
            "取消",
            "stop",
            "cancel",
        )
    )
