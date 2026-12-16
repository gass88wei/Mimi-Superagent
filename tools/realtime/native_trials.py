"""Run from repo root with PYTHONPATH=backend:. python -m tools.realtime.native_trials
--app /absolute/Mimi --target /absolute/MimiTarget --out results --seeds 11 22 33
Supply one key line on stdin. Round directories are exclusive.
"""

import argparse
import asyncio
import ctypes
import getpass
import itertools
import json
import math
import os
import statistics
import sys
import time
from collections import defaultdict
from pathlib import Path

from .visual_test import summarize

MARKS = [
    "encode_start",
    "encode_end",
    "request",
    "upload_end",
    "headers",
    "first_token",
    "parsed",
]
FIELDS = set(
    MARKS
    + ["seq", "at", "shown", "received", "x", "y", "down", "connection_reused", "proxy"]
)
COUNTERS = [
    "request_bytes",
    "response_bytes",
    "image_bytes",
    "encoded_bytes",
    "prompt_cache_hit_tokens",
    "prompt_cache_miss_tokens",
]
VISUAL = ("visual_feedback_observed", "visual_feedback_unknown")
NETWORK = [
    "connection_reused",
    "proxy",
    "dns_ms",
    "connect_ms",
    "tls_ms",
    "request_send_ms",
    "ttfb_ms",
    "transaction_ms",
]
GROUPED = {"network", "frame", "decision", "post", "receipt"}
EXTRA = set(VISUAL) | {
    "request_started",
    "authorized",
    "feedback",
    "cancellation",
    "stale",
    "first_token",
    "intent",
    "stopped",
}
BOARD = [
    "overlay",
    "overlay_error",
    "ready",
    "visible",
    "down",
    "complete",
    "aborted",
    "expired",
    "missing_window",
    "capture_error",
    "no_frame",
]


def clean(event, board=False):
    kind = event["kind"]
    if kind not in (BOARD if board else GROUPED | EXTRA):
        if board or not isinstance(kind, str):
            raise ValueError("unexpected event")
        return None
    fields = FIELDS.union(
        a + "_ms"
        for a in (
            "encode",
            "upload",
            "headers",
            "first_token",
            "parse",
            "request",
            "total",
            "dns",
            "connect",
            "tls",
            "ttft",
        )
    )
    if kind == "network":
        fields = {"seq", "at", *NETWORK}
    else:
        fields.update(("model_ms", "decode_ms"))
    fields.update(
        [
            "state_version",
            "intent_version",
            "frame_seq",
            "width",
            "height",
            "server_created",
            "model_mismatch",
        ]
    )
    if not board:
        fields.update(COUNTERS)
    if board:
        fields = fields.union(
            [
                "pid",
                "window",
                "points",
                "pixels",
                "turn",
                "requested",
                "target",
                "input",
                "hits",
                "misses",
                "deadline",
            ]
        )
    row = {"kind": kind}
    for name in fields.intersection(event):
        value = event[name]
        if value is None and name in COUNTERS:
            continue
        if type(value) not in (int, float) or not math.isfinite(value):
            raise ValueError("invalid number")
        row[name] = value
    for name in (
        ("correct",)
        if board
        else ("ok", "provisional", "duplicate", "target_changed", *VISUAL)
    ):
        if name in event and type(event[name]) is bool:
            row[name] = event[name]
    if kind == "stopped":
        row["reason"] = (
            event.get("reason")
            if event.get("reason")
            in (
                "deadline",
                "limit",
                "done",
                "stop",
                "takeover",
                "target_closed",
                "cancelled",
                "cancel",
                "product_code",
                "invalid_limits",
                "invalid_decision",
                "invalid_point",
                "declined",
                "model_failed",
                "post_failed",
                "capture_failed",
                "monitor_lost",
                "target_lost",
                "capture_error",
            )
            else "redacted"
        )
    if "at" not in row:
        raise ValueError("missing timestamp")
    return row


