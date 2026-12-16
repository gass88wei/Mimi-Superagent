import asyncio
import unittest

import aiohttp
import numpy as np
from aiohttp import web
from aiohttp.test_utils import TestClient, TestServer

from .desktop import Desktop, Practice
from .dispatch import Demo
from .remote_asr import RemoteASR
from .session import Session
from .v5_server import Audio, application


class Protocol(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.calls = []

        def decode(wave, lang):
            self.calls.append((len(wave), lang))
            return "七点" if len(wave) < 12000 else "九点"

        self.api = TestClient(TestServer(application(decode)))
        await self.api.start_server()
        self.addAsyncCleanup(self.api.close)
        self.remote = RemoteASR(self.api.server.port)
        self.events = []
        self.partial = asyncio.Event()

        async def send(kind, data):
            self.events.append((kind, data))
            if kind == "transcript" and not data["final"]:
                self.partial.set()

        self.session = Session(Desktop(Practice()), Demo(), send, self.remote)
        self.addAsyncCleanup(self.session.close)
        self.pcm = np.full(9600, 0.25, dtype="<f4").tobytes()

    async def test_real_socket_corrected_final_only(self):
        s = self.session
        await s.listen()
        await s.pcm(self.pcm, 16000)
        await asyncio.wait_for(self.partial.wait(), 2)
        await asyncio.sleep(0.4)
        self.assertEqual(s.desktop.driver.attempts, 0)
        await s.pcm(self.pcm[:12000], 16000)
        await s.pcm(b"", 16000, True)
        await s.task
        self.assertEqual(self.calls, [(9600, "zh"), (12600, "zh")])
        self.assertEqual(s.goal, "九点")
        self.assertEqual(s.desktop.driver.hits, 1)
        self.assertIn("end_to_final_ms", s.voice_trace.result())
        self.assertEqual(
            [x["text"] for k, x in self.events if k == "transcript"], ["七点", "九点"]
        )

    async def test_takeover_and_second_utterance(self):
        s = self.session
        await s.listen()
        await s.pcm(self.pcm, 16000)
        await asyncio.wait_for(self.partial.wait(), 2)
        await s.stop()
        await s.resume()
        await s.listen()
        await s.pcm(bytes(12000), 16000)
        await s.pcm(b"", 16000, True)
        self.assertEqual(s.desktop.driver.attempts, 0)
        self.assertEqual(dict(self.events)["transcript"], {"text": "", "final": True})
        self.assertNotIn("first_partial_ms", s.voice_trace.result())

    async def test_reject_bad_rate_and_invalid_audio(self):
        for rate in [0, 999999, True, "16000"]:
            with self.assertRaises(ValueError):
                Audio(rate)
        audio = Audio(16000)
        with self.assertRaises(ValueError):
            audio.append(bytes(31 * 16000 * 4))
        async with self.api.ws_connect("/v1/asr") as ws:
            await ws.send_json(
                {"op": "start", "rate": 16000, "format": "f32le", "language": "en"}
            )
            self.assertEqual((await ws.receive_json())["type"], "ready")
            await ws.send_bytes(np.array([np.nan], dtype="<f4").tobytes())
            self.assertEqual((await ws.receive()).data, 1008)
        self.assertEqual(self.calls, [])

    async def test_busy_and_cancel(self):
        async with self.api.ws_connect("/v1/asr") as ws:
            await ws.send_json(
                {"op": "start", "rate": 16000, "format": "f32le", "language": "zh"}
            )
            await ws.receive_json()
            self.assertTrue((await (await self.api.get("/health")).json())["busy"])
            with self.assertRaises(aiohttp.WSServerHandshakeError) as err:
                await self.api.ws_connect("/v1/asr")
            self.assertEqual(err.exception.status, 503)
            await ws.send_json({"op": "cancel"})
            self.assertEqual((await ws.receive()).type, aiohttp.WSMsgType.CLOSE)
        with self.assertRaises(aiohttp.WSServerHandshakeError) as err:
            await self.api.ws_connect("/v1/asr", origin="https://example.org")
        self.assertEqual(err.exception.status, 403)

    async def test_premature_final_never_dispatches(self):
        async def invalid(req):
            ws = web.WebSocketResponse()
            await ws.prepare(req)
            await ws.receive_json()
            await ws.send_json(
                {
                    "type": "ready",
                    "model": "v5-live-A-2000",
                    "language": "zh",
                    "protocol": "mimi-asr/1",
                }
            )
            await ws.receive()
            await ws.send_json({"type": "final", "text": "click", "seq": 1})
            await ws.close()
            return ws

        app = web.Application()
        app.router.add_get("/v1/asr", invalid)
        async with TestServer(app) as fake:
            s = self.session
            s.asr = RemoteASR(fake.port)
            await s.listen()
            await s.pcm(self.pcm, 16000)
            async with asyncio.timeout(2):
                while not s.paused:
                    await asyncio.sleep(0.01)
            self.assertEqual(s.desktop.driver.attempts, 0)
            self.assertIsNone(s.speech)

    async def test_resample_and_flush(self):
        a = Audio(48000)
        for _ in range(10):
            a.append(self.pcm[:19200])
        a.append(b"", True)
        self.assertEqual(a.size, 16000)
