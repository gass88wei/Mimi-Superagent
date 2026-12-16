import asyncio
import threading
import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock

import numpy as np
from aiohttp import WSMsgType

from .desktop import Desktop, Practice
from .dispatch import Demo
from .fusion import click_intent
from .session import Session
from .v5_server import recognize


class Intent(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.driver = Practice()
        self.model = Demo()
        self.model.decide = AsyncMock(wraps=self.model.decide)
        self.s = Session(
            Desktop(self.driver), self.model, AsyncMock(), SimpleNamespace(start=object)
        )
        self.addAsyncCleanup(self.s.close)
        await self.s.listen()
        self.turn = self.s.speech

    async def warm(self):
        await self.s.on_text(self.turn, "点击蓝色圆", False)
        async with asyncio.timeout(2):
            while not self.model.decide.await_count:
                await asyncio.sleep(0.001)
        self.assertEqual(self.driver.attempts, 0)

    async def test_alias(self):
        await self.s.on_text(self.turn, "点击蓝", False)
        self.assertIsNone(self.s.task)
        await self.warm()
        await self.s.on_text(self.turn, "点击藍色圓點", True)
        await self.s.task
        self.assertEqual(self.model.decide.await_count, 1)
        self.assertEqual(self.driver.hits, 1)

    async def test_changed(self):
        for text in (
            "点击蓝",
            "不要点击蓝色圆",
            "点击两个蓝色圆",
            "双击蓝色圆",
            "点击左边蓝色圆",
            "点击蓝色圆和红色圆",
            "输入蓝色圆",
            "点击蓝色方块",
            "点击红色圆",
            "停止",
            "滚动",
        ):
            self.assertNotEqual(click_intent(text), click_intent("点击蓝色圆"))
        await self.warm()
        old = self.s.task
        await self.s.on_text(self.turn, "点击红色圆", True)
        self.assertIsNot(old, self.s.task)
        await self.s.task
        self.assertEqual(self.model.decide.await_args.args[0], "点击红色圆")

    async def test_frame_changed(self):
        await self.warm()
        self.driver.hits += 1
        await self.s.on_text(self.turn, "点击藍色圓點", True)
        await self.s.task
        self.assertEqual(self.model.decide.await_count, 2)
        self.assertEqual(self.driver.attempts, 1)

    async def test_identical_nonclick(self):
        self.model.decide.side_effect = [{"op": "scroll", "dy": 1}, {"op": "done"}]
        await self.warm()
        await self.s.on_text(self.turn, "点击蓝色圆", True)
        await self.s.task
        self.assertEqual(self.model.decide.await_count, 2)
        self.assertEqual(self.s.history, [])


class Decode(unittest.IsolatedAsyncioTestCase):
    async def exercise(self, rate, during):
        queue = asyncio.Queue()
        results = []
        calls = []
        release = threading.Event()
        started = asyncio.Event()
        loop = asyncio.get_running_loop()

        def decode(wave, lang):
            calls.append(len(wave))
            loop.call_soon_threadsafe(started.set)
            if during and not release.wait(2):
                raise TimeoutError
            return str(len(wave))

        async def receive(timeout):
            msg = await queue.get()
            if msg.type == WSMsgType.TEXT:
                loop.call_soon(release.set)
            return msg

        async def send_json(data):
            results.append(data)
            if data["type"] == "partial":
                queue.put_nowait(end)

        end = SimpleNamespace(type=WSMsgType.TEXT, data='{"op":"end"}')
        ws = SimpleNamespace(
            receive_json=AsyncMock(
                return_value={
                    "op": "start",
                    "language": "zh",
                    "format": "f32le",
                    "rate": rate,
                }
            ),
            receive=receive,
            send_json=send_json,
        )
        queue.put_nowait(
            SimpleNamespace(
                type=WSMsgType.BINARY, data=np.ones(rate, dtype="<f4").tobytes()
            )
        )
        async with asyncio.timeout(4):
            task = asyncio.create_task(recognize(ws, decode, None))
            if during:
                await started.wait()
                queue.put_nowait(end)
            await task
        self.assertEqual(results[-1]["type"], "final")
        self.assertEqual(results[-1]["text"], "16000")
        self.assertEqual(len(results), 2 if during else 3)
        return calls

    async def test_same_audio(self):
        for during in (True, False):
            self.assertEqual(await self.exercise(16000, during), [16000])

    async def test_flush(self):
        for during in (True, False):
            calls = await self.exercise(48000, during)
            self.assertEqual(len(calls), 2)
            self.assertLess(calls[0], calls[1])