def metrics(board, runtime):
    score = summarize(board)
    total = score["hits"] + score["misses"]
    score["accuracy"] = score["hits"] / total if total else None
    total += score["unfinished"]
    score["accuracy_including_unfinished"] = score["hits"] / total if total else None
    start = board[-1]["deadline"] - 60
    end = board[-1]["deadline"]
    groups = defaultdict(dict)
    starts, stale, cancelled = {}, set(), set()
    for row in runtime:
        kind = row["kind"]
        if kind not in GROUPED:
            identity = row.get("seq", (row.get("intent_version"), row["at"]))
            if kind == "request_started":
                starts.setdefault(identity, row["at"])
            elif kind == "stale":
                stale.add(identity)
            elif kind == "cancellation":
                cancelled.add(identity)
            continue
        group = groups[kind]
        seq = row["seq"]
        if seq in group and group[seq] != row:
            raise ValueError("conflicting sequence")
        group[seq] = row
    # Legacy decisions carry a later transport timestamp for the same start.
    requests = {
        seq: row["request"]
        for seq, row in groups["decision"].items()
        if "request" in row
    }
    requests.update(starts)
    scored = {seq for seq, at in requests.items() if start <= at < end}
    posts = {seq for seq, row in groups["post"].items() if start <= row["at"] < end}
    missing = len(posts - groups["receipt"].keys())
    failed = sum(
        not groups["receipt"][seq]["ok"] for seq in posts & groups["receipt"].keys()
    )
    samples = defaultdict(list)

    connections = []
    clicks = {}
    decisions = []
    pending = []

    def span(a, b, data):
        if a in data and b in data and start <= data[a] <= data[b]:
            samples[a + "_to_" + b].append((data[b] - data[a]) * 1000)

    timed = ((k, v) for k, v in groups["decision"].items() if "request" in v)
    ordered = sorted(timed, key=lambda pair: pair[1]["request"])
    overlap = eligible = 0
    for i, (seq, decision) in enumerate(ordered):
        if seq not in scored:
            continue
        frame = groups["frame"].get(seq, {})
        if (
            frame.get("shown", start) < start
            or decision.get("encode_start", start) < start
        ):
            continue
        decisions.append(
            (seq, decision.get("encode_start", decision["request"]), decision["at"])
        )
        network = {
            k: v
            for source in (decision, groups["network"].get(seq, {}))
            for k, v in source.items()
            if k in NETWORK
        }
        connections.append(network)
        for name, value in network.items():
            if name.endswith("_ms"):
                samples[name[:-3]].append(value)
        for name in (
            "encode",
            "upload",
            "headers",
            "first_token",
            "parse",
            "request",
            "total",
            "ttft",
            "model",
            "decode",
        ):
            if name + "_ms" in decision:
                samples[name].append(decision[name + "_ms"])
        data = {**frame, **decision, "decision": decision["at"]}
        chain = ["shown", "received", *MARKS, "decision", "post", "down", "receipt"]
        if seq in groups["post"]:
            data["post"] = groups["post"][seq]["at"]
            receipt = groups["receipt"].get(seq)
            if receipt:
                pending.append((seq, data["post"], receipt["at"]))
            if receipt and receipt["ok"]:
                data["receipt"] = receipt["at"]
                if "down" in receipt:
                    data["down"] = receipt["down"]
                    clicks[seq] = (data, groups["post"][seq], network)
                if i + 1 < len(ordered):
                    nxt = ordered[i + 1][1]["request"]
                    if data["post"] <= nxt < end:
                        eligible += 1
                        overlap += int(nxt < receipt["at"])
                        span("post", "next_request", dict(data, next_request=nxt))
        for a, b in itertools.pairwise(chain):
            span(a, b, data)
        span("request", "parsed", data)
        span("shown", "down", data)

    def concurrent(intervals):
        return sum(
            any(
                other != seq and lo <= frame["received"] < hi
                for other, lo, hi in intervals
            )
            for seq, frame in groups["frame"].items()
            if start <= frame.get("received", -1) < end
            and frame.get("shown", start) >= start
        )

    hits = []
    visible = {r["turn"]: r["shown"] for r in board if r["kind"] == "visible"}
    for row in board:
        if row["kind"] != "down" or row["turn"] <= 0:
            continue
        span("input", "down", row)
        if not row["correct"]:
            continue
        shown = visible[row["turn"]]
        hit = {"turn": row["turn"], "seq": None, "segments_ms": None}
        hits.append(hit)
        # CGEvent is constructed before dispatch. Its input timestamp can
        # precede runtime down. Require a unique point within the turn.
        matches = []
        for seq, (data, post, network) in clicks.items():
            if not shown <= data["post"] <= data["down"] <= row["down"]:
                continue
            if "input" in row and not data["post"] <= row["input"] <= row["down"]:
                continue
            if all(
                k in post and k in row and abs(post[k] + 0.5 - row[k]) <= 1
                for k in ("x", "y")
            ):
                matches.append(seq)
        if len(matches) != 1:
            continue
        seq = matches[0]
        data, _, network = clicks[seq]
        marks = dict(data, visible=shown, board_down=row["down"])
        if marks.get("shown", -1) < shown:
            marks.pop("shown", None)
            marks.pop("received", None)
        chain = [
            "visible",
            "shown",
            "received",
            *MARKS,
            "decision",
            "post",
            "down",
            "receipt",
        ]
        parts = {
            "body_upload": network.get("request_send_ms"),
            "ttfb": network.get("ttfb_ms"),
        }
        for a, b in [
            *itertools.pairwise(chain),
            ("request", "parsed"),
            ("down", "board_down"),
            ("visible", "board_down"),
            ("upload_end", "first_token"),
        ]:
            value = None
            if a in marks and b in marks and shown <= marks[a] <= marks[b]:
                value = (marks[b] - marks[a]) * 1000
            parts[a + "_to_" + b] = value
        # Signed because the board callback can precede completion.
        parts["board_down_minus_receipt"] = (row["down"] - data["receipt"]) * 1000
        hit.update(seq=seq, segments_ms=parts)
        for name, value in parts.items():
            if value is not None:
                samples["hit_" + name].append(value)

    connection = {
        k: {
            "observed": sum(k in c for c in connections),
            "count": sum(c.get(k) == 1 for c in connections),
        }
        for k in ("connection_reused", "proxy")
    }
    for k in NETWORK[2:]:
        values = [c[k] for c in connections if k in c]
        connection[k] = {
            "n": len(values),
            "mean": statistics.mean(values) if values else None,
        }
    for name in COUNTERS:
        values = []
        for seq in scored:
            value = (
                groups["network"]
                .get(seq, {})
                .get(name, groups["decision"].get(seq, {}).get(name))
            )
            if value is not None and value >= 0:
                values.append(value)
        connection[name] = {
            "n": len(values),
            "mean": statistics.mean(values) if values else None,
            "total": sum(values) if values else None,
            "expected": len(scored),
            "coverage": len(values) / len(scored) if scored else None,
        }
    return dict(
        score,
        unique_requests=len(requests),
        unique_starts=len(starts),
        cancelled=len(cancelled),
        stale=len(stale),
        stale_reject_rate=len(stale.intersection(requests)) / len(requests)
        if requests
        else None,
        scored_requests=len(scored),
        connection=connection,
        per_hit=hits,
        frames_during_decision=concurrent(decisions),
        frames_during_pending_receipt=concurrent(pending),
        receipt_overlap=overlap,
        receipt_pairs=eligible,
        missing_receipts=missing,
        failed_receipts=failed,
        segments_ms={
            k: {
                "n": len(v),
                "mean": statistics.mean(v),
                "median": statistics.median(v),
                "p95": sorted(v)[math.ceil(0.95 * len(v)) - 1],
            }
            for k, v in samples.items()
        },
    )


