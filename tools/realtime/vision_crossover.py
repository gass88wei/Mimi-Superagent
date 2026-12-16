"""Python 3.11+, macOS 14 arm64. From the repository root:

PYTHONPATH=backend:. python3 -m tools.realtime.vision_crossover --seeds 11 22 33 44
Append --execute --target /absolute/MimiTarget --app /absolute/Mimi --out /new/path
for paid trials in a prepared visual_test environment. Enter one key at the TTY.
Each seed runs all four arms once. A/C retain measure's 160 iterations,
B/D retain native_trials' 90 s / 240 action limits. No retries.
A/B still differ in capture, transport (B uses URLSession) and runtime.
C/D use the default V2 prompt. C decodes baseline PNG before ingress and
cannot preencode or confirm posted clicks, so both disable click history.
Only the harness reads board lifecycle/results. The C bridge receives only
the key and current PNG lines, with a fresh process per trial.
"""
import argparse
import asyncio
import getpass
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from . import native_trials

ROOT = Path(__file__).resolve().parents[2]
ARMS = {
    "A": "visual_test.measure + run_live, 640 PNG",
    "B": "new runtime, legacy37 640 PNG, URLSession and native capture",
    "C": "visual_test.measure + Swift RTModel, V2 544 JPEG85, no preencoding/history",
    "D": "new runtime, V2 544 JPEG85, preencoding on, no history",
}


def preset(arm):
    settings = dict(POLICY="full", API="chat", DETAIL="auto", TOKENS="256",
                    GRAMMAR="json", STREAM="1", PREENCODE="1" if arm == "D" else "0")
    if arm == "B":
        settings.update(WIRE="legacy37", FORMAT="png", EDGE="640")
    elif arm in ("C", "D"):
        settings.update(FORMAT="jpeg", EDGE="544", QUALITY="85", HISTORY="0")
    else:
        raise ValueError("no Swift preset for arm")
    return {"MIMI_RT_" + k: v for k, v in settings.items()}


def schedule(seeds):
    if not 1 <= len(seeds) <= 10 or len(set(seeds)) != len(seeds) or any(
        type(s) is not int or not 0 <= s < 2**64 for s in seeds
    ):
        raise ValueError("expected 1..10 distinct UInt64 seeds")
    # Balanced order and first-order carryover over each four seeds.
    orders = ("ABDC", "BCAD", "CDBA", "DACB")
    return [(s, arm) for i, s in enumerate(seeds) for arm in orders[i % 4]]


def compile_bridge(folder):
    binary = folder / "bridge"
    subprocess.run([
        "swiftc", "-O", "-swift-version", "5", "-target", "arm64-apple-macosx12.0",
        "-module-cache-path", folder / "cache", "-D", "MIMI_FRAME_TESTS",
        "-D", "MIMI_REALTIME", "mac/Realtime/Surface.swift", "mac/Realtime/Ingress.swift",
        "mac/Realtime/Model.swift", "mac/RealtimeTests/VisionBridge.swift", "-o", binary,
    ], cwd=ROOT, check=True, timeout=180)
    return binary


async def relay(reader, writer, proc, parse):
    try:
        for _ in range(160):
            line = await reader.readline()
            if not line:
                return
            if not line.startswith(b"data:image/png;base64,") or not line.endswith(b"\n"):
                raise ValueError("expected PNG line")
            proc.stdin.write(line)
            await proc.stdin.drain()
            raw = await asyncio.wait_for(proc.stdout.readline(), 16)
            action = parse(raw, (640, 640))
            if action["op"] not in ("click", "done", "stop"):
                raise ValueError("invalid operation")
            writer.write(json.dumps(action).encode() + b"\n")
            await writer.drain()
    finally:
        writer.close()


async def serve_bridge(binary, key, endpoint, parse):
    endpoint.parent.mkdir(mode=0o700)
    proc = await asyncio.create_subprocess_exec(
        binary, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.DEVNULL, env=preset("C"), limit=4096,
    )
    connection = asyncio.get_running_loop().create_future()

    def accept(reader, writer):
        if connection.done():
            writer.close()
        else:
            connection.set_result((reader, writer))

    try:
        proc.stdin.write((key + "\n").encode("ascii"))
        await proc.stdin.drain()
        async with await asyncio.start_unix_server(accept, endpoint, limit=2**20):
            reader, writer = await connection
            await relay(reader, writer, proc, parse)
    finally:
        endpoint.unlink(missing_ok=True)
        proc.stdin.close()
        await native_trials.shutdown(proc)


