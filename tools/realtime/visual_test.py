"""Opt-in native Mac visual benchmark. The model never receives the target index."""

import asyncio
import base64
import json
import statistics
import subprocess
import time
from pathlib import Path

import httpx
from deploy.mimi_cli.native_gui_runtime import CuaDriverStdioTransport

from .desktop import Desktop, Frame, MacWindow
from .dispatch import DeepSeek, parse

GOAL = "Click the center of the single bright blue square on this 16 by 16 grid. Output a click in image pixel coordinates."
SIDE = 640


class Direct(CuaDriverStdioTransport):
    def _build_mcp_command(self, contract):
        return [self.binary, "mcp", "--direct"]


def transport(env, sid):
    binary = Path.home() / "Library/Application Support/Mimi/runtime/bin/cua-driver"
    driver = Direct(str(binary), driver_session_id=sid)
    driver.start()
    return driver


def record(file, kind, **data):
    file.write(json.dumps(dict(kind=kind, at=time.monotonic(), **data)) + "\n")
    file.flush()


async def run_live(key, log, root=None):
    """A single local caller, limited to this exercise, in the key-owning terminal."""
    endpoint = log.parent / "visual-ipc" / "model.sock"
    endpoint.parent.mkdir(mode=0o700, exist_ok=True)
    done = asyncio.Event()
    active = False
    model = DeepSeek(key)

    batches = 0

    async def handle(reader, writer):
        nonlocal active, batches
        if active:
            writer.close()
            return
        active = True
        batches += 1
        try:
            with log.open("a") as events:
                record(events, "attempt", number=batches)
                for i in range(160):
                    data = await asyncio.wait_for(reader.readline(), timeout=90)
                    if not data:
                        break
                    frame = Frame(data.decode().strip(), (SIDE, SIDE), "")
                    if not frame.uri.startswith("data:image/png;base64,"):
                        raise ValueError("expected PNG")
                    start = time.monotonic()
                    marks = {}

                    def mark(name, marks=marks):
                        marks[name] = time.monotonic()

                    try:
                        action = await asyncio.wait_for(
                            model.decide(GOAL, frame, [], mark), timeout=12
                        )
                        record(
                            events,
                            "model",
                            index=i,
                            start=start,
                            **marks,
                            op=action["op"],
                        )
                    except (
                        TimeoutError,
                        ValueError,
                        TypeError,
                        httpx.HTTPError,
                    ) as exc:
                        record(events, "error", index=i, reason=type(exc).__name__)
                        action = {"op": "stop"}
                    writer.write(json.dumps(action).encode() + b"\n")
                    await writer.drain()
        finally:
            writer.close()
            active = False
            score = log.parent / "mimi-board.jsonl"
            if batches >= 3 or (
                score.exists()
                and any(e["kind"] == "complete" for e in read_events(score))
            ):
                done.set()

    try:
        async with await asyncio.start_unix_server(handle, endpoint, limit=1024 * 1024):
            print("就绪，正在等待靶场连接。", flush=True)
            await asyncio.wait_for(done.wait(), 600)
    finally:
        await model.close()
        endpoint.unlink(missing_ok=True)
    print("视觉测试结束。", flush=True)


def spawn(binary, seed, out, overlay=False):
    args = [str(binary), str(seed)]
    if overlay:
        args.append(str(Path(__file__).resolve().parents[2]))
    return subprocess.Popen(args, stdout=out)


def read_events(path):
    return [
        json.loads(l)
        for l in path.read_text().splitlines(keepends=True)
        if l.endswith("\n")
    ]