def task_reader():
    """Darwin PROC_PIDTASKINFO only. No command line or environment access."""
    if sys.platform != "darwin":
        return None
    try:
        scale = (ctypes.c_uint32 * 2)()
        if ctypes.CDLL(None).mach_timebase_info(scale) or not all(scale):
            return None
        info = ctypes.CDLL("/usr/lib/libproc.dylib").proc_pidinfo
    except (OSError, AttributeError):
        return None
    info.argtypes = [
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_uint64,
        ctypes.c_void_p,
        ctypes.c_int,
    ]
    # proc_taskinfo starts with virtual size, RSS, total user/system Mach ticks.
    buf = (ctypes.c_uint64 * 12)()

    def read(pid):
        size = ctypes.sizeof(buf)
        if info(pid, 4, 0, buf, size) == size:
            return (buf[2] + buf[3]) * scale[0] // scale[1], buf[1]
        return None

    return read


async def observe(proc, samples):
    read = task_reader()
    if read is None:
        return
    while proc.returncode is None:
        value = read(proc.pid)
        if value is not None:
            samples.append((time.monotonic(), *value))
        await asyncio.sleep(0.25)


def process_metrics(samples, deadline):
    # CACurrentMediaTime and Darwin monotonic both use mach_absolute_time.
    rows = [r for r in samples if deadline - 60 <= r[0] <= deadline]
    seconds = cpu = None
    if len(rows) >= 2:
        seconds = rows[-1][0] - rows[0][0]
        delta = rows[-1][1] - rows[0][1]
        if seconds > 0 and delta >= 0:
            cpu = delta / 1e9 / seconds * 100  # one fully occupied core = 100%
    return {
        "samples": len(rows),
        "observed_seconds": seconds,
        "cpu_percent": cpu,
        "peak_rss_bytes": max((r[2] for r in rows), default=None),
    }