async def visual(arm, seed, target, folder, key, bridge, baseline):
    # Darwin sun_path has 104 bytes including the terminator. Both ends
    # derive the socket from the same folder, including baseline run_live.
    if len(os.fsencode(folder.absolute() / "visual-ipc/model.sock")) >= 104:
        with tempfile.TemporaryDirectory(dir="/tmp") as short:
            return await _visual(arm, seed, target, Path(short), key, bridge, baseline)
    return await _visual(arm, seed, target, folder, key, bridge, baseline)


async def _visual(arm, seed, target, folder, key, bridge, baseline):
    endpoint = folder / "visual-ipc/model.sock"
    log = folder / "visual-live.jsonl"
    server = asyncio.create_task(
        baseline.run_live(key, log) if arm == "A"
        else serve_bridge(bridge, key, endpoint, baseline.parse)
    )
    try:
        async with asyncio.timeout(10):
            while not endpoint.is_socket():
                if server.done():
                    await server
                    raise RuntimeError("server exited")
                await asyncio.sleep(.01)
        await baseline.measure(target, seed, folder)
        if arm == "C" or server.done():
            await server
        if arm == "A" and any(e["kind"] == "error" for e in baseline.read_events(log)):
            raise RuntimeError("baseline model error")
        score = baseline.summarize(baseline.read_events(folder / "mimi-board.jsonl"))
        return dict(score, status="PASS" if score["hits"] else "FAIL")
    finally:
        server.cancel()
        await asyncio.gather(server, return_exceptions=True)


async def trial(arm, seed, args, folder, key, bridge, baseline):
    async with asyncio.timeout(130):
        if arm in "BD":
            rows = await native_trials.run_trials(
                key, args.app, args.target, folder, [seed], overrides=preset(arm)
            )
            if len(rows) != 1 or rows[0]["seed"] != seed:
                raise ValueError("unpaired result")
            return rows[0]
        return await visual(arm, seed, args.target, folder, key, bridge, baseline)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--execute", action="store_true")
    parser.add_argument("--seeds", nargs="+", type=int, required=True)
    for name in ("target", "app", "out"):
        parser.add_argument("--" + name, type=Path)
    args = parser.parse_args()
    try:
        plan = schedule(args.seeds)
    except ValueError as exc:
        parser.error(str(exc))
    manifest = dict(arms=ARMS, order=plan, settings={a: preset(a) for a in "BCD"})
    print(json.dumps(manifest), flush=True)
    if not args.execute:
        return 0
    if not sys.stdin.isatty() or not args.out or args.out.exists() or not all(
        p and p.is_absolute() and p.is_file() and os.access(p, os.X_OK)
        for p in (args.target, args.app)
    ):
        parser.error("TTY, new output directory and absolute executable paths required")
    from . import visual_test
    with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
        bridge = compile_bridge(Path(tmp))
        key = getpass.getpass("DeepSeek API Key: ")
        if not 1 <= len(key) <= 512 or not all(33 <= ord(c) <= 126 for c in key):
            parser.error("invalid key")
        args.out.mkdir(mode=0o700, parents=True)
        (args.out / "plan.json").write_text(json.dumps(manifest, indent=2))
        with (args.out / "results.jsonl").open("x") as output:
            for seed, arm in plan:
                folder = Path(tmp) / f"{seed}-{arm}"
                folder.mkdir(mode=0o700)
                try:
                    # Isolate baseline connection handlers and reap them between arms.
                    result = asyncio.run(trial(arm, seed, args, folder, key, bridge, visual_test))
                except Exception as exc:
                    result = dict(status="FAIL", error=type(exc).__name__)
                row = dict(result, seed=seed, arm=arm)
                encoded = json.dumps(row, allow_nan=False)
                print(encoded, file=output, flush=True)
                print(encoded, flush=True)
                if row["status"] != "PASS":
                    return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
