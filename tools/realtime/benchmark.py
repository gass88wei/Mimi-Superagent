"""Monotonic milestone times, without recording text, images or credentials."""

from time import monotonic_ns


class Trace:
    def __init__(self):
        self.start = monotonic_ns()
        self.ms = {}

    def mark(self, name):
        self.ms[name] = round((monotonic_ns() - self.start) / 1e6, 2)

    def result(self):
        out = dict(self.ms)
        for name, start, end in [
            ("ttft", "request", "first_token"),
            ("action_ready", "request", "parsed"),
            ("execution", "dispatch", "executed"),
            ("visible_feedback", "dispatch", "feedback"),
            ("first_partial", "pcm", "partial"),
            ("asr_final", "pcm", "final"),
            ("end_to_final", "end_pcm", "final"),
        ]:
            if start in out and end in out:
                out[name + "_ms"] = round(out[end] - out[start], 2)
        return out


async def run_benchmark(model, repeats, audio=None, asr=None):
    """Matched practice targets, one bounded attempt per trial. WAV replay is paced."""
    import asyncio
    import math
    import wave

    import numpy as np

    from .desktop import Desktop, Practice
    from .session import Session

    rows = []

    async def collect(kind, data):
        if kind == "timing":
            rows[-1].update({k: v for k, v in data.items() if k.endswith("_ms")})
        if kind == "error":
            rows[-1]["error"] = data

    target = Practice()
    session = Session(Desktop(target), model, collect, asr)
    try:
        await session.start()
        for i in range(repeats):
            row = {"trial": i + 1}
            rows.append(row)
            hits = target.hits
            start = monotonic_ns()
            if audio:
                await session.listen()
                with wave.open(str(audio), "rb") as source:
                    rate = source.getframerate()
                    if (
                        source.getnchannels() != 1
                        or source.getsampwidth() != 2
                        or source.getnframes() > 30 * rate
                    ):
                        raise ValueError("expected mono PCM16 WAV up to 30 s")
                    while not session.paused and (
                        chunk := source.readframes(rate // 20)
                    ):
                        await asyncio.sleep(
                            max(
                                0, source.tell() / rate - (monotonic_ns() - start) / 1e9
                            )
                        )
                        data = np.frombuffer(chunk, dtype="<i2").astype("<f4") / 32768
                        await session.pcm(data.tobytes(), rate)
                    await session.pcm(b"", rate, True)
            else:
                session.submit("点击蓝色圆点")
            if session.task:
                await session.task
            row["round_ms"] = round((monotonic_ns() - start) / 1e6, 2)
            row["hit"] = target.hits > hits
            if session.paused or "error" in row:
                break
    finally:
        await session.close()
    stats = {}
    for key in sorted({k for row in rows for k in row if k.endswith("_ms")}):
        values = sorted(row[key] for row in rows if key in row)
        stats[key] = {
            "n": len(values),
            "p50": values[math.ceil(len(values) * 0.50) - 1],
            "p95": values[math.ceil(len(values) * 0.95) - 1],
        }
    return {
        "target": "practice",
        "input": "wav" if audio else "text",
        "trials": rows,
        "hits": target.hits,
        "requested": repeats,
        "stats": stats,
    }