class RoundFailure(Exception):
    """Only fixed diagnostic labels, never child output."""


async def shutdown(proc):
    if proc.returncode is None:
        try:
            proc.terminate()
            await asyncio.wait_for(proc.wait(), 2)
        except TimeoutError:
            try:
                proc.kill()
            except ProcessLookupError:
                pass
        except ProcessLookupError:
            pass
    await proc.wait()


async def trial(key, app, target, folder, seed):
    env = dict(os.environ)
    env.pop("DEEPSEEK_API_KEY", None)
    processes = []
    board, runtime = [], []
    tasks = []
    usage = []

    async def launch(*args, stdin):
        proc = await asyncio.create_subprocess_exec(
            *args,
            stdin=stdin,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL,
            env=env,
        )
        processes.append(proc)
        return proc

    async def read(proc, rows, file, until):
        while line := await proc.stdout.readline():
            row = clean(json.loads(line), rows is board)
            if row is None:
                continue
            encoded = json.dumps(row, separators=(",", ":"))
            if key in encoded:
                raise ValueError("unsafe output")
            file.write(encoded + "\n")
            file.flush()
            rows.append(row)
            if row["kind"] == until:
                return
            if rows is board and row["kind"] not in (
                "overlay",
                "ready",
                "visible",
                "down",
            ):
                raise RoundFailure("board " + row["kind"])
        if until:
            raise RoundFailure("board early EOF")

    try:
        with (
            (folder / "board.jsonl").open("x") as bf,
            (folder / "runtime.jsonl").open("x") as rf,
        ):
            try:
                target_proc = await launch(
                    str(target), str(seed), stdin=asyncio.subprocess.DEVNULL
                )
                async with asyncio.timeout(20):
                    await read(target_proc, board, bf, "visible")
            except TimeoutError:
                raise RoundFailure("board startup timeout") from None
            except OSError:
                raise RoundFailure("board launch failed") from None
            except (ValueError, KeyError, TypeError):
                raise RoundFailure("board invalid event") from None
            ready = next((r for r in board if r["kind"] == "ready"), {})
            if (
                ready.get("pid") != target_proc.pid
                or target_proc.returncode is not None
                or ready.get("window", 0) <= 0
                or board[-1]["turn"] != 0
            ):
                raise RoundFailure("board binding")
            mimi = await launch(
                str(app),
                "--realtime-native",
                "--pid",
                str(target_proc.pid),
                "--window",
                str(ready["window"]),
                "--seconds",
                "90",
                "--limit",
                "240",
                "--key-stdin",
                "--benchmark-grid",
                stdin=asyncio.subprocess.PIPE,
            )
            observer = asyncio.create_task(observe(mimi, usage))
            tasks.append(observer)
            mimi.stdin.write((key + "\n").encode())
            await mimi.stdin.drain()
            mimi.stdin.close()
            scored = asyncio.create_task(read(target_proc, board, bf, "complete"))
            logged = asyncio.create_task(read(mimi, runtime, rf, None))
            tasks.extend([scored, logged])
            done, _ = await asyncio.wait(
                [scored, logged], return_when=asyncio.FIRST_COMPLETED
            )
            for task in done:
                task.result()
            if scored not in done:
                reason = next(
                    (r["reason"] for r in runtime if r["kind"] == "stopped"), "unknown"
                )
                raise RoundFailure("runtime ended early " + reason)
            observer.cancel()
            await shutdown(mimi)
            processes.remove(mimi)
            await logged
            reason = next(
                (r["reason"] for r in runtime if r["kind"] == "stopped"), "unknown"
            )
            if any(
                r["kind"] == "stopped" and r["at"] < board[-1]["deadline"]
                for r in runtime
            ):
                raise RoundFailure("premature stop " + reason)
            result = metrics(board, runtime)
            result["process"] = process_metrics(usage, board[-1]["deadline"])
            if not result["unique_requests"] or not any(
                r["kind"] == "receipt" and r["ok"] for r in runtime
            ):
                raise RoundFailure("no native click evidence")
            return result
    finally:
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        await asyncio.gather(*(shutdown(proc) for proc in processes))


