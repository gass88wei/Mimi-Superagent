"""Run from repo root with PYTHONPATH=backend:. python -m tools.realtime.native_trials
--app /absolute/Mimi --target /absolute/MimiTarget --out results --seeds 11 22 33
Supply one key line on stdin or use --key-lease for Mimi’s local Keychain lease. Round directories are exclusive.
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
from uuid import UUID
from collections import defaultdict
from pathlib import Path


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
EXTRA_MARKS = {"reasoning_start", "arguments_start", "text_start", "completed_at", "first_action_ready", "base64_end", "policy_at", "build_end", "stream_end", "usage_at"}
FLAGS = ("connection_reused", "proxy", "protocol_h2", "protocol_h3", "preencode_hit")
COUNTERS = [
    "prompt_tokens", "completion_tokens", "total_tokens", "reasoning_tokens",
    "image_tokens", "image_width", "image_height",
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
GROUPED = {"network", "frame", "decision", "validated", "post", "receipt"}
PERSISTENT_EVENTS = (
    "semantic_registered", "tracking_ready", "spatial_ready",
    "plan_invalidated", "target_unavailable",
)
EXTRA = set(PERSISTENT_EVENTS) | set(VISUAL) | {
    "request_started",
    "item_ready",
    "waiting_for_frame",
    "enqueued",
    "promoted",
    "early_grant",
    "reconciled",
    "receipt_unknown",
    "turn_failed",
    "observation_requested",
    "unchanged_after_input",
    "grid_unresolved",
    "authorized",
    "feedback",
    "feedback_deferred",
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
    "bad_fixture",
    "unscored_input",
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
        fields = {"seq", "at", "superseded", "not_sent", "http_status", "invalid_stream", "completed_commands",
                  "final_calls", "no_command", "output_mismatch", *NETWORK}
    else:
        fields.update(("model_ms", "decode_ms"))
    fields.update(
        [
            "count",
            "ordinal",
            "predecessor",
            "state_version",
            "intent_version",
            "frame_seq",
            "width",
            "height",
            "server_created",
            "model_mismatch",
        ]
    )
    if kind == "post":
        fields.update("slq_x slq_y slq_ox slq_oy slq_side slq_columns slq_a slq_b slq_history slq_holes slq_extract_ms slq_solve_ms".split())
    if not board:
        fields.update(COUNTERS, EXTRA_MARKS, FLAGS, MARKS, {"request_id", "action_id", "geometry_epoch", "target_epoch"})
    if board:
        fields = fields.union(
            [
                "pid",
                "window",
                "center_x", "center_y", "origin_x", "origin_y", "size_pt",
                "screen_w", "screen_h", "scale", "moving",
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
        if name in ("request_id", "action_id", "geometry_epoch", "target_epoch") and (value < 0 or int(value) != value):
            raise ValueError("invalid identifier")
        if (name in FLAGS or name == "superseded") and value not in (0, 1):
            raise ValueError("invalid flag")
        row[name] = value
    for name in (
        ("correct",)
        if board
        else ("ok", "independent", "sealed", "scope_verified", "pipelined", "early", "lookahead", "provisional", "duplicate", "target_changed", "relevant", *VISUAL)
    ):
        if name in event and type(event[name]) is bool:
            row[name] = event[name]
    if not board:
        # Never persist target_id, which may contain private application text.
        if event.get("task_id") is not None:
            if not isinstance(event["task_id"], str):
                raise ValueError("invalid task identifier")
            row["task_id"] = str(UUID(event["task_id"]))
        if kind == "post" and "local" in event:
            if type(event["local"]) is not bool:
                raise ValueError("invalid local flag")
            row["local"] = event["local"]
        if kind == "post" and event.get("op") == "click":
            row["op"] = "click"
        if event.get("level") in ("L1", "L3"):
            row["level"] = event["level"]
        if event.get("visual_state") in (
            "initial", "unchanged", "changed", "target_changed", "outside_target"
        ):
            row["visual_state"] = event["visual_state"]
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
                "target_exited",
                "feedback_unknown",
                "cancelled",
                "cancel",
                "product_code",
                "invalid_limits",
                "invalid_decision",
                "invalid_point",
                "declined",
                "stale_action",
                "receipt_timeout",
                "model_failed",
                "invalid_stream",
                "provider_failed",
                "lease_expired",
                "transport_failed",
                "post_failed",
                "partial_input",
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


def concurrency_evidence(rows):
    """Count causal overlaps, never treating a scheduled task as a network send."""
    starts, reconciled, promoted, posts, receipts = {}, {}, {}, {}, {}
    grants, completion_start = {}, {}
    invalid_tails = set()
    early_confirmed = 0
    calls, parsed, frames, admitted = {}, {}, {}, []
    uploads, headers = {}, {}
    violations = []
    children = defaultdict(list)
    for row in rows:
        kind, rid, at = row["kind"], row.get("request_id"), row["at"]
        if kind == "frame" and "shown" in row:
            frames[row["seq"]] = row["shown"]
        if rid is None:
            continue
        if kind == "request_started":
            starts[rid] = row
            if "predecessor" in row:
                children[row["predecessor"]].append(rid)
        if kind == "turn_failed" or row.get("invalid_stream"):
            invalid_tails.add(rid)
        if kind in {"network", "decision"}:
            if "completed_at" in row:
                completion_start[rid] = row["completed_at"]
            if "request" in row:
                calls[rid] = row["request"]
            if "parsed" in row:
                parsed[rid] = row["parsed"]
            if "upload_end" in row:
                uploads[rid] = row["upload_end"]
            if "headers" in row and row.get("http_status") == 200:
                headers[rid] = row["headers"]
        if kind == "enqueued":
            admitted.append(row)
        if kind == "reconciled":
            reconciled[rid] = at
        if kind == "early_grant":
            if rid in grants:
                violations.append("duplicate_early_grant")
            grants[rid] = row
        if kind == "promoted":
            promoted[rid] = at
        if "action_id" not in row:
            continue
        key = rid, row["action_id"]
        if kind == "post":
            if key in posts:
                violations.append("duplicate_post")
            posts[key] = row
        elif kind == "receipt":
            if key in receipts:
                violations.append("duplicate_receipt")
            receipts[key] = row

    before_receipt = before_tail = before_both = queued = 0
    dispatch_overlap = response_overlap = missing_transport = missing_completion = 0
    for item in admitted:
        if any(key[0] == item["request_id"] and key in receipts
               and post.get("ordinal", -1) < item.get("ordinal", -1)
               and post["at"] < item["at"] < receipts[key]["at"] for key, post in posts.items()):
            queued += 1

    for parent, ids in children.items():
        for child in ids:
            start = starts[child]
            attempts = [(key, row) for key, row in posts.items()
                        if key[0] == parent and row["at"] < start["at"]]
            if not attempts:
                violations.append("missing_predecessor_post")
                continue
            key, prior = max(attempts, key=lambda pair: pair[1]["at"])
            ack = receipts.get(key, {})
            shown = frames.get(start.get("seq"))
            if sum(starts[n]["at"] > prior["at"] for n in ids if n <= child) > 1:
                violations.append("duplicate_successor")
            prefix = []
            for (rid, _), row in posts.items():
                if rid != child:
                    continue
                if row.get("early"):
                    grant = grants.get(child, {})
                    preceding = [(k, p) for k, p in posts.items() if k[0] == parent]
                    safe = (
                        grant.get("predecessor") == parent and grant["at"] <= row["at"]
                        and ack.get("ok") and shown is not None and "down" in ack and ack["down"] < shown
                        and prior.get("sealed") and row.get("ordinal") == len(prefix) and row.get("op") == "click"
                        and row.get("independent") and row.get("scope_verified")
                        and all(p.get("early") and p.get("independent") and p.get("scope_verified")
                                and not p.get("sealed") and p["at"] <= row["at"]
                                and any(axis in row and axis in p and abs(row[axis]-p[axis]) > 32
                                        for axis in ("x", "y"))
                                for p in prefix)
                        and all(p.get("op") == "click" and p.get("independent") and p.get("scope_verified")
                                and receipts.get(k, {}).get("ok") and receipts[k]["at"] <= grant["at"]
                                and any(axis in row and axis in p and abs(row[axis]-p[axis]) > 32
                                        for axis in ("x", "y"))
                                for k, p in preceding)
                    )
                    if not safe:
                        violations.append("unsafe_early_input")
                    elif parent in invalid_tails or parent not in reconciled:
                        violations.append("unreconciled_early_parent")
                    elif parent in completion_start and receipts.get((rid, row["action_id"]), {}).get("ok"):
                        down = receipts[rid, row["action_id"]].get("down")
                        if down is not None and row["at"] <= down < completion_start[parent]:
                            early_confirmed += 1
                    prefix.append(row)
                    continue
                prefix.append(row)
                if not (ack.get("ok") and parent in reconciled and child in promoted
                        and parent in parsed and shown is not None and "down" in ack
                        and ack["down"] < shown and max(ack["at"], parsed[parent]) <= reconciled[parent]
                        <= promoted[child] <= row["at"]):
                    violations.append("premature_successor_input")
            dispatch = calls.get(child)
            if dispatch is None or shown is None or not ack.get("ok") or "down" not in ack:
                missing_transport += 1
                continue
            if not ack["down"] < shown <= dispatch:
                continue
            # request is recorded BEFORE URLSession.resume(). Distinguish
            # dispatch from confirmed upload and from a local protocol reply.
            completed = completion_start.get(parent)
            if completed is None:
                missing_completion += 1
            else:
                gate = min(ack["at"], completed)
                dispatch_overlap += int(dispatch < gate)
                if child in headers:
                    response_overlap += int(dispatch <= headers[child] < gate)
            sent = uploads.get(child)
            if sent is None or sent < dispatch:
                missing_transport += 1
                continue
            before_receipt += int(sent < ack["at"])
            if completed is not None:
                before_tail += int(sent < completed)
                before_both += int(sent < min(ack["at"], completed))
    for (rid, _), row in posts.items():
        if row.get("early") and (rid not in grants or "predecessor" not in starts.get(rid, {})):
            violations.append("orphan_early_input")
    return dict(
        early_grants=len(grants), independent_inputs_before_parent_completion=early_confirmed,
        admitted_during_l1=queued, successor_sends_before_l1=before_receipt,
        successor_sends_before_completion=before_tail, successor_sends_before_both=before_both,
        successor_dispatches_before_both=dispatch_overlap,
        successor_responses_before_both=response_overlap, missing_upload_evidence=missing_transport,
        missing_completion_evidence=missing_completion,
        lookahead_attempts=sum(map(len, children.values())), violations=violations,
        overlap=("INVALID" if violations else "OBSERVED" if (before_receipt or before_tail)
                 else "UNVERIFIED" if missing_transport or missing_completion else "NOT_OBSERVED"),
    )


def metrics(board, runtime):
    from .visual_test import summarize

    score = summarize(board)
    total = score["hits"] + score["misses"]
    score["accuracy"] = score["hits"] / total if total else None
    total += score["unfinished"]
    score["accuracy_including_unfinished"] = score["hits"] / total if total else None
    start = board[-1]["deadline"] - 60
    end = board[-1]["deadline"]
    groups = defaultdict(dict)
    starts, stale, cancelled = {}, set(), set()
    runtime = list(runtime)
    action_ids = defaultdict(set)
    actions = defaultdict(dict)
    observed = set()
    observed_ids = set()
    for row in runtime:
        if "action_id" in row and "request_id" in row:
            action_ids[row["request_id"]].add(row["action_id"])
    for row in runtime:
        kind = row["kind"]
        rid = row.get("request_id", row.get("action_id"))
        identity = ("request", rid) if rid is not None else row.get(
            "seq", (row.get("intent_version"), row["at"])
        )
        # Legacy single-action traces may omit the ID on the receipt.
        if kind in {"validated", "post", "receipt", "feedback", "visual_feedback_observed"}:
            aid = row.get("action_id")
            if aid is None and action_ids.get(rid):
                if len(action_ids[rid]) != 1:
                    raise ValueError("ambiguous action")
                aid = next(iter(action_ids[rid]))
            action = (identity, aid)
            if (start <= row["at"] < end and ("seq" in row or rid is not None)
                    and (kind == "visual_feedback_observed"
                         or (kind == "feedback" and row.get("visual_feedback_observed")))):
                observed.add(action)
                if aid is not None:
                    observed_ids.add(action)
        if kind not in GROUPED:
            if kind == "request_started":
                starts.setdefault(identity, row["at"])
                groups[kind].setdefault(identity, row)
            elif kind == "stale":
                stale.add(identity)
            elif kind == "cancellation":
                cancelled.add(identity)
            continue
        group = groups[kind]
        seq = row["seq"] if kind == "frame" else identity
        if kind in {"validated", "post", "receipt"}:
            seq = action
            actions[identity][action] = None
        if kind == "network" and seq in group:
            previous = group[seq]
            common = (previous.keys() & row.keys()) - {"at"}
            if any(previous[k] != row[k] for k in common):
                raise ValueError("conflicting network metrics")
            row = {**previous, **row}
        elif seq in group and group[seq] != row:
            raise ValueError("conflicting sequence")
        group[seq] = row
    # Legacy decisions carry a later transport timestamp for the same start.
    requests = {
        seq: row["request"]
        for seq, row in groups["decision"].items()
        if "request" in row
    }
    for identity, row in groups["network"].items():
        if "request" in row:
            requests.setdefault(identity, row["request"])
    # The network clock is authoritative. Preparation can precede turn 1.
    for identity, at in starts.items():
        requests.setdefault(identity, at)
    superseded = {key for key, row in groups["network"].items() if row.get("superseded")}
    scheduled = requests.keys() | superseded
    not_sent = {key for key, row in groups["network"].items() if row.get("not_sent")}
    for key in superseded | not_sent:
        requests.pop(key, None)
    scored = {seq for seq, at in requests.items() if start <= at < end}
    posts = {seq for seq, row in groups["post"].items() if start <= row["at"] < end}
    local = {key for key, post in groups["post"].items() if post.get("local")}
    # Feedback may cross the warm-up boundary. Count an identified event
    # only when its corresponding action belongs to this scoring window.
    observed -= observed_ids - posts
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
    parsed_pairs = early_posts = early_downs = 0
    for i, (seq, decision) in enumerate(ordered):
        if seq not in scored:
            continue
        frame_id = decision.get("seq", decision.get("frame_seq"))
        frame = groups["frame"].get(frame_id, {})
        late = groups["network"].get(seq, {})
        decision = {**late, **decision}
        begin = starts.get(seq, decision.get("encode_start", decision["request"]))
        decisions.append((frame_id, begin, decision["at"]))
        network = {
            k: v for source in (decision, late) for k, v in source.items()
            if k in NETWORK or k in FLAGS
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
        for a, b in (
            ("encode_end", "base64_end"), ("base64_end", "build_end"),
            ("policy_at", "build_end"), ("build_end", "request"),
            ("parsed", "stream_end"), ("request", "usage_at"),
        ):
            span(a, b, data)
        if seq in starts:
            data["request_started"] = begin
            span("request_started", "request", data)
            finish = data.get("base64_end", data.get("encode_end"))
            lo = data.get("encode_start")
            if lo is not None and finish is not None and lo <= finish <= data["request"]:
                hidden = max(0, min(begin, finish) - lo)
                samples["preencode_overlap"].append(hidden * 1000)
                samples["encode_critical"].append((finish - lo - hidden) * 1000)
        for a, b in itertools.pairwise(["shown", "received", *MARKS, "decision"]):
            span(a, b, data)
        span("request", "parsed", data)
        request_data = data
        for action in actions[seq]:
            if action in local:
                continue
            data = dict(request_data, action_id=action[1])
            if action in groups["validated"]:
                data["validated"] = groups["validated"][action]["at"]
            if action in groups["post"]:
                data["post"] = groups["post"][action]["at"]
                receipt = groups["receipt"].get(action)
                if receipt:
                    pending.append((frame_id, data["post"], receipt["at"]))
                if receipt and receipt["ok"]:
                    data["receipt"] = receipt["at"]
                    if "down" in receipt:
                        data["down"] = receipt["down"]
                        if action in posts and "parsed" in data:
                            parsed_pairs += 1
                            early_posts += int(data["post"] < data["parsed"])
                            early_downs += int(data["down"] < data["parsed"])
                            samples["post_minus_parsed"].append((data["post"] - data["parsed"]) * 1000)
                            span("first_action_ready", "parsed", data)
                            span("first_action_ready", "post", data)
                        clicks[action] = (data, groups["post"][action], network)
                    if i + 1 < len(ordered):
                        nxt = ordered[i + 1][1]["request"]
                        if data["post"] <= nxt < end:
                            eligible += 1
                            overlap += int(nxt < receipt["at"])
                            span("post", "next_request", dict(data, next_request=nxt))
            for a, b in itertools.pairwise(["decision", "post", "down", "receipt"]):
                span(a, b, data)
            span("decision", "validated", data)
            span("validated", "down", data)
            span("shown", "down", data)

    # A local dispatch can outlive its originating request's scoring window.
    # Only use the current frame and measured action timestamps.
    timings = []
    for action in sorted(local & posts, key=lambda k: groups["post"][k]["at"]):
        post = groups["post"][action]
        receipt = groups["receipt"].get(action)
        frame_id = post.get("seq", post.get("frame_seq"))
        data = dict(seq=frame_id, request_id=post.get("request_id"),
                    action_id=action[1], post=post["at"])
        frame = groups["frame"].get(frame_id, {})
        for mark in ("shown", "received"):
            if mark in frame:
                data[mark] = frame[mark]
        if action in groups["validated"]:
            data["validated"] = groups["validated"][action]["at"]
        if receipt:
            data["receipt"] = receipt["at"]
            pending.append((frame_id, post["at"], receipt["at"]))
            if receipt["ok"] and "down" in receipt:
                data["down"] = receipt["down"]
                clicks[action] = (data, post, {})
        timing = {k: data[k] for k in ("request_id", "action_id", "seq")}
        timing["ok"] = receipt["ok"] if receipt else None
        for a, b in (("shown", "down"), ("validated", "down"), ("post", "down"),
                     ("down", "receipt"), ("post", "receipt")):
            span(a, b, data)
            timing[f"{a}_to_{b}_ms"] = (
                (data[b] - data[a]) * 1000
                if a in data and b in data and start <= data[a] <= data[b] else None
            )
        timings.append(timing)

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
            ("decision", "validated"),
            ("validated", "down"),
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
        hit.update(seq=data.get("seq"), request_id=data.get("request_id"),
                   action_id=data["action_id"], segments_ms=parts)
        for name, value in parts.items():
            if value is not None:
                samples["hit_" + name].append(value)

    connection = {
        k: {
            "observed": sum(k in c for c in connections),
            "count": sum(c.get(k) == 1 for c in connections),
        }
        for k in FLAGS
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
            "missing": len(scored) - len(values),
            "coverage": len(values) / len(scored) if scored else None,
        }
    pairs = []
    for key in scored:
        row = {**groups["decision"].get(key, {}), **groups["network"].get(key, {})}
        h = row.get("prompt_cache_hit_tokens", -1)
        m = row.get("prompt_cache_miss_tokens", -1)
        if m < 0 and 0 <= h <= row.get("prompt_tokens", -1):
            m = row["prompt_tokens"] - h
        if min(h, m) >= 0:
            pairs.append((h, m))
    tokens = sum(h + m for h, m in pairs)
    for name in COUNTERS:
        if name.endswith("_tokens"):
            counter = connection[name]
            counter["per_success"] = (
                counter["total"] / score["hits"]
                if score["hits"] and scored and not counter["missing"] else None
            )
    for row in board:
        if row["kind"] == "down" and row["turn"] and row["correct"]:
            samples["l2_visible_to_down"].append((row["down"] - row["shown"]) * 1000)
    delivered = sorted(
        (row["down"], row["at"]) for row in groups["receipt"].values()
        if row.get("ok") and start <= row.get("down", -1) < end
    )
    for prev, current in itertools.pairwise(delivered):
        span("receipt", "next_down", {"receipt": prev[1], "next_down": current[0]})
        span("action", "next_action", {"action": prev[0], "next_action": current[0]})
    # Repeated requests on the identical observation and intent are a measurable
    # subset of repeated work. Missing provider usage must stay unknown.
    seen, repeated = set(), []
    for identity, row in sorted(starts.items(), key=lambda pair: pair[1]):
        if identity not in scored:
            continue
        req = groups["request_started"].get(identity, {})
        if "seq" not in req or "intent_version" not in req:
            continue
        observation = req["seq"], req["intent_version"]
        if observation in seen:
            repeated.append(groups["network"].get(identity, {}).get("reasoning_tokens"))
        seen.add(observation)
    window = [r for r in runtime if start <= r["at"] < end]
    persistent = {
        kind: sum(r["kind"] == kind for r in window)
        for kind in (*PERSISTENT_EVENTS, "observation_requested")
    }
    persistent.update(
        requests=len(scored),
        session_requests=len(starts),
        session_registrations=sum(r["kind"] == "semantic_registered" for r in runtime),
        session_snapshots=sum(r["kind"] == "observation_requested" for r in runtime),
        local_posts=len(timings),
        local_receipts=sum(t["ok"] is not None for t in timings),
        local_ok=sum(t["ok"] is True for t in timings),
        # Exact post replays collapse in groups. Explicit duplicate flags
        # are producer observations and may describe other event types.
        deduplicated_posts=sum(r["kind"] == "post" and r.get("local") is True
                               for r in window) - len(timings),
        duplicate_events=sum(r.get("duplicate") is True for r in window),
        per_action=timings,
    )
    return dict(
        score,
        persistent=persistent,
        repeated_frame_requests=len(repeated) if seen else None,
        repeated_frame_reasoning_tokens=sum(repeated) if seen and None not in repeated else None,
        hits_per_second=score["hits"] / 60,
        l1_ok=len(posts) - missing - failed,
        l3_observed=len(observed),
        concurrency=concurrency_evidence(runtime),
        parsed_action_pairs=parsed_pairs,
        posts_before_parsed=early_posts,
        downs_before_parsed=early_downs,
        posted_actions=len(posts),
        orphan_receipts=sum(
            start <= r["at"] < end and k not in groups["post"]
            for k, r in groups["receipt"].items()
        ),
        validated_without_post=sum(
            start <= r["at"] < end and k not in groups["post"]
            for k, r in groups["validated"].items()
        ),
        posts_without_decision=sum(k[0] not in groups["decision"] for k in posts),
        missing_down=sum(
            groups["receipt"][k]["ok"] and "down" not in groups["receipt"][k]
            for k in posts & groups["receipt"].keys()
        ),
        l2_hits=score["hits"],
        l2_matched=sum(h["segments_ms"] is not None for h in hits),
        missing_usage=connection["total_tokens"]["missing"],
        cache_pairs=len(pairs),
        cache_hit_rate=sum(h for h, _ in pairs) / tokens if tokens else None,
        scheduled_requests=len(scheduled),
        superseded=len(superseded),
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
        receipt_dispatch_overlap=overlap,
        receipt_dispatch_pairs=eligible,
        missing_receipts=missing,
        failed_receipts=failed,
        segments_ms={
            k: {
                "n": len(v),
                "mean": statistics.mean(v),
                "median": statistics.median(v),
                **{f"p{p}": sorted(v)[math.ceil(p * len(v) / 100) - 1] for p in (90, 95, 99)},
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


def validate_key(key, key_lease):
    if key_lease:
        if key is not None:
            raise ValueError("key lease excludes stdin key")
    elif not isinstance(key, str) or not key.strip() or len(key.splitlines()) != 1 or key != key.strip():
        raise ValueError("expected one key")


def early_stop(board, runtime):
    stops = [r for r in runtime if r["kind"] == "stopped"]
    if any(r["reason"] == "takeover" for r in stops):
        raise RoundFailure("takeover")
    start = next((r.get("shown") for r in board
                  if r["kind"] == "visible" and r["turn"] == 1), None)
    if len(stops) == 1 and start is not None:
        stop = stops[0]
        # A rejected post can race the timer. Let the board report its own
        # final count, retaining the runtime failure separately below.
        if stop["reason"] in {"deadline", "post_failed"} and stop["at"] >= start + 60:
            return stop
        if (stop["reason"] in {"feedback_unknown", "model_failed", "invalid_stream", "provider_failed", "transport_failed", "done"}
                and start <= stop["at"] < start + 60):
            return stop
    return None


async def trial(key, app, target, folder, seed, overrides=None, *, key_lease=False, native_tools=False, on_demand=False, grounding=None, effort="high", dual60=None):
    validate_key(key, key_lease)
    env = dict(os.environ)
    env.pop("DEEPSEEK_API_KEY", None)
    if overrides is not None:
        env = {k: v for k, v in env.items() if not k.startswith("MIMI_RT_")}
        env.update(overrides)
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
            if key is not None and key in encoded:
                raise ValueError("unsafe output")
            file.write(encoded + "\n")
            file.flush()
            rows.append(row)
            if dual60 and rows is board and row["kind"] == "visible" and row["turn"] == 1:
                # The target owns timing. Do not disclose coordinates or board state.
                mimi.stdin.write((str(row["shown"] + 60) + "\n").encode("ascii"))
                await mimi.stdin.drain()
                mimi.stdin.close()
            # A static missed warm-up has no scoreboard deadline. A model
            # asking to park after fresh re-observation is not a completed run.
            if rows is runtime and row["kind"] == "grid_unresolved":
                raise RoundFailure("grid unresolved; no safe action")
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
                    str(target), str(seed), *(["--dual60", str(dual60)] if dual60 else
                                              [f"--{grounding}"] if grounding else []),
                    stdin=asyncio.subprocess.DEVNULL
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
                *(["--native-tools"] if native_tools else []),
                *(["--effort", effort] if native_tools and effort != "high" else []),
                *(["--on-demand"] if on_demand else []),
                "--pid",
                str(target_proc.pid),
                "--window",
                str(ready["window"]),
                "--key-lease" if key_lease else "--key-stdin",
                "--benchmark-grid",
                *(["--grounding","--slq","--deadline-stdin"] if dual60 else ["--grounding"] if grounding else []),
                stdin=asyncio.subprocess.DEVNULL if key_lease and not dual60 else asyncio.subprocess.PIPE,
            )
            observer = asyncio.create_task(observe(mimi, usage))
            tasks.append(observer)
            if not key_lease:
                mimi.stdin.write((key + "\n").encode())
                await mimi.stdin.drain()
                if not dual60:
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
                if early_stop(board, runtime) is None:
                    raise RoundFailure("runtime ended early " + reason)
                # Runtime EOF came first. Leave only the independent scorer alive.
                observer.cancel()
                await shutdown(mimi)
                processes.remove(mimi)
                try:
                    await scored
                except RoundFailure as exc:
                    raise RoundFailure(f"runtime ended early {reason}: {exc}") from None
            observer.cancel()
            # End the target's post-score grace period so Mimi sees target exit
            # before the drain budget starts. Keep reading past stopped to EOF.
            await shutdown(target_proc)
            processes.remove(target_proc)
            if mimi in processes:
                await asyncio.wait([logged], timeout=5)
                await shutdown(mimi)
                processes.remove(mimi)
            await logged
            reason = next(
                (r["reason"] for r in runtime if r["kind"] == "stopped"), "unknown"
            )
            stop = early_stop(board, runtime)
            if stop is None and any(
                r["kind"] == "stopped" and r["at"] < board[-1]["deadline"]
                for r in runtime
            ):
                raise RoundFailure("premature stop " + reason)
            result = metrics(board, runtime)
            result["process"] = process_metrics(usage, board[-1]["deadline"])
            if stop is not None and stop["at"] < board[-1]["deadline"]:
                result.update(status="FAIL", error="runtime ended early " + reason,
                              reason=reason, active_seconds=stop["at"] - (board[-1]["deadline"] - 60))
                return result
            if stop is not None and reason == "post_failed":
                result.update(status="FAIL", error="post failed at scoring boundary",
                              reason=reason, stop_after_deadline_ms=1000*(stop["at"]-board[-1]["deadline"]))
            if dual60:
                counts = result["persistent"]
                if not any(r["kind"] == "semantic_registered" for r in runtime) or not counts["local_ok"]:
                    raise RoundFailure("missing persistent execution evidence")
                if any(r["kind"] == "receipt" and r.get("down", 0) >= board[-1]["deadline"]
                       for r in runtime):
                    raise RoundFailure("input after scoring deadline")
            elif not result["scored_requests"] or not result["l1_ok"]:
                raise RoundFailure("no native click evidence")
            if result["concurrency"]["violations"]:
                result.update(status="FAIL", error="inconsistent concurrency trace")
            if not result["l2_hits"]:
                result.update(status="FAIL", error="no independent board hit")
            return result
    finally:
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        await asyncio.gather(*(shutdown(proc) for proc in processes))


async def run_trials(key: str | None, app: Path, target: Path, out: Path, seeds: list[int], overrides=None, *, key_lease=False, native_tools=False, on_demand=False, grounding=None, effort="high", dual60=None):
    validate_key(key, key_lease)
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
            summary = await trial(key, app, target, folder, seed, overrides, key_lease=key_lease,
                                  native_tools=native_tools, on_demand=on_demand, grounding=grounding, effort=effort, dual60=dual60)
            summary.setdefault("status", "PASS")
        except RoundFailure as exc:
            summary = {"status": "FAIL", "error": str(exc)}
        except Exception as exc:  # noqa: BLE001 - Record only the exception type and stop without retry.
            summary = {"status": "FAIL", "error": type(exc).__name__}
        if native_tools:
            if dual60:
                summary["mode"] = "dual60"
                summary["stimuli"] = "prebuilt"
            summary["native_tools_requested"] = True
            # Status describes scoring only. Do not promote a hit or a CI
            # success to acceptance of the parallel architecture.
            summary["architecture"] = "FAIL" if summary["status"] == "FAIL" else "UNVERIFIED"
            summary["arm"] = "A" if on_demand else "B"
            summary["requested"] = {"model": "deepseek-flash", "effort": effort}
        summary["seed"] = seed
        (folder / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
        results.append(summary)
        if summary["status"] == "FAIL":
            break  # Never restart after possible user takeover.
    return results


async def compare(key, app, target, out, seeds, key_lease=False):
    results = []
    for index, seed in enumerate(seeds):
        for arm in ("AB" if index % 2 == 0 else "BA"):
            root = out / f"pair-{index + 1}" / arm
            rows = await run_trials(key, app, target, root, [seed], overrides={},
                                    key_lease=key_lease, native_tools=True, on_demand=arm == "A")
            results.extend(rows)
            if rows[-1]["status"] != "PASS":
                return results
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("app", "target", "out"):
        parser.add_argument("--" + name, required=True, type=Path)
    parser.add_argument("--seeds", nargs="+", type=int, required=True)
    parser.add_argument("--key-lease", action="store_true")
    parser.add_argument("--native-tools", action="store_true", help="Request product tools on the same board")
    parser.add_argument("--compare-high", action="store_true", help="Paired AB/BA High on identical seeds")
    parser.add_argument("--grounding", choices=["fixed","moving"], help="Use off-grid targets and native capture")
    parser.add_argument("--vision-edge", type=int, default=0, help="Optional encoder long edge for grounding only")
    parser.add_argument("--dual60", type=Path, help="Directory of dual-lobe targets. Use live pixel SLQ and semantic click calls.")
    parser.add_argument("--effort", choices=["high","low","none"], help="DeepSeek Responses reasoning effort")
    args = parser.parse_args()
    if args.dual60:
        if args.grounding or args.compare_high or args.vision_edge:
            parser.error("--dual60 runs independently of other comparisons")
        args.native_tools = True
        args.effort = args.effort or "none"
    if args.effort and args.compare_high:
        parser.error("--compare-high always uses high effort")
    if args.effort:
        args.native_tools = True
    if args.grounding and args.compare_high:
        parser.error("Run grounding separately from the original High A/B")
    if args.vision_edge < 0 or (args.vision_edge and not args.grounding):
        parser.error("Use a nonnegative vision edge with --grounding")
    key = None if args.key_lease else (
        getpass.getpass() if sys.stdin.isatty() else sys.stdin.readline().rstrip("\r\n")
    )
    options = vars(args)
    if not args.effort:
        options.pop("effort")
    if not args.dual60:
        options.pop("dual60")
    paired = options.pop("compare_high")
    edge = options.pop("vision_edge")
    if args.grounding:
        options.update(native_tools=True, overrides={"MIMI_RT_EDGE":str(edge)})
    else:
        options.pop("grounding")
    if paired:
        options.pop("native_tools")
    results = asyncio.run((compare if paired else run_trials)(key, **options))
    print(json.dumps(results))
    return int(any(r["status"] != "PASS" for r in results))


if __name__ == "__main__":
    sys.exit(main())
