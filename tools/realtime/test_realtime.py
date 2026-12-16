import asyncio
import json
import unittest
from types import SimpleNamespace
from unittest.mock import Mock

import httpx
import numpy as np
from aiohttp.test_utils import TestClient, TestServer

from .__main__ import application
from .desktop import Desktop, MacWindow, Practice
from .dispatch import DeepSeek, Demo, parse
from .fusion import Utterance
from .session import Session


class Contracts(unittest.TestCase):
    def test_invalid_actions(self):
        for raw in [
            '{"op":"click","x":true,"y":2}',
            '{"op":"click","x":640,"y":0}',
            '{"op":"stop","op":"done"}',
            '{"op":"type","text":"a\\n"}',
            '{"op":"press"}',
            '{"op":"scroll","dy":0}',
            '{"op":"done"}{"op":"stop"}',
            "[]",
        ]:
            with self.assertRaises((ValueError, TypeError)):
                parse(raw, (640, 360))

    def test_native_binding_and_dedup(self):
        import base64
        import hashlib

        shot = Practice()("screenshot", {})["data_base64"]
        window = MacWindow(99, 23)
        binding = {"pid": 99, "window_id": 23}
        digest = hashlib.sha256(base64.b64decode(shot)).hexdigest()
        cap = {"ok": True, "binding": binding, "screenshot_sha256": digest}
        try:
            window.runtime.execute = Mock(
                side_effect=[
                    dict(cap, png_b64=shot),
                    dict(cap, screen_unchanged=True),
                    dict(cap, binding={"pid": 99, "window_id": 24}),
                ]
            )
            desktop = Desktop(window)
            self.assertEqual(desktop.capture(), desktop.capture())
            with self.assertRaises(RuntimeError):
                desktop.capture()
        finally:
            window.close()

    def test_real_vip5_states_with_tiny_encoder(self):
        try:
            import torch
            from vip5.frontend import Frontend
            from vip5.stream import EncoderState, GreedyCTC, WaveState
        except ModuleNotFoundError as exc:
            self.skipTest(str(exc))
        f = Frontend(
            SimpleNamespace(
                hop_length=160,
                n_fft=512,
                win_length=400,
                preemphasis=0.97,
                mel_filters=torch.rand(5, 257),
            ),
            8,
        )

        # Real waveform/encoder/chunk logic; no trained speech weights.
        class Sub(torch.nn.Module):
            def __init__(self):
                super().__init__()
                self.linear = torch.nn.Linear(5, 5)

            def forward(self, x, mask):
                return self.linear(x)

        enc = SimpleNamespace(
            layers=[
                SimpleNamespace(
                    feed_forward1=lambda h: h,
                    norm_feed_forward1=lambda h: h,
                    norm_self_att=lambda h: h,
                    self_attn=SimpleNamespace(
                        q_proj=lambda h: h,
                        k_proj=lambda h: h,
                        v_proj=lambda h: h,
                        head_dim=5,
                        q_norm=lambda h: h,
                        k_norm=lambda h: h,
                        o_proj=lambda h: h,
                        num_key_value_groups=1,
                        scaling=0.5,
                    ),
                    conv=SimpleNamespace(
                        pointwise_conv1=torch.nn.Conv1d(5, 10, 1),
                        depthwise_conv=torch.nn.Conv1d(5, 5, 3, padding=1),
                        pointwise_conv2=torch.nn.Conv1d(5, 5, 1),
                        activation=lambda h: h,
                        norm=lambda h: h,
                    ),
                    norm_conv=lambda h: h,
                    feed_forward2=lambda h: h,
                    norm_feed_forward2=lambda h: h,
                )
            ],
            subsampler=Sub(),
            _get_output_attention_mask=lambda mask, n: mask,
            rotary_emb=lambda h, t: (torch.ones_like(h), torch.zeros_like(h)),
            out_norm=lambda h: h,
        )
        model = SimpleNamespace(
            enc=enc,
            chunk=8,
            left_chunks=2,
            factor=1,
            readouts=(1,),
            jev_proj=[lambda h: h],
            ctc=lambda h: torch.tensor([0.0, 1.0]).expand(1, h.size(1), 2),
        )
        model.eval = lambda: model
        turn = Utterance(
            WaveState(f),
            EncoderState(model),
            GreedyCTC(0),
            SimpleNamespace(decode=lambda ids, **kw: "字" * len(ids)),
            16000,
        )
        turn.push(np.zeros(9600, dtype="<f4").tobytes(), 48000)
        self.assertEqual(turn.push(b"", 48000, True), "字")
        self.assertTrue(turn.wave.closed)
        self.assertEqual(turn.wave.total, 3200)