def summarize(events):
    if not events or events[-1]["kind"] != "complete":
        raise ValueError("no complete 60-second run")
    visible = {}
    values = []
    misses = 0
    matched = set()
    for e in events:
        if e["kind"] == "visible":
            visible[e["turn"]] = e["shown"]
        if e["kind"] != "down" or e["turn"] == 0:
            continue
        i = e["turn"]
        if not e["correct"]:
            misses += 1
            continue
        if (
            i in matched
            or i not in visible
            or visible[i] != e["shown"]
            or e["down"] < visible[i]
            or e["down"] >= events[-1]["deadline"]
        ):
            raise ValueError("invalid presentation or hit")
        matched.add(i)
        values.append((e["down"] - visible[i]) * 1000)
    if (
        matched != set(range(1, len(values) + 1))
        or events[-1]["hits"] != len(values)
        or abs(events[-1]["deadline"] - visible[1] - 60) > 0.0001
        or events[-1]["misses"] != misses
    ):
        raise ValueError("counter mismatch")
    return {
        "hits": len(values),
        "misses": misses,
        "mean_ms": statistics.mean(values) if values else None,
        "median_ms": statistics.median(values) if values else None,
        "p95_ms": sorted(values)[(95 * len(values) - 1) // 100] if values else None,
        "unfinished": len([i for i in visible if i > 0 and i not in matched]),
    }


def image_frame(desktop):
    from io import BytesIO

    from PIL import Image

    frame = desktop.capture()
    if frame.size not in ((SIDE, SIDE), (SIDE * 2, SIDE * 2)):
        raise ValueError("unexpected test window")
    with Image.open(BytesIO(base64.b64decode(frame.uri.split(",", 1)[1]))) as image:
        out = BytesIO()
        image.convert("RGB").resize((SIDE, SIDE), Image.Resampling.BILINEAR).save(
            out, format="PNG", compress_level=1
        )
    return frame, "data:image/png;base64," + base64.b64encode(out.getvalue()).decode()


async def measure(binary, seed, outdir, overlay=False):
    """Poll the real window. Only lifecycle information crosses from the scorer."""
    score = outdir / "mimi-board.jsonl"
    with score.open("x") as file, (outdir / "actions.jsonl").open("x") as log:
        proc = spawn(binary, seed, file, overlay)
        driver = writer = None
        try:
            async with asyncio.timeout(15):
                while not any(e["kind"] == "visible" for e in read_events(score)):
                    await asyncio.sleep(0.02)
            ready = next(e for e in read_events(score) if e["kind"] == "ready")
            if ready["pid"] != proc.pid or ready["points"] != SIDE:
                raise RuntimeError("target mismatch")
            driver = MacWindow(proc.pid, ready["window"])
            driver.runtime.register_environment_transport("env:host:local", transport)
            desktop = Desktop(driver)
            reader, writer = await asyncio.open_unix_connection(
                outdir / "visual-ipc/model.sock"
            )
            previous = None
            for i in range(160):
                if proc.poll() is not None:
                    break
                record(log, "capture", index=i)
                frame, uri = image_frame(desktop)
                if frame.digest == previous:
                    await asyncio.sleep(0.05)
                    frame, uri = image_frame(desktop)
                previous = frame.digest
                if read_events(score)[-1]["kind"] in ("complete", "aborted", "expired"):
                    break
                record(log, "request", index=i)
                writer.write(uri.encode() + b"\n")
                await writer.drain()
                raw = await asyncio.wait_for(reader.readline(), timeout=20)
                if not raw:
                    break
                action = parse(raw, (SIDE, SIDE))
                record(log, "response", index=i, action=action)
                if proc.poll() is not None or read_events(score)[-1]["kind"] in (
                    "complete",
                    "aborted",
                    "expired",
                ):
                    break
                if action["op"] != "click":
                    await asyncio.sleep(0.08)
                    continue
                if desktop.capture().digest != frame.digest:
                    record(log, "stale", index=i)
                    continue
                ratio = frame.size[0] // SIDE
                if proc.poll() is not None:
                    break
                record(log, "dispatch", index=i)
                desktop.act(
                    {"op": "click", "x": action["x"] * ratio, "y": action["y"] * ratio}
                )
                record(log, "returned", index=i)
        finally:
            if writer:
                writer.close()
            if driver:
                driver.close()
            if proc.poll() is None:
                proc.terminate()
            proc.wait(timeout=5)
    print(json.dumps(summarize(read_events(score))))


if __name__ == "__main__":
    import argparse
    import getpass
    import sys

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--serve",
        action="store_true",
        help="run private inference transport in a separate terminal",
    )
    parser.add_argument(
        "--summary", type=Path, help="summarize existing board events offline"
    )
    parser.add_argument("--overlay", action="store_true")
    parser.add_argument("--target", type=Path)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--seed", type=int)
    args = parser.parse_args()
    if args.summary:
        print(json.dumps(summarize(read_events(args.summary))))
    elif not args.out:
        parser.error("--out required")
    elif args.serve:
        args.out.mkdir(mode=0o700, parents=True, exist_ok=True)
        if not sys.stdin.isatty():
            parser.error("interactive terminal required")
        asyncio.run(
            run_live(
                getpass.getpass("DeepSeek API Key: ").strip(),
                args.out / "visual-live.jsonl",
            )
        )
    elif args.target and args.seed is not None:
        asyncio.run(measure(args.target, args.seed, args.out, args.overlay))
    else:
        parser.error("provide --target and --seed")
