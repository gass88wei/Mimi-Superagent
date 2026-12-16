"""python3 -B -m unittest tools.realtime.test_vision_crossover
Set MIMI_TEST_BRIDGE to a compiled binary to include offline PNG validation.
"""
import asyncio
import base64
import io
import json
import os
from pathlib import Path
import struct
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import AsyncMock, Mock, patch, MagicMock
import zlib

from . import vision_crossover as cross


class Crossover(unittest.IsolatedAsyncioTestCase):
    def test_pipe(self):
        with patch.object(cross.sys, "stdin", io.StringIO("stub\r\nnext")):
            self.assertEqual(cross.read_key(), "stub")

    def test_order(self):
        plan = cross.schedule(range(4))
        self.assertEqual(len(set(plan)), 16)
        for i in range(4):
            self.assertEqual(set(a for _, a in plan[i::4]), set("ABCD"))
        for seeds in ([], [1, 1], [True], [-1], [2**64], range(11)):
            with self.assertRaises(ValueError):
                cross.schedule(seeds)

    async def test_native(self):
        args = SimpleNamespace(app="app", target="board")
        for arm, edge in (("B", "640"), ("D", "544")):
            with patch.object(cross.native_trials, "run_trials",
                              return_value=[dict(seed=7, status="FAIL")]) as run:
                row = await cross.trial(arm, 7, args, "out", "stub", None, None)
                self.assertEqual(row["status"], "FAIL")
                self.assertEqual(run.call_args.args[-1], [7])
                env = run.call_args.kwargs["overrides"]
                self.assertEqual(env["MIMI_RT_EDGE"], edge)
                self.assertEqual(env["MIMI_RT_FORMAT"], "png" if arm == "B" else "jpeg")
                self.assertEqual(env, cross.preset(arm))

    def test_trace_metrics(self):
        actions = [dict(index=0, kind=k, at=t) for k, t in
                   (("capture", 1), ("request", 2), ("response", 4))]
        live = [dict(kind="model", start=2, first_token=3, at=3.5)]
        row = cross.metrics(dict(hits=30, misses=2, median_ms=55, p95_ms=90,
                                 segments_ms=cross.visual_segments(actions, live, {})))
        self.assertEqual(row["hits_per_second"], .5)
        self.assertEqual(row["p50_ms"], 55)
        stages = row["segments_ms"]
        for name, value in dict(ttft=1000, decode=500, model=1500, roundtrip=2000).items():
            self.assertEqual(stages[name]["p50"], value)
            self.assertEqual(stages[name]["p95"], value)
        self.assertIsNone(stages["encode"])
        self.assertIsNone(stages["dispatch_to_return"])

    async def test_numeric_drain(self):
        stream = asyncio.StreamReader(limit=128)
        stream.feed_data(b"x" * 256 + b'\n{"model":true}\n{"model":NaN}\n'
                         b'{"prompt":"ignored"}\n{"encode":0,"ttft":12.5}\n')
        stream.feed_eof()
        samples = {}
        await cross.drain_phases(stream, samples)
        self.assertEqual(samples, {"encode": [0], "ttft": [12.5]})

    def test_pairing(self):
        b, c, d = map(cross.preset, "BCD")
        self.assertEqual(b["MIMI_RT_WIRE"], "legacy37")
        self.assertEqual(b["MIMI_RT_PREENCODE"], "0")
        self.assertEqual(c["MIMI_RT_PREENCODE"], "0")
        self.assertEqual(d, dict(c, MIMI_RT_PREENCODE="1"))
        self.assertEqual(c, {"MIMI_RT_" + k: v for k, v in dict(
            EDGE="544", FORMAT="jpeg", QUALITY="85", HISTORY="0", POLICY="full",
            API="chat", DETAIL="auto", PREENCODE="0", TOKENS="256",
            GRAMMAR="json", STREAM="1").items()})

    async def test_visual(self):
        # In-memory stream pair for hosts that deny AF_UNIX bind.
        callbacks = {}

        async def listen(callback, path, **kwargs):
            callbacks[path] = callback
            return MagicMock()

        async def connect(path):
            a, b = asyncio.StreamReader(), asyncio.StreamReader()

            def writer(reader):
                return SimpleNamespace(write=reader.feed_data, close=reader.feed_eof,
                                       drain=AsyncMock(), wait_closed=AsyncMock())

            pending = callbacks[path](a, writer(b))
            if pending is not None:
                asyncio.create_task(pending)
            return b, writer(a)

        self.enterContext(patch.object(asyncio, "start_unix_server", listen))
        self.enterContext(patch.object(asyncio, "open_unix_connection", connect))
        self.enterContext(patch.object(Path, "is_socket", lambda p: p in callbacks))

        async def serve(key, log):
            async def reply(reader, writer):
                await reader.readline()
                writer.write(b'{"op":"done"}\n')
                writer.close()
            path = log.parent / "visual-ipc/model.sock"
            path.parent.mkdir()
            async with await asyncio.start_unix_server(reply, path):
                await asyncio.Event().wait()

        async def measure(target, seed, folder):
            self.assertLess(len(os.fsencode(folder / "visual-ipc/model.sock")), 104)
            reader, writer = await asyncio.open_unix_connection(folder / "visual-ipc/model.sock")
            writer.write(b"data:image/png;base64,AA==\n")
            self.assertEqual(json.loads(await reader.readline()), {"op": "done"})
            writer.close()
            await writer.wait_closed()

        with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
            binary = Path(tmp) / "stub"
            binary.write_text('#!/bin/sh\nread key && [ "$key" = stub ] || exit 1\n'
                              'echo \'{"png_decode":1.5}\' >&2\n'
                              'read frame && echo \'{"op":"done"}\'\n')
            binary.chmod(0o700)
            baseline = SimpleNamespace(run_live=AsyncMock(side_effect=serve),
                                       measure=AsyncMock(side_effect=measure),
                                       parse=lambda raw, size: json.loads(raw),
                                       read_events=lambda path: [], summarize=lambda rows: dict(hits=1))
            for arm in "AC":
                folder = Path(tmp) / ("长" * 35 + arm)
                folder.mkdir()
                result = await cross.visual(arm, 5, "target", folder, "stub", binary, baseline)
                self.assertEqual(result["status"], "PASS")
                if arm == "C":
                    self.assertEqual(result["segments_ms"]["png_decode"]["p50"], 1.5)
                self.assertEqual(list(folder.iterdir()), [])
            self.assertFalse((folder / "visual-ipc/model.sock").exists())
            self.assertEqual(baseline.measure.await_count, 2)
            baseline.run_live.assert_awaited_once()
            baseline.read_events = lambda path: [{"kind": "error"}]
            with self.assertRaisesRegex(RuntimeError, "baseline model error"):
                await cross.visual("A", 5, "target", Path(tmp), "stub", binary, baseline)

    async def test_relay_excludes_metadata(self):
        reader = asyncio.StreamReader()
        frame = b"data:image/png;base64,AA==\n"
        reader.feed_data(frame + b'{"score":1,"previous_trial":2}\n')
        reader.feed_eof()
        proc = SimpleNamespace(stdin=Mock(drain=AsyncMock()), stdout=asyncio.StreamReader())
        proc.stdout.feed_data(b'{"op":"done"}\n')
        writer = Mock(drain=AsyncMock())
        with self.assertRaisesRegex(ValueError, "expected PNG"):
            await cross.relay(reader, writer, proc, lambda raw, size: json.loads(raw))
        proc.stdin.write.assert_called_once_with(frame)

    async def test_cancel(self):
        with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
            endpoint = Path(tmp) / "ipc/model.sock"
            with patch.object(cross.native_trials, "shutdown",
                              wraps=cross.native_trials.shutdown) as shutdown:
                ready = asyncio.Event()

                async def listen(*args, **kwargs):
                    ready.set()
                    return MagicMock()

                self.enterContext(patch.object(asyncio, "start_unix_server", listen))
                task = asyncio.create_task(cross.serve_bridge("/bin/cat", "stub", endpoint, Mock()))
                async with asyncio.timeout(3):
                    await ready.wait()
                task.cancel()
                with self.assertRaises(asyncio.CancelledError):
                    await task
                self.assertIsNotNone(shutdown.call_args.args[0].returncode)
                self.assertFalse(endpoint.exists())

    @unittest.skipUnless(os.getenv("MIMI_TEST_BRIDGE"), "optional Swift fixture")
    def test_png(self):
        def chunk(kind, data):
            return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

        def png(width):
            header = struct.pack(">IIBBBBB", width, 640, 8, 2, 0, 0, 0)
            pixels = (b"\0" + b"\0\0\xff" * width) * 640
            return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
                    + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b""))

        for data, valid in ((png(640), True), (png(639), False), (b"bad", False)):
            result = subprocess.run([os.environ["MIMI_TEST_BRIDGE"], "--check-png"],
                                    input=b"data:image/png;base64," + base64.b64encode(data) + b"\n",
                                    capture_output=True, timeout=5)
            self.assertEqual(result.returncode, 0 if valid else 1)
            if valid:
                self.assertEqual(result.stdout[:24], data[:24])
