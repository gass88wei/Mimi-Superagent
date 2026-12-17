"""macOS only. Held SSE over loopback HTTP and recorded input. No real GUI or model."""
import argparse
import asyncio
import json
import os
import subprocess
import tempfile
from pathlib import Path

from aiohttp import web
from aiohttp.test_utils import TestServer

from .native_trials import clean, concurrency_evidence


async def observe(binary, trace, marked=False, tail_ms=None):
    natural = tail_ms == 0
    release = asyncio.Event()
    requests = []

    async def stream(req):
        body = await req.json()
        assert req.headers.get("Authorization") == "Bearer fixture"
        assert body["model"] == "deepseek-flash" and body["reasoning"] == {"effort": "high"}
        assert body["stream"] and "input_image" in json.dumps(body["input"])
        requests.append(len(requests) + 1)
        index = requests[-1]
        response = web.StreamResponse(headers={"Content-Type": "text/event-stream"})
        await response.prepare(req)

        async def send(record):
            await response.write(b"data: " + json.dumps(record).encode() + b"\n\n")

        output = []
        if index <= 2:
            args = dict(x=20 if index == 1 else 80, y=16)
            if marked:
                click = next(t for t in body["tools"] if t["name"] == "click")
                assert "dispatch" in click["parameters"]["properties"]
                args["dispatch"] = "independent_last" if index == 1 else "independent"
            item = dict(type="function_call", call_id=f"call_{index}", name="click",
                        arguments=json.dumps(args))
            output.append(item)
            await send(dict(type="response.output_item.done", output_index=0, item=item))
            if index == 1 and not natural:
                # Only Swift can release this, after actually processing reply 2.
                await release.wait()
                if tail_ms:
                    await asyncio.sleep(tail_ms / 1000)
        await send(dict(type="response.completed", response=dict(status="completed", output=output)))
        return response

    app = web.Application()
    app.router.add_post("/responses", stream)
    async with TestServer(app, host="127.0.0.1") as server:
        env = dict(os.environ, MIMI_FIXTURE_PORT=str(server.port), MIMI_OFFLINE_TRACE=str(trace),
                   MIMI_TEST_NATURAL=str(int(natural)), MIMI_TEST_MARKED=str(int(marked)))
        proc = await asyncio.create_subprocess_exec(str(binary), env=env, stdout=asyncio.subprocess.PIPE)
        try:
            async with asyncio.timeout(15):
                if not natural:
                    line = await proc.stdout.readline()
                    if line.strip() != b"release-parent" or requests != [1, 2]:
                        raise RuntimeError("successor failed to reach the server with both gates held")
                    release.set()
                await proc.communicate()
                if proc.returncode:
                    raise RuntimeError("client failed after the release")
        finally:
            release.set()
            if proc.returncode is None:
                proc.kill()
                await proc.wait()

    rows = list(map(clean, json.loads(trace.read_text())))
    stats = concurrency_evidence(rows)
    if stats["violations"] or (not natural and (
            stats["successor_responses_before_both"] != 1 or stats["successor_sends_before_both"] != 1
            or stats["independent_inputs_before_parent_completion"] != int(marked))):
        raise RuntimeError(f"missing or unsafe overlap evidence: {stats}")
    def at(kind, request, name):
        return next(r[name] for r in rows if r["kind"] == kind and r.get("request_id") == request)
    stats["parent_receipt_to_next_input_ms"] = 1000 * (at("receipt", 2, "down") - at("receipt", 1, "at"))
    stats["next_input_before_parent_completion_ms"] = 1000 * (at("network", 1, "completed_at") - at("receipt", 2, "down"))
    return stats


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runs", type=int, default=1)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--paired-tail-ms", type=int, help="Compare marked and ordinary clicks. Zero leaves the SSE tail unheld.")
    args = parser.parse_args()
    if args.paired_tail_ms is not None and args.paired_tail_ms < 0:
        parser.error("expected nonnegative tail delay")
    if args.runs < 1:
        parser.error("expected a positive run count")
    with tempfile.TemporaryDirectory() as tmp:
        binary = Path(tmp) / "PipelineProbe"
        sources = ["Intent", "ToolCalls", "Surface", "Ingress", "Model", "Runtime", "HighLoop", "TaskContext", "VisualBinding", "RegionBinding", "SpatialSolver"]
        subprocess.run([
            "swiftc", "-swift-version", "5", "-target", "arm64-apple-macosx12.0",
            "-D", "MIMI_REALTIME", "-D", "MIMI_FRAME_TESTS", "-D", "MIMI_PIPELINE_LOOPBACK",
            *(f"mac/Realtime/{name}.swift" for name in sources),
            "mac/RealtimeTests/PipelineTests.swift", "-o", str(binary),
        ], check=True, cwd=Path(__file__).resolve().parents[2])
        output = (args.out or Path(tmp) / "traces").resolve()
        output.mkdir(parents=True, exist_ok=False)
        for index in range(args.runs):
            modes = [False] if args.paired_tail_ms is None else [False, True][::1 if index % 2 == 0 else -1]
            for marked in modes:
                prefix = "marked" if marked else "fixture"
                stats = await observe(binary, output / f"{prefix}-{index}.json", marked, args.paired_tail_ms)
                print(json.dumps(dict(run=index + 1, transport="loopback", marked=marked,
                                      tail_ms=args.paired_tail_ms, **stats)), flush=True)


if __name__ == "__main__":
    asyncio.run(main())