async def run_trials(key: str, app: Path, target: Path, out: Path, seeds: list[int]):
    if not key.strip() or len(key.splitlines()) != 1 or key != key.strip():
        raise ValueError("expected one key")
    if not seeds or any(not 0 <= seed < 2**64 for seed in seeds):
        raise ValueError("expected UInt64 seeds")
    for binary in (app, target):
        if (
            not binary.is_absolute()
            or not binary.is_file()
            or not os.access(binary, os.X_OK)
        ):
            label = "board" if binary == target else "app"
            return [
                {
                    "seed": seeds[0],
                    "status": "FAIL",
                    "error": label + " executable unavailable",
                }
            ]
    results = []
    for index, seed in enumerate(seeds, 1):
        folder = out / f"round-{index}"
        folder.mkdir(parents=True, exist_ok=False)
        try:
            async with asyncio.timeout(120):
                summary = await trial(key, app, target, folder, seed)
            summary["status"] = "PASS"
        except RoundFailure as exc:
            summary = {"status": "FAIL", "error": str(exc)}
        except Exception as exc:  # noqa: BLE001 - Record only the exception type and stop without retry.
            summary = {"status": "FAIL", "error": type(exc).__name__}
        summary["seed"] = seed
        (folder / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
        results.append(summary)
        if summary["status"] == "FAIL":
            break  # Never restart after possible user takeover.
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("app", "target", "out"):
        parser.add_argument("--" + name, required=True, type=Path)
    parser.add_argument("--seeds", nargs="+", type=int, required=True)
    args = parser.parse_args()
    key = (
        getpass.getpass() if sys.stdin.isatty() else sys.stdin.readline().rstrip("\r\n")
    )
    results = asyncio.run(run_trials(key, **vars(args)))
    print(json.dumps(results))
    return int(any(r["status"] != "PASS" for r in results))


if __name__ == "__main__":
    sys.exit(main())
