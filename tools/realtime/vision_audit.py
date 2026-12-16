"""Offline: python3 -m tools.realtime.vision_audit TRIAL_DIR [TRIAL_DIR ...].

PASS means a complete, error-free 60s pairing, with at least one hit.
No speed threshold. Percentiles use nearest rank. Exit 0 PASS, 1 FAIL,
2 NOT_RUN (missing/incomplete pair). Only aggregate results leave this process.
"""
import argparse
import json
import math
from pathlib import Path


def number(row, key):
    value = row[key]
    if type(value) not in (int, float) or not math.isfinite(value):
        raise ValueError
    return value


def index(row, key):
    value = number(row, key)
    if value < 0 or int(value) != value:
        raise ValueError
    return int(value)


def percentiles(samples):
    values = sorted(samples)
    return {f"P{p}": round(values[math.ceil(len(values)*p/100)-1]*1000, 3)
            if values else None for p in (50, 90, 95, 99)}


def audit(board, runtime):
    try:
        return evaluate(board, runtime)
    except (KeyError, TypeError, ValueError, OverflowError):
        return {"verdict": "FAIL", "reason": "invalid_trace"}


def evaluate(board, runtime):
    if any(not isinstance(row, dict) for rows in (board, runtime) for row in rows):
        raise ValueError
    if not board or not runtime or board[-1]["kind"] != "complete":
        return {"verdict": "NOT_RUN", "reason": "incomplete_pair"}
    final = board[-1]
    end = number(final, "deadline")
    visible = {}
    clicks = []
    turn = 0
    previous = 0
    native = any(row["kind"] == "ready" for row in board)
    ready = False
    for row in board[:-1]:
        kind = row["kind"]
        if native or "at" in row:
            at = number(row, "at")
            if at < previous:
                raise ValueError
            previous = at
        if kind == "overlay" and not ready and not visible:
            continue
        if kind == "ready" and not ready and not visible:
            ready = True
            continue
        if (native and not ready) or index(row, "turn") != turn:
            raise ValueError
        if kind == "visible" and turn not in visible:
            visible[turn] = number(row, "shown")
            if visible[turn] <= 0 or ("at" in row and visible[turn] > previous):
                raise ValueError
        elif kind == "down" and type(row["correct"]) is bool:
            shown = visible.get(turn, 0)
            if row["correct"] and not shown:
                raise ValueError
            if (native or "shown" in row) and number(row, "shown") != shown:
                raise ValueError
            if native or "down" in row:
                down = number(row, "down")
                if down < shown or ("at" in row and down > previous):
                    raise ValueError
                if (native or "input" in row) and not 0 <= number(row, "input") <= down:
                    raise ValueError
            if turn:
                clicks.append(row)
            turn += int(row["correct"])
        else:
            raise ValueError
    start = visible[1]
    if (native or "turn" in final) and index(final, "turn") != turn:
        raise ValueError
    if (native or "at" in final) and number(final, "at") < max(previous, end):
        raise ValueError
    if abs(end-start-60) > 1e-6 or any(a >= b for a, b in zip(
            list(visible.values()), list(visible.values())[1:])):
        raise ValueError

    actions = {}
    parents = {}
    frames = {}
    stopped = False
    last = -1
    for row in runtime:
        kind = row["kind"]
        if kind == "stopped":
            stopped = True
            if number(row, "at") < end or row.get("reason") == "takeover":
                raise ValueError
        if kind not in ("request_started", "authorized", "validated", "post", "receipt",
                        "feedback", "feedback_deferred", "visual_feedback_unknown",
                        "visual_feedback_observed"):
            continue
        request = index(row, "request_id")
        seq = index(row, "seq")
        if frames.setdefault(request, seq) != seq:
            raise ValueError
        if kind == "request_started":
            continue
        key = index(row, "action_id")
        if parents.setdefault(key, request) != request:
            raise ValueError
        group = actions.setdefault(key, {})
        if kind in group:
            raise ValueError
        # Order posts only. Earlier actions may receive feedback after later posts.
        if kind == "post":
            if stopped or key <= last:
                raise ValueError
            last = key
        elif kind not in ("authorized", "validated") and "post" not in group:
            raise ValueError
        group[kind] = row

    posts = {}
    for key, group in actions.items():
        post = group["post"]
        at = number(post, "at")
        if start <= at < end:
            posts[key] = post
    used = set()
    hits = misses = unknown = false = matched = 0
    latency, feedback = [], []
    for row in clicks:
        down = number(row, "down")
        shown = visible.get(row["turn"], 0)
        ok = row["correct"]
        hits += int(ok)
        misses += int(not ok)
        if not start <= down < end or ok and not start <= shown <= down:
            raise ValueError
        if ok:
            latency.append(down-shown)
        # CGEvent creation can precede L1 dispatch. AppKit reports points,
        # even on Retina. Surface projects each source pixel's center.
        stamp = number(row, "input") if "input" in row else down
        candidates = [k for k, p in posts.items()
                      if k not in used and shown <= p["at"] <= stamp <= down]
        points = [k for k in candidates if all(
            abs(index(posts[k], axis)+0.5-number(row, axis)) <= 1 for axis in ("x", "y"))]
        if len(points) != 1:
            if candidates and not points:
                false += 1
            else:
                unknown += 1
            continue
        key = points[0]
        used.add(key)
        group = actions[key]
        receipt = group.get("receipt", {})
        change = group.get("feedback", {})
        if receipt.get("ok") is not True or "visual_feedback_unknown" in group:
            unknown += 1
            continue
        sent = number(receipt, "down")
        if not posts[key]["at"] <= sent <= min(down, number(receipt, "at")):
            false += 1
            continue
        if change.get("target_changed") is not True:
            unknown += 1
            continue
        observed = number(change, "shown")
        if not ok or observed < down or not sent < observed <= number(change, "at"):
            false += 1
            continue
        matched += 1
        feedback.append(observed-sent)
    unmatched = len(posts)-len(used)
    consistent = hits == index(final, "hits") and misses == index(final, "misses")
    passed = consistent and hits and not (misses or false or unknown or unmatched)
    return dict(verdict="PASS" if passed else "FAIL", hits=hits, misses=misses,
                matched=matched, false_matches=false, unknowns=unknown,
                unmatched_posts=unmatched, counts_agree=consistent,
                visible_to_board_down_ms=percentiles(latency),
                l1_to_l3_ms=percentiles(feedback))


def read_pair(folder):
    def load(name):
        with (folder / name).open(encoding="utf8") as stream:
            return [json.loads(line) for line in stream]
    try:
        return audit(load("board.jsonl"), load("runtime.jsonl"))
    except OSError:
        return {"verdict": "NOT_RUN", "reason": "missing_pair"}
    except ValueError:
        return {"verdict": "FAIL", "reason": "invalid_json"}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folders", nargs="+", type=Path)
    results = [read_pair(folder) for folder in parser.parse_args().folders]
    print(json.dumps(results, allow_nan=False))
    statuses = {r["verdict"] for r in results}
    raise SystemExit(1 if "FAIL" in statuses else 2 if "NOT_RUN" in statuses else 0)
