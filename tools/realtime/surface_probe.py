"""Coordinator acceptance: python3 tools/realtime/surface_probe.py --out FOLDER

Leave input idle. Exit 0 requires ten acknowledged transitions with PNG timings.
The 15 s deadline covers both processes together after compilation.
"""
import argparse
import json
import math
import signal
import subprocess
import tempfile
from pathlib import Path


def summarize(events, reason):
    frames = {e["seq"]: e for e in events if e["kind"] == "frame"}
    by_id = {(e["kind"], e["id"]): e for e in events if "id" in e}
    actions = []
    for i in range(1, 11):
        try:
            src = frames[by_id["selected", i - 1]["seq"]]
            dst = frames[by_id["selected", i]["seq"]]
            post = by_id["post", i]["posted"]
            ack = by_id["ack", i]
            png = by_id["png", i]
        except KeyError:
            break
        if not (src["received"] <= post <= ack["down"] <= dst["shown"]
                <= dst["received"] <= png["start"] <= png["end"] and png["bytes"] > 0):
            reason = "invalid_timing"
            break
        actions.append(dict(
            id=i, bytes=png["bytes"],
            receipt_to_post_ms=1000 * (post - src["received"]),
            post_to_down_ms=1000 * (ack["down"] - post),
            ack_pipe_ms=1000 * (ack["at"] - ack["down"]),
            down_to_receipt_ms=1000 * (dst["received"] - ack["down"]),
            stream_lag_ms=1000 * (dst["received"] - dst["shown"]),
            receipt_interval_ms=1000 * (dst["received"] - src["received"]),
            encode_queue_ms=1000 * (png["start"] - dst["received"]),
            encode_ms=1000 * (png["end"] - png["start"])))
    tails = {}
    if actions:
        for key in actions[0]:
            if key == "id":
                continue
            values = sorted(row[key] for row in actions)
            tails[key] = {f"p{p}": values[math.ceil(len(values) * p / 100) - 1]
                          for p in (50, 95, 99, 100)}
    return dict(complete=reason == "complete" and len(actions) == 10,
                reason=reason, actions=actions, nearest_rank=tails)


def interrupt(signum, _frame):
    raise InterruptedError("timeout" if signum == signal.SIGALRM else "cancel")


def run(binary, log):
    children = []
    reason = "incomplete"
    signal.signal(signal.SIGALRM, interrupt)
    signal.signal(signal.SIGTERM, interrupt)
    signal.alarm(15)
    try:
        app = subprocess.Popen([binary, "app"], stdout=subprocess.PIPE, bufsize=0)
        children.append(app)
        # Read exactly one line. The driver inherits the remaining receipt pipe.
        line = app.stdout.readline()
        ready = json.loads(line)
        if ready["kind"] != "ready" or ready["pid"] != app.pid or ready["window"] <= 0:
            return "invalid_ready"
        log.write(line)
        driver = subprocess.Popen([binary, "driver", str(app.pid), str(ready["window"])],
                                  stdin=app.stdout, stdout=log)
        children.append(driver)
        app.stdout.close()
        reason = "driver_failed" if driver.wait() else "complete"
    except KeyboardInterrupt:
        reason = "cancel"
    except (OSError, ValueError, KeyError) as exc:
        reason = str(exc)
    finally:
        signal.alarm(0)
        for child in reversed(children):
            if child.poll() is None:
                child.terminate()
            try:
                child.wait(timeout=0.25)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()
    return reason


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True, type=Path)
    out = parser.parse_args().out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    root = Path(__file__).resolve().parents[2]
    path = out / "events.jsonl"
    with tempfile.TemporaryDirectory() as tmp:
        binary = Path(tmp) / "SurfaceProbe"
        subprocess.run(["swiftc", "-module-cache-path", str(Path(tmp) / "cache"),
                        "-swift-version", "5", "-target", "arm64-apple-macosx14.0",
                        "-O", "-D", "MIMI_REALTIME", "mac/Realtime/Intent.swift", "mac/Realtime/ToolCalls.swift",
                        "mac/Realtime/Surface.swift",
                        "mac/RealtimeTests/SurfaceProbe.swift", "-o", binary],
                       cwd=root, check=True)
        with path.open("xb", buffering=0) as log:
            reason = run(binary, log)
    events = []
    for line in path.read_bytes().splitlines():
        try:
            events.append(json.loads(line))
        except ValueError:
            reason = "truncated_log"
            break
    if events and events[-1]["kind"] == "stop":
        if reason in ("complete", "driver_failed") and events[-1]["reason"] != "complete":
            reason = events[-1]["reason"]
    elif reason == "complete":
        reason = "missing_stop"
    report = summarize(events, reason)
    (out / "summary.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report))
    return 0 if report["complete"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
