"""Async client for the SSH-forwarded V5 recognizer. One socket per utterance."""

import asyncio
from contextlib import suppress

from aiohttp import ClientSession, ClientTimeout, WSMsgType

MODEL = "v5-live-A-2000"
PROTOCOL = "mimi-asr/1"
LANGUAGES = ("zh", "en", "ja", "ko", "yue")


class RemoteASR:
    def __init__(self, port, language="zh"):
        if not 1 <= port <= 65535 or language not in LANGUAGES:
            raise ValueError("invalid remote ASR configuration")
        self.url = f"ws://127.0.0.1:{port}/v1/asr"
        self.language = language

    def start(self):
        return RemoteTurn(self)


class RemoteTurn:
    def __init__(self, service):
        self.service = service
        self.ws = self.client = self.reader = None
        self.rate = None
        self.closed = self.finishing = False

    async def connect(self, rate):
        self.rate = rate
        self.client = ClientSession(timeout=ClientTimeout(total=6))
        self.ws = await self.client.ws_connect(self.service.url, max_msg_size=32768)
        await self.ws.send_json(
            {
                "op": "start",
                "rate": rate,
                "format": "f32le",
                "language": self.service.language,
            }
        )
        info = await self.ws.receive_json(timeout=5)
        if info != {
            "type": "ready",
            "language": self.service.language,
            "model": MODEL,
            "protocol": PROTOCOL,
        }:
            raise ValueError("ASR handshake mismatch")

    async def read(self, on_text, on_error):
        try:
            seq = 0
            while True:
                packet = await self.ws.receive(timeout=18)
                if packet.type != WSMsgType.TEXT:
                    raise ConnectionError("ASR disconnected")
                event = packet.json()
                seq += 1
                text = event["text"]
                final = event["type"] == "final"
                if (
                    event["type"] not in ("partial", "final")
                    or event["seq"] != seq
                    or not isinstance(text, str)
                    or len(text) > 1500
                    or (final and not self.finishing)
                ):
                    raise ValueError("invalid ASR event")
                if self.closed:
                    return
                await on_text(self, text, final)
                if final or self.closed:
                    return
        except Exception:  # noqa: BLE001 - discard the entire utterance on any invalid response
            if not self.closed:
                await on_error(self)
        finally:
            await self.close()

    async def push_async(self, data, rate, final, on_text, on_error):
        if self.closed or self.finishing:
            raise ValueError("closed utterance")
        try:
            if not self.client:
                await self.connect(rate)
                if self.closed:
                    return
                self.reader = asyncio.create_task(self.read(on_text, on_error))
            if self.rate != rate:
                raise ValueError("sample rate changed")
            if data:
                await self.ws.send_bytes(data)
            if final:
                self.finishing = True
                await self.ws.send_json({"op": "end"})
                await self.reader
        except BaseException:
            await self.close()
            raise

    async def close(self):
        if self.closed:
            return
        self.closed = True
        if self.reader and self.reader is not asyncio.current_task():
            self.reader.cancel()
            await asyncio.gather(self.reader, return_exceptions=True)
        if self.ws and not self.ws.closed:
            with suppress(ConnectionError, TimeoutError):
                async with asyncio.timeout(1):
                    if not self.finishing:
                        await self.ws.send_json({"op": "cancel"})
                    await self.ws.close()
        if self.client:
            await self.client.close()
