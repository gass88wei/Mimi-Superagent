"""One screen, one current intent, one authorized action at a time."""

import asyncio
from concurrent.futures import ThreadPoolExecutor
from functools import partial
from uuid import uuid4

from .benchmark import Trace
from .fusion import stop_requested


class Session:
    def __init__(self, desktop, model, send, asr=None):
        self.desktop, self.model, self.send, self.asr = desktop, model, send, asr
        self.worker = ThreadPoolExecutor(1, thread_name_prefix="desktop")
        self.revision = 0
        self.last_frame = None
        self.task = self.pump = self.speech = self.pending = None
        self.paused = False
        self.closed = False
        self.history = []
        self.goal = ""

    async def desktop_call(self, fn, *args):
        return await asyncio.get_running_loop().run_in_executor(
            self.worker, partial(fn, *args)
        )

    async def observe(self):
        frame = await self.desktop_call(self.desktop.capture)
        if not self.closed and (
            not self.last_frame or frame.digest != self.last_frame.digest
        ):
            self.last_frame = frame
            await self.send("frame", frame.uri)
        return frame

    async def watch(self):
        try:
            while True:
                await asyncio.sleep(0.25)
                if not self.paused:
                    await self.observe()
        except Exception:  # noqa: BLE001 - pause on any capture fault
            await self.stop()
            await self.send("error", "capture_failed")

    async def start(self):
        await self.observe()
        self.pump = asyncio.create_task(self.watch())

    def invalidate(self):
        self.revision += 1
        if self.task:
            self.task.cancel()
        self.pending = None
        self.task = None

    async def stop(self):
        self.invalidate()
        self.speech = None
        self.paused = True
        self.desktop.takeover(True)
        await self.send("paused", True)

    async def resume(self):
        if self.pump and self.pump.done():
            raise RuntimeError("capture disconnected")
        self.desktop.takeover(False)
        self.paused = False
        await self.send("paused", False)

    async def listen(self):
        if not self.asr or self.paused:
            raise ValueError("speech unavailable")
        self.invalidate()
        self.speech = self.asr.start()
        self.transcript = ""
        self.voice_trace = Trace()
        await self.send("listening", True)

    async def pcm(self, data, rate, final=False):
        if not self.speech or self.paused:
            return
        turn = self.speech
        if "pcm" not in self.voice_trace.ms:
            self.voice_trace.mark("pcm")
        text = await asyncio.to_thread(turn.push, data, rate, final)
        if turn is not self.speech:
            return
        if text and "partial" not in self.voice_trace.ms:
            self.voice_trace.mark("partial")
        if final:
            self.voice_trace.mark("final")
            self.speech = None
        if text != self.transcript or final:
            if text != self.transcript:
                self.invalidate()
            await self.send("transcript", {"text": text, "final": final})
            if stop_requested(text):
                await self.stop()
                return
            # A partial can warm a request, never commit an input. Reuse only an exact match.
            if text != self.transcript:
                self.transcript = text
                self.submit(text, speculative=not final)
            elif final and text:
                if self.task is None or self.task.done():
                    self.submit(text)
                else:
                    self.ready.set()
            if final and not text:
                await self.send("status", "未听清指令")
            if final:
                await self.send("timing", self.voice_trace.result())

    def submit(self, text, speculative=False):
        if self.paused or len(text) > 1500:
            raise ValueError("paused or overlong")
        if not speculative:
            self.speech = None
        self.invalidate()
        self.ready = asyncio.Event()
        if not speculative:
            self.ready.set()
        self.goal = text.strip()
        self.history = []
        if self.goal:
            self.task = asyncio.create_task(self.run(self.revision, speculative))

    def approve(self, nonce):
        if self.pending and nonce == self.pending[0]:
            self.pending[1].set()

    async def run(self, rev, speculative):
        try:
            if speculative:
                await asyncio.sleep(0.18)
            for step in range(6):
                trace = Trace()
                frame = await self.observe()
                trace.mark("request")
                await self.send("status", "识别画面")
                async with asyncio.timeout(25):
                    action = await self.model.decide(
                        self.goal, frame, self.history, trace.mark
                    )
                trace.mark("parsed")
                if rev != self.revision:
                    return
                await self.ready.wait()
                if rev != self.revision or self.paused:
                    return
                if action["op"] in ("done", "stop"):
                    await self.send(
                        "status",
                        "模型报告完成" if action["op"] == "done" else "模型请求停止",
                    )
                    return
                if self.desktop.driver.native:
                    nonce = uuid4().hex
                    gate = asyncio.Event()
                    self.pending = nonce, gate
                    await self.send("proposal", {"nonce": nonce, "action": action})
                    await asyncio.wait_for(gate.wait(), 30)
                    self.pending = None
                trace.mark("check")
                if (await self.observe()).digest != frame.digest:
                    await self.send("status", "画面变化，丢弃旧动作")
                    continue
                if (
                    self.history
                    and self.history[-1] == action
                    and self.last_acted == frame.digest
                ):
                    await self.send("status", "画面未变化，阻止重复输入")
                    return
                trace.mark("dispatch")

                def dispatch(action=action):
                    if rev != self.revision or self.paused or self.closed:
                        return None
                    return self.desktop.act(action)

                batch = await self.desktop_call(dispatch)
                if not batch or rev != self.revision:
                    return
                trace.mark("executed")
                self.last_acted = frame.digest
                self.history.append(action)
                await self.send("pointer", batch)
                await self.send("action", action["op"])
                if frame.target:
                    driver = self.desktop.driver
                    await self.send(
                        "score", {"hits": driver.hits, "attempts": driver.attempts}
                    )
                await asyncio.sleep(0.08)
                if (await self.observe()).digest != frame.digest:
                    trace.mark("feedback")
                await self.send("timing", trace.result())
                if frame.target:
                    await self.send("status", "本轮结束")
                    return
            await self.send("status", "达到单轮步数上限")
        except Exception as exc:  # noqa: BLE001 - never forward provider or driver payloads
            if rev == self.revision:
                self.pending = None
                await self.send("error", type(exc).__name__)

    async def close(self):
        self.closed = True
        tasks = [t for t in (self.task, self.pump) if t]
        self.invalidate()
        if self.pump:
            self.pump.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        await self.model.close()
        try:
            await self.desktop_call(self.desktop.driver.close)
        finally:
            self.worker.shutdown(wait=False, cancel_futures=True)