class Realtime(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.events = []

        async def send(kind, data):
            self.events.append((kind, data))

        self.driver = Practice()
        self.session = Session(Desktop(self.driver), Demo(), send)
        self.addAsyncCleanup(self.session.close)

    async def test_fragmented_sse(self):
        async def handler(req):
            body = json.loads(req.content)
            self.assertEqual(body["model"], "deepseek-flash")
            self.assertEqual(body["thinking"]["type"], "disabled")
            self.assertTrue(
                body["messages"][-1]["content"][1]["image_url"]["url"].startswith(
                    "data:image/png;"
                )
            )
            return httpx.Response(200, stream=Stream())

        class Stream(httpx.AsyncByteStream):
            async def __aiter__(self):
                for s in ['{"op":"click",', '"x":480,"y":160}\n']:
                    yield (
                        "data: "
                        + json.dumps({"choices": [{"delta": {"content": s}}]})
                        + "\n\n"
                    ).encode()
                raise AssertionError("must not wait for next chunk")

        self.session.model = DeepSeek("fixture", transport=httpx.MockTransport(handler))
        self.session.submit("click blue")
        await self.session.task
        self.assertEqual(self.driver.hits, 1)
        batch = dict(self.events)["pointer"]
        self.assertEqual(batch["events"][-1]["source_kind"], "observed_execution")
        self.assertIn("ttft_ms", dict(self.events)["timing"])

    async def test_stop_late_result(self):
        started = asyncio.Event()

        async def late(*args):
            started.set()
            try:
                await asyncio.Event().wait()
            except asyncio.CancelledError:
                return {"op": "click", "x": 480, "y": 160}

        self.session.model.decide = late
        self.session.submit("first")
        task = self.session.task
        await asyncio.wait_for(started.wait(), 1)
        await self.session.stop()
        await self.session.resume()
        await asyncio.wait_for(task, 1)
        self.assertEqual(self.driver.attempts, 0)

    async def test_moving_target(self):
        async def move(*args):
            self.driver.hits += 1
            return {"op": "click", "x": 480, "y": 160}

        self.session.model.decide = move
        self.session.submit("stale")
        await self.session.task
        self.assertEqual(self.driver.attempts, 0)
        self.assertIn(("status", "画面变化，丢弃旧动作"), self.events)

    async def test_voice_revision(self):
        results = iter(["七点", "九点", "九点", "等等"])
        self.session.asr = SimpleNamespace(
            start=lambda: SimpleNamespace(push=lambda *a: next(results))
        )
        await self.session.listen()
        await self.session.pcm(b"", 16000)
        await asyncio.sleep(0.4)
        self.assertEqual(self.driver.attempts, 0)
        await self.session.pcm(b"", 16000)
        await self.session.pcm(b"", 16000, True)
        await self.session.task
        self.assertEqual(self.session.goal, "九点")
        self.assertEqual(self.driver.hits, 1)
        await self.session.listen()
        await self.session.pcm(b"", 16000)
        self.assertTrue(self.session.paused)

    async def test_native_per_action_approval(self):
        self.driver.native = True
        self.session.submit("click")
        async with asyncio.timeout(2):
            while not self.session.pending:
                await asyncio.sleep(0.01)
        self.session.approve("wrong")
        self.assertFalse(self.session.pending[1].is_set())
        self.assertEqual(self.driver.attempts, 0)
        self.session.approve(self.session.pending[0])
        await self.session.task
        self.assertEqual(self.driver.hits, 1)

    async def test_local_socket(self):
        app = application(
            lambda send: Session(Desktop(Practice()), Demo(), send), "fixture", False
        )
        async with TestClient(TestServer(app)) as client:
            self.assertEqual(
                (
                    await client.get(
                        "/stream", headers={"Origin": "https://example.com"}
                    )
                ).status,
                403,
            )
            self.assertEqual((await client.get("/")).status, 200)
            async with client.ws_connect(
                "/stream", origin=str(client.make_url("/")).rstrip("/")
            ) as ws:
                self.assertEqual((await ws.receive_json())["kind"], "mode")
                self.assertEqual((await ws.receive_json())["kind"], "frame")
                await ws.send_json({"op": "goal", "text": "Click"})
                async with asyncio.timeout(3):
                    for _ in range(9):
                        packet = await ws.receive_json()
                        if packet["kind"] == "score":
                            self.assertEqual(packet["data"]["hits"], 1)
                            break
                    else:
                        self.fail("no score")

    async def test_wav_benchmark(self):
        import tempfile
        import wave
        from pathlib import Path

        from .benchmark import run_benchmark

        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "command.wav"
            with wave.open(str(path), "wb") as w:
                w.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
                w.writeframes(bytes(3200))
            voice = SimpleNamespace(
                start=lambda: SimpleNamespace(push=lambda *args: "点击蓝色圆点")
            )
            report = await run_benchmark(Demo(), 2, path, voice)
        self.assertEqual(report["hits"], 2)
        self.assertEqual(report["stats"]["first_partial_ms"]["n"], 2)
        self.assertNotIn("点击", json.dumps(report, ensure_ascii=False))

    async def test_pcm_socket(self):
        import struct

        chunks = []

        def push(data, rate, final):
            chunks.append((len(data), rate, final))
            return "click"

        voice = SimpleNamespace(start=lambda: SimpleNamespace(push=push))
        app = application(
            lambda send: Session(Desktop(Practice()), Demo(), send, voice),
            "fixture",
            True,
        )
        async with (
            TestClient(TestServer(app)) as client,
            client.ws_connect(
                "/stream", origin=str(client.make_url("/")).rstrip("/")
            ) as ws,
        ):
            await ws.send_json({"op": "mic"})
            await ws.send_bytes(struct.pack("<If", 48000, 0.5))
            await ws.send_json({"op": "end", "rate": 48000})
            async with asyncio.timeout(3):
                while (await ws.receive_json())["kind"] != "score":
                    pass
            self.assertEqual(chunks, [(4, 48000, False), (0, 48000, True)])
