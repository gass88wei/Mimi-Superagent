"""One screen, one current intent, one authorized action at a time."""

import asyncio
from concurrent.futures import ThreadPoolExecutor
from functools import partial
from uuid import uuid4

from .benchmark import Trace
from .fusion import click_intent, stop_requested
from .remote_asr import RemoteTurn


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

    async def discard_speech(self):
        turn, self.speech = self.speech, None
        if isinstance(turn, RemoteTurn):
            await turn.close()

    async def stop(self):
        self.invalidate()
        self.paused = True
        self.desktop.takeover(True)
        await self.discard_speech()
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
        await self.discard_speech()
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
        if final:
            self.voice_trace.mark("end_pcm")
        if isinstance(turn, RemoteTurn):
            await turn.push_async(data, rate, final, self.on_text, self.on_speech_error)
            return
        text = await asyncio.to_thread(turn.push, data, rate, final)
        await self.on_text(turn, text, final)

    async def on_speech_error(self, turn):
        if self.speech is turn:
            await self.stop()
            await self.send("error", "remote_asr_failed")

    async def on_text(self, turn, text, final):
        if turn is not self.speech:
            return
        if not final and text and "partial" not in self.voice_trace.ms:
            self.voice_trace.mark("partial")
        if final:
            self.voice_trace.mark("final")
        if text != self.transcript or final:
            intent = click_intent(text)
            reuse = (
                final
                and len(text) <= 1500
                and intent is not None
                and intent == click_intent(self.transcript)
                and self.task is not None
                and not self.task.done()
                and not self.ready.is_set()
            )
            if not reuse:
                self.invalidate()
            rev = self.revision
            await self.send("transcript", {"text": text, "final": final})
            if (
                rev != self.revision
                or turn is not self.speech
                or self.closed
                or self.paused
            ):
                return
            if stop_requested(text):
                await self.stop()
                return
            if final:
                self.speech = None
            self.transcript = text
            if reuse and not self.task.done():
                self.goal = text.strip()
                self.ready.set()
            elif text and (final or intent is not None):
                self.submit(text, speculative=not final)
            if final and not text:
                await self.send("status", "未听清指令")
            if final:
                await self.send("timing", self.voice_trace.result())

    def submit(self, text, speculative=False):
        if self.paused or len(text) > 1500:
            raise ValueError("paused or overlong")
        if not speculative and self.speech is not None:
            raise ValueError("end speech before submitting text")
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
            for step in range(6):
                trace = Trace()
                frame = await self.observe()
                if rev != self.revision:
                    return
                trace.mark("request")
                await self.send("status", "识别画面")
                if rev != self.revision:
                    return
                provisional = speculative and not self.ready.is_set()
                requested = self.goal
                async with asyncio.timeout(25):
                    action = await self.model.decide(
                        requested, frame, self.history, trace.mark
                    )
                trace.mark("parsed")
                if rev != self.revision:
                    return
                await self.ready.wait()
                if rev != self.revision or self.paused:
                    return
                if provisional and (
                    action["op"] != "click"
                    or click_intent(requested) is None
                    or click_intent(requested) != click_intent(self.goal)
                ):
                    # Discard even an exact transcript match for a non-click.
                    continue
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
        await self.discard_speech()
        await self.model.close()
        try:
            await self.desktop_call(self.desktop.driver.close)
        finally:
            self.worker.shutdown(wait=False, cancel_futures=True)
