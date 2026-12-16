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


async def observe(binary, trace):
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
            item = dict(type="function_call", call_id=f"call_{index}", name="click",
                        arguments=json.dumps(dict(x=20 if index == 1 else 80, y=16)))
            output.append(item)
            await send(dict(type="response.output_item.done", output_index=0, item=item))
            if index == 1:
                # Only Swift can release this, after actually processing reply 2.
                await release.wait()
        await send(dict(type="response.completed", response=dict(status="completed", output=output)))
        return response

    app = web.Application()
    app.router.add_post("/responses", stream)
    async with TestServer(app, host="127.0.0.1") as server:
        env = dict(os.environ, MIMI_FIXTURE_PORT=str(server.port), MIMI_OFFLINE_TRACE=str(trace))
        proc = await asyncio.create_subprocess_exec(str(binary), env=env, stdout=asyncio.subprocess.PIPE)
        try:
            async with asyncio.timeout(15):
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
    if (stats["violations"] or stats["successor_responses_before_both"] != 1
            or stats["successor_sends_before_both"] != 1):
        raise RuntimeError(f"missing or unsafe overlap evidence: {stats}")
    return stats


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runs", type=int, default=1)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("expected a positive run count")
    with tempfile.TemporaryDirectory() as tmp:
        binary = Path(tmp) / "PipelineProbe"
        sources = ["ToolCalls", "Surface", "Ingress", "Model", "Runtime", "HighLoop"]
        subprocess.run([
            "swiftc", "-swift-version", "5", "-target", "arm64-apple-macosx12.0",
            "-D", "MIMI_REALTIME", "-D", "MIMI_FRAME_TESTS", "-D", "MIMI_PIPELINE_LOOPBACK",
            *(f"mac/Realtime/{name}.swift" for name in sources),
            "mac/RealtimeTests/PipelineTests.swift", "-o", str(binary),
        ], check=True, cwd=Path(__file__).resolve().parents[2])
        output = (args.out or Path(tmp) / "traces").resolve()
        output.mkdir(parents=True, exist_ok=False)
        for index in range(args.runs):
            stats = await observe(binary, output / f"fixture-{index}.json")
            print(json.dumps(dict(run=index + 1, transport="loopback", **stats)))


if __name__ == "__main__":
    asyncio.run(main())
