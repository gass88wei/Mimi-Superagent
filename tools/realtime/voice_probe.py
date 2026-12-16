"""macOS integration probe. Real V5 WebSocket handler, deterministic synthetic audio and decoder."""
import asyncio
import math
from pathlib import Path
import struct
import subprocess
import tempfile
import wave

from aiohttp.test_utils import TestServer

from .v5_server import application


def tone(amplitude, seconds):
    return b"".join(
        struct.pack("<h", int(amplitude * math.sin(2 * math.pi * 220 * i / 16000)))
        for i in range(int(16000 * seconds))
    )


async def probe(folder):
    binary = folder / "VoiceProbe"
    subprocess.run([
        "swiftc", "-D", "MIMI_REALTIME", "mac/Realtime/Voice.swift",
        "mac/RealtimeTests/VoiceProbe.swift", "-o", str(binary),
    ], check=True, cwd=Path(__file__).resolve().parents[2])
    source = folder / "voice.wav"
    with wave.open(str(source), "wb") as audio:
        audio.setparams((1, 2, 16000, 0, "NONE", ""))
        audio.writeframes(tone(8000, 30) + tone(16000, 0.5) + bytes(32000)
                          + tone(24000, 0.5) + bytes(32000))
    decoded = set()

    def decode(samples, language):
        assert language == "zh"
        level = round(float(abs(samples).max()) * 32768 / 8000)
        decoded.add((level, len(samples)))
        return {1: "第一段", 2: "第二段", 3: "新指令"}[level]

    async with TestServer(application(decode), host="127.0.0.1") as server:
        proc = await asyncio.create_subprocess_exec(str(binary), str(server.port), str(source))
        if await proc.wait() != 0:
            raise RuntimeError("Swift client failed")
    expected = {(1, 480000), (2, 20800), (3, 24000)}
    if not expected.issubset(decoded):
        raise RuntimeError(f"Missing segment lengths: {expected - decoded}")
    print("V5 socket PASS: 480000, 20800 and 24000 samples")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        asyncio.run(probe(Path(tmp)))
