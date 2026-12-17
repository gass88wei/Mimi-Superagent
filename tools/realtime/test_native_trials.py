import asyncio
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, Mock, patch

from .native_trials import clean, concurrency_evidence, metrics, observe, process_metrics, run_trials

BOARD = [
    {"kind": "ready", "at": 0, "pid": 33, "window": 44},
    {"kind": "visible", "turn": 0, "shown": 1, "at": 1},
    {"kind": "down", "turn": 0, "correct": True, "at": 2},
    {"kind": "visible", "turn": 1, "shown": 3, "at": 3},
    {"kind": "down", "turn": 1, "shown": 3, "down": 4, "correct": True, "at": 4},
    {"kind": "visible", "turn": 2, "shown": 5, "at": 5},
    {"kind": "down", "turn": 2, "correct": False, "at": 6},
    {"kind": "complete", "deadline": 63, "hits": 1, "misses": 1, "at": 63},
]
ROWS = [
    {"kind": "frame", "seq": 7, "shown": 3, "received": 3.1, "at": 3.1},
    {"kind": "decision", "seq": 7, "request": 3.2, "parsed": 3.5, "at": 3.6},
    {"kind": "post", "seq": 7, "at": 3.7},
    {"kind": "frame", "seq": 9, "shown": 5, "received": 5.1, "at": 5.1},
    {"kind": "decision", "seq": 9, "request": 5.2, "at": 5.5},
    {"kind": "post", "seq": 9, "at": 5.6},
    {"kind": "receipt", "seq": 9, "ok": True, "down": 5.7, "at": 5.8},
    {"kind": "receipt", "seq": 7, "ok": True, "down": 3.8, "at": 6},
]


class Trials(unittest.IsolatedAsyncioTestCase):
    def test_stop_race_waits_for_board_only_after_cutoff(self):
        from .native_trials import early_stop, RoundFailure
        stopped = dict(kind="stopped", reason="post_failed", at=63.006)
        self.assertEqual(early_stop(BOARD[:-1], [stopped]), stopped)
        self.assertIsNone(early_stop(BOARD[:-1], [dict(stopped, at=62.99)]))
        with self.assertRaises(RoundFailure):
            early_stop(BOARD[:-1], [dict(stopped, reason="takeover")])

    async def test_high_pairs(self):
        from .native_trials import compare
        with patch(__package__ + ".native_trials.run_trials", new_callable=AsyncMock) as run:
            run.return_value = [{"status": "PASS"}]
            await compare(None, None, None, Path("fixture"), [4, 5], True)
            self.assertEqual([(c.args[4], c.kwargs["on_demand"]) for c in run.call_args_list],
                             [([4], True), ([4], False), ([5], False), ([5], True)])
            self.assertTrue(all(c.kwargs["native_tools"] for c in run.call_args_list))
            run.reset_mock()
            run.return_value = [{"status": "FAIL"}]
            await compare(None, None, None, Path("fixture"), [4, 5], True)
            self.assertEqual(run.await_count, 1)

    def test_warmup_boundary(self):
        rows = ROWS + [dict(kind="request_started", seq=7, at=2.99),
                       dict(kind="network", seq=7, at=4, request=3.2, prompt_tokens=32,
                            prompt_cache_hit_tokens=24)]
        result = metrics(BOARD, rows)
        self.assertEqual(result["scored_requests"], 2)
        self.assertEqual(result["cache_hit_rate"], 0.75)

    def test_reject_serial_or_unsafe_trace(self):
        normal = [
            dict(kind="post", request_id=1, action_id=1, at=1, ordinal=0),
            dict(kind="frame", seq=8, shown=2, at=2),
            dict(kind="request_started", seq=8, request_id=2, predecessor=1, at=2.1),
            dict(kind="enqueued", request_id=1, ordinal=1, at=2.2),
            dict(kind="network", request_id=2, request=2.3, upload_end=2.7, at=3),
            dict(kind="receipt", request_id=1, action_id=1, ok=True, down=1.5, at=4),
            dict(kind="network", request_id=1, completed_at=4.9, parsed=5, request=0.5, at=6),
            dict(kind="reconciled", request_id=1, at=5.2),
            dict(kind="promoted", request_id=2, predecessor=1, at=5.3),
            dict(kind="post", request_id=2, action_id=2, at=5.4),
        ]
        def check(*rows):
            return concurrency_evidence(list(map(clean, rows)))
        stats = check(*normal)
        self.assertEqual(stats["admitted_during_l1"], 1)
        self.assertEqual(stats["successor_sends_before_both"], 1)
        self.assertEqual(stats["overlap"], "OBSERVED")
        serial = normal.copy()
        serial[4] = dict(serial[4], request=5.3, upload_end=5.8, at=7)
        self.assertEqual(check(*serial)["overlap"], "NOT_OBSERVED")
        self.assertEqual(check(*normal[:4], *normal[5:])["overlap"], "UNVERIFIED")
        queued = normal.copy()
        queued[4] = dict(queued[4], upload_end=6, at=7)
        self.assertEqual(check(*queued)["overlap"], "NOT_OBSERVED")
        self.assertEqual(check(*queued)["successor_dispatches_before_both"], 1)
        del queued[4]["upload_end"]
        self.assertEqual(check(*queued)["overlap"], "UNVERIFIED")
        late = normal.copy()
        late[6] = dict(normal[6], completed_at=2.2)
        evidence = check(*late)
        self.assertEqual(evidence["successor_dispatches_before_both"], 0)
        self.assertEqual(evidence["successor_sends_before_completion"], 0)
        self.assertEqual(evidence["successor_sends_before_both"], 0)
        self.assertEqual(evidence["successor_sends_before_l1"], 1)
        del late[6]["completed_at"]
        late[4] = dict(late[4], upload_end=4.8, at=5)
        self.assertEqual(check(*late)["overlap"], "UNVERIFIED")
        early = normal[:-1] + [dict(normal[-1], at=3)]
        self.assertIn("premature_successor_input", check(*early)["violations"])
        double = normal + [dict(normal[2], request_id=3, at=2.2)]
        self.assertIn("duplicate_successor", check(*double)["violations"])

    def test_early_click_needs_explicit_seal_and_receipts(self):
        flags = dict(independent=True, scope_verified=True, op="click", ordinal=0, y=16)
        rows = [
            dict(kind="post", request_id=1, action_id=1, at=1, sealed=True, x=5, **flags),
            dict(kind="frame", seq=2, shown=2, at=2),
            dict(kind="request_started", seq=2, request_id=2, predecessor=1, at=2.1),
            dict(kind="receipt", request_id=1, action_id=1, at=3, ok=True, down=1.1),
            dict(kind="early_grant", request_id=2, predecessor=1, at=4),
            dict(kind="post", request_id=2, action_id=2, at=4.1, early=True, x=80, **flags),
            dict(kind="receipt", request_id=2, action_id=2, at=4.5, ok=True, down=4.3),
            dict(kind="network", request_id=1, at=6, completed_at=4.9, parsed=5),
            dict(kind="reconciled",request_id=1,at=6.1),
        ]
        evidence = concurrency_evidence(list(map(clean, rows)))
        self.assertEqual(evidence["violations"], [])
        self.assertEqual(evidence["independent_inputs_before_parent_completion"], 1)
        second = dict(rows[5], action_id=3, ordinal=1, x=120, at=4.2)
        receipt = dict(rows[6], action_id=3, down=4.4, at=4.45)
        def pair(other):
            return concurrency_evidence(list(map(clean, rows[:6] + [other, receipt] + rows[6:])))
        self.assertEqual(pair(second)["independent_inputs_before_parent_completion"], 2)
        self.assertEqual(pair(second)["violations"], [])
        for change in (dict(x=90), dict(x=9), dict(ordinal=2), dict(independent=False), dict(scope_verified=False)):
            self.assertIn("unsafe_early_input", pair(dict(second, **change))["violations"])
        post_parse = rows.copy()
        post_parse[7] = dict(rows[7],completed_at=4.2)
        self.assertEqual(concurrency_evidence(post_parse)["independent_inputs_before_parent_completion"], 0)
        self.assertIn("unreconciled_early_parent", concurrency_evidence(rows[:-1])["violations"])
        for index, delta in [(0, dict(sealed=False)), (3, dict(at=4.2)), (5, dict(x=36)),
                             (5, dict(scope_verified=False)), (5, dict(ordinal=1)), (5, dict(op="pressKey"))]:
            altered = rows.copy()
            altered[index] = dict(altered[index], **delta)
            self.assertIn("unsafe_early_input", concurrency_evidence(list(map(clean, altered)))["violations"])

    def test_precompletion_and_warmup_feedback(self):
        rows = [
            dict(kind="post", request_id=1, action_id=1, seq=1, at=2.9),
            dict(kind="feedback", request_id=1, action_id=1, seq=1, at=3.01, visual_feedback_observed=True),
            dict(ROWS[1], request_id=2, parsed=3.9, first_action_ready=3.5),
            dict(ROWS[2], request_id=2, action_id=2),
            dict(ROWS[-1], request_id=2, action_id=2),
        ]
        stats = metrics(BOARD, list(map(clean, rows)))
        self.assertEqual(stats["l3_observed"], 0)
        self.assertEqual(stats["posts_before_parsed"], 1)
        self.assertEqual(stats["downs_before_parsed"], 1)
        self.assertAlmostEqual(stats["segments_ms"]["first_action_ready_to_post"]["median"], 200)

    def test_repeat_cost(self):
        rows = [{"kind":"request_started", "request_id":i, "seq":7, "intent_version":1, "at":3+i}
                for i in [1, 2]]
        self.assertIsNone(metrics(BOARD, rows)["repeated_frame_reasoning_tokens"])
        rows.append({"kind":"network", "request_id":2, "at":6, "reasoning_tokens":13})
        self.assertEqual(metrics(BOARD, rows)["repeated_frame_reasoning_tokens"], 13)
        self.assertAlmostEqual(metrics(BOARD, ROWS)["segments_ms"]["action_to_next_action"]["median"], 1900)

    def test_lifecycle(self):
        extra = [
            {
                "kind": k,
                "at": 4,
                "seq": 7,
                "state_version": 1,
                "intent_version": 2,
                "frame_seq": 8,
                "provisional": True,
                "duplicate": False,
                "target_changed": True,
                "width": 64,
                "height": 32,
                "body": "private",
                "target": 3,
                "server_created": 123,
                "model_mismatch": 0,
            }
            for k in [
                "request_started",
                "authorized",
                "feedback",
                "visual_feedback_observed",
                "visual_feedback_unknown",
                "stale",
                "first_token",
                "intent",
            ]
        ]
        safe = [clean(r) for r in extra]
        for source, row in zip(extra, safe):
            self.assertEqual(
                row, {k: v for k, v in source.items() if k not in ("body", "target")}
            )
        rows = (
            ROWS
            + safe * 2
            + [
                clean({"kind": "cancellation", "at": 5, "intent_version": 2}),
                {"kind": "request_started", "seq": 10, "at": 5},
                clean(
                    {
                        "kind": "network",
                        "seq": 10,
                        "at": 6,
                        "request_bytes": 0,
                        "response_bytes": -1,
                        "prompt_cache_hit_tokens": 0,
                        "prompt_cache_miss_tokens": 42,
                        "image_bytes": 123,
                        "encoded_bytes": None,
                    }
                ),
                {"kind": "post", "seq": 11, "at": 7},
            ]
        )
        result = metrics(BOARD, rows)
        self.assertEqual(result["unique_requests"], 3)
        self.assertEqual(result["unique_starts"], 2)
        for k in ("stale", "cancelled", "missing_receipts"):
            self.assertEqual(result[k], 1)
        self.assertEqual(result["stale_reject_rate"], 1 / 3)
        conn = result["connection"]
        self.assertEqual(conn["request_bytes"]["coverage"], 1 / 3)
        self.assertEqual(conn["request_bytes"]["total"], 0)
        self.assertIsNone(conn["response_bytes"]["total"])
        for name, total in (
            ("prompt_cache_hit_tokens", 0),
            ("prompt_cache_miss_tokens", 42),
            ("image_bytes", 123),
        ):
            self.assertEqual(conn[name]["total"], total)
            self.assertEqual(conn[name]["coverage"], 1 / 3)
        self.assertIsNone(conn["encoded_bytes"]["total"])
        minimal = {"kind": "network", "seq": 1, "at": 2}
        self.assertEqual(clean(minimal), minimal)
        flags = {
            "kind": "feedback",
            "at": 3,
            "visual_feedback_observed": False,
            "visual_feedback_unknown": True,
        }
        self.assertEqual(clean(flags), flags)

    async def test_observer(self):
        proc = Mock(pid=72, returncode=None)

        def sample(pid):
            self.assertEqual(pid, 72)
            proc.returncode = 0
            return 10, 200

        rows = []
        with (
            patch(observe.__module__ + ".task_reader", return_value=sample),
            patch("asyncio.sleep", side_effect=[None]),
        ):
            await observe(proc, rows)
        self.assertEqual(rows[0][1:], (10, 200))
        result = process_metrics(
            [(2, 0, 900), (3, 0, 10), (5, 3000000000, 20), (64, 4000000000, 999)], 63
        )
        self.assertEqual(result["cpu_percent"], 150)
        self.assertEqual(result["peak_rss_bytes"], 20)
        self.assertIsNone(process_metrics([], 63)["peak_rss_bytes"])
        self.assertIsNone(process_metrics([(4, 0, 1)], 63)["cpu_percent"])

    def test_alignment(self):
        result = metrics(BOARD, ROWS + [ROWS[1]])
        self.assertEqual(result["unique_requests"], 2)
        self.assertEqual(result["accuracy"], 0.5)
        self.assertEqual(result["accuracy_including_unfinished"], 1 / 3)
        self.assertEqual(result["receipt_dispatch_overlap"], 1)
        self.assertAlmostEqual(result["segments_ms"]["post_to_down"]["mean"], 100)
        self.assertEqual(metrics(BOARD, ROWS[:-1])["missing_receipts"], 1)
        with self.assertRaises(ValueError):
            metrics(BOARD[:-1], ROWS)

    def test_network_and_hit(self):
        board = [dict(r) for r in BOARD]
        board[4].update(x=20.5, y=30.5, input=3.79)
        rows = [dict(r) for r in ROWS]
        rows[1].update(upload_end=3.3, headers=3.45, model_ms=300)
        rows[2].update(x=20, y=30)
        rows += [
            {"kind": "decision", "seq": 1, "request": 2, "at": 2.5, "model_ms": 500},
            {
                "kind": "network",
                "seq": 1,
                "at": 4,
                "connection_reused": 0,
                "dns_ms": 80,
            },
            {"kind": "frame", "seq": 10, "shown": 3.3, "received": 3.4, "at": 3.4},
            {
                "kind": "network",
                "seq": 7,
                "at": 6,
                "connection_reused": 1,
                "proxy": 0,
                "request_send_ms": 4,
                "response_bytes": 300,
                "body": "private",
                "clipboard": "private",
            },
        ]
        safe = [clean(r) for r in rows]
        self.assertNotIn("private", json.dumps(safe))
        result = metrics(board, safe)
        conn = result["connection"]
        self.assertEqual(conn["connection_reused"], {"observed": 1, "count": 1})
        self.assertEqual(conn["proxy"], {"observed": 1, "count": 0})
        self.assertEqual(conn["dns_ms"], {"n": 0, "mean": None})
        self.assertEqual(result["segments_ms"]["model"]["mean"], 300)
        self.assertEqual(result["frames_during_decision"], 1)
        self.assertEqual(result["frames_during_pending_receipt"], 1)
        hit = result["per_hit"][0]
        self.assertEqual(hit["seq"], 7)
        parts = hit["segments_ms"]
        self.assertEqual(parts["body_upload"], 4)
        self.assertAlmostEqual(parts["upload_end_to_headers"], 150)
        self.assertAlmostEqual(parts["down_to_board_down"], 200)
        self.assertIsNone(parts["headers_to_first_token"])
        duplicate = [dict(r, seq=8) for r in safe if r["seq"] == 7]
        self.assertIsNone(metrics(board, safe + duplicate)["per_hit"][0]["seq"])
        rows[2]["x"] = 40
        self.assertIsNone(metrics(board, rows)["per_hit"][0]["seq"])

    def test_stop(self):
        for reason in ("monitor_lost", "model_failed", "post_failed", "capture_error"):
            self.assertEqual(
                clean({"kind": "stopped", "at": 0, "reason": reason})["reason"], reason
            )
        self.assertEqual(
            clean({"kind": "stopped", "at": 0, "reason": "private"})["reason"],
            "redacted",
        )

    async def test_board_failure(self):
        stream = asyncio.StreamReader()
        stream.feed_data(b'{"kind":"capture_error","at":1,"body":"private"}\n')
        proc = Mock(stdout=stream, returncode=1, wait=AsyncMock())
        exe = Path(sys.executable)
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch("asyncio.create_subprocess_exec", return_value=proc),
        ):
            result = await run_trials("placeholder", exe, exe, Path(tmp), [1])
            self.assertEqual(result[0]["error"], "board capture_error")

    async def simulate(self, failure, lease=False, native_tools=False, stop=None, complete=True, board_first=False):
        key = "test-only-placeholder"

        def process(rows):
            proc = Mock(
                pid=33,
                returncode=None,
                stdout=asyncio.StreamReader(),
                wait=AsyncMock(),
                stdin=Mock(drain=AsyncMock()),
            )
            for row in rows:
                proc.stdout.feed_data(json.dumps(row).encode() + b"\n")
            proc.terminate.side_effect = proc.stdout.feed_eof
            return proc

        board = process(BOARD if not stop or board_first else BOARD[:-1])
        mimi = process([dict(row, extra=key) for row in ROWS])
        mimi.pid = 72

        def close_target():
            board.stdout.feed_eof()
            if not failure:
                mimi.terminate.assert_not_called()
                for row in [
                    dict(kind="stopped", at=63, reason="target_exited"),
                    dict(kind="network", seq=7, at=64, total_tokens=12),
                ]:
                    mimi.stdout.feed_data(json.dumps(row).encode() + b"\n")
                mimi.stdout.feed_eof()

        board.terminate.side_effect = close_target
        if stop:
            mimi.stdout.feed_data(json.dumps(dict(kind="stopped", reason=stop, at=7)).encode() + b"\n")
            mimi.stdout.feed_eof()

            def finish_board():
                if not board_first and not board.stdout.at_eof():
                    if complete:
                        board.stdout.feed_data(json.dumps(BOARD[-1]).encode() + b"\n")
                    board.stdout.feed_eof()

            mimi.terminate.side_effect = finish_board
        elif failure:
            mimi.stdout.feed_data(b"invalid\n")
        exe = Path(sys.executable)
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.dict(os.environ, DEEPSEEK_API_KEY=key),
            patch(
                "asyncio.create_subprocess_exec", side_effect=[board, mimi]
            ) as launch,
        ):
            with patch(observe.__module__ + ".task_reader", return_value=None):
                results = await run_trials(
                    None if lease else key, exe, exe, Path(tmp), [1, 2] if failure else [1],
                    key_lease=lease, native_tools=native_tools
                )
            self.assertEqual(results[0]["status"], "FAIL" if failure else "PASS")
            if not failure:
                self.assertEqual(results[0]["connection"]["total_tokens"]["total"], 12)
            self.assertEqual(launch.call_count, 2)
            self.assertEqual(launch.call_args_list[0].args, (str(exe), "1"))
            for call in launch.call_args_list:
                self.assertNotIn("DEEPSEEK_API_KEY", call.kwargs["env"])
                self.assertNotIn(key, call.args)
            self.assertNotIn("--limit", launch.call_args.args)
            self.assertNotIn("--seconds", launch.call_args.args)
            self.assertEqual("--native-tools" in launch.call_args.args, native_tools)
            if lease:
                self.assertIn("--key-lease", launch.call_args.args)
                self.assertNotIn("--key-stdin", launch.call_args.args)
                self.assertEqual(launch.call_args.kwargs["stdin"], asyncio.subprocess.DEVNULL)
                mimi.stdin.write.assert_not_called()
            else:
                mimi.stdin.write.assert_called_once_with((key + "\n").encode())
            for proc in (board, mimi):
                proc.terminate.assert_called_once()
            for path in Path(tmp).glob("round-1/*"):
                self.assertNotIn(key, path.read_text())

            return results[0]

    async def test_passive_completion(self):
        for reason in ("feedback_unknown", "model_failed", "done"):
            result = await self.simulate(True, stop=reason)
            self.assertEqual(result["reason"], reason)
            self.assertEqual(result["active_seconds"], 4)
            self.assertEqual(result["hits_per_second"], 1 / 60)
            self.assertEqual(result["p95_ms"], 1000)
            self.assertEqual(result["misses"], 1)
            self.assertEqual(result["unfinished"], 1)
        late = await self.simulate(True, stop="done", board_first=True)
        self.assertEqual(late["active_seconds"], 4)
        self.assertEqual(late["reason"], "done")
        missing = await self.simulate(True, stop="done", complete=False)
        self.assertEqual(missing["error"], "runtime ended early done: board early EOF")
        self.assertNotIn("hits", missing)
        for reason in ("takeover", "post_failed"):
            result = await self.simulate(True, stop=reason)
            self.assertIn(reason, result["error"])
            self.assertNotIn("hits", result)

    async def test_lease(self):
        await self.simulate(False, lease=True)
        for key, lease in [(None, False), ("placeholder", True)]:
            with self.assertRaises(ValueError):
                await run_trials(key, None, None, None, [1], key_lease=lease)

    def test_visual_fields(self):
        for state in ("initial", "unchanged", "changed", "target_changed", "outside_target"):
            row = dict(at=0, kind="frame", visual_state=state, relevant=False)
            self.assertEqual(clean(row), row)
        for kind, level in [("receipt", "L1"), ("feedback", "L3"), ("feedback_deferred", "L3")]:
            row = dict(at=0, kind=kind, level=level)
            self.assertEqual(clean(row), row)
        for reason in ("feedback_unknown", "target_exited"):
            row = dict(at=0, kind="stopped", reason=reason)
            self.assertEqual(clean(row), row)
        self.assertEqual(clean(dict(at=0, kind="frame", visual_state="private", level="private",
                                    relevant=1)), {"kind": "frame", "at": 0})

    async def test_round(self):
        await self.simulate(False)

    async def test_invalid_no_retry(self):
        await self.simulate(True)

    def test_reused_frame_late_usage(self):
        rows = [
            ROWS[0],
            dict(ROWS[1], request_id=1, encode_start=3.05, base64_end=3.15),
            dict(ROWS[1], request_id=2, request=4),
            dict(ROWS[2], request_id=1, action_id=1),
            dict(ROWS[-1], request_id=1),
            dict(kind="request_started", request_id=1, seq=7, at=3.1),
            dict(kind="stopped", reason="deadline", at=63),
            dict(kind="network", request_id=2, seq=7, at=64, total_tokens=10,
                 protocol_h2=1, prompt_cache_hit_tokens=3, prompt_cache_miss_tokens=1),
        ]
        result = metrics(BOARD, list(map(clean, rows)))
        self.assertEqual(result["scored_requests"], 2)
        self.assertEqual(result["missing_usage"], 1)
        self.assertEqual(result["cache_hit_rate"], .75)
        self.assertIsNone(result["connection"]["total_tokens"]["per_success"])
        self.assertEqual(result["l2_matched"], 0)
        for name in ("encode_critical", "preencode_overlap"):
            self.assertAlmostEqual(result["segments_ms"][name]["p99"], 50)
        rows.append(dict(kind="network", request_id=1, seq=7, at=65, total_tokens=5))
        self.assertEqual(metrics(BOARD, rows)["connection"]["total_tokens"]["per_success"], 15)
        with self.assertRaises(ValueError):
            clean(dict(rows[-1], request_id=1.2))

    def test_persistent_clicks(self):
        meta = dict(request_id=8, task_id="01234567-89ab-cdef-0123-456789abcdef",
                    geometry_epoch=1, target_epoch=2, target_id="private", intent_version=3)
        rows = [
            ROWS[0], ROWS[3],
            dict(ROWS[1], **meta, model_ms=300),
            dict(meta, kind="network", at=6, total_tokens=12, ttfb_ms=40),
            dict(meta, kind="semantic_registered", at=3.6),
            dict(meta, kind="tracking_ready", at=3.61),
            dict(meta, kind="spatial_ready", at=3.62),
            dict(meta, kind="observation_requested", at=5, duplicate=True),
            dict(meta, kind="plan_invalidated", at=6),
            dict(meta, kind="target_unavailable", at=7),
        ]
        for aid, seq, at in [(1, 7, 3.7), (2, 9, 5.5)]:
            rows.extend([
                dict(meta, kind="post", action_id=aid, local=True, seq=seq, at=at, x=1, y=2),
                dict(meta, kind="receipt", action_id=aid, seq=seq, at=at+.2, down=at+.1, ok=True),
                dict(meta, kind="feedback", action_id=aid, at=at+.3, visual_feedback_observed=True),
            ])
        board = list(BOARD)
        board[4] = dict(board[4], x=1, y=2)
        safe = list(map(clean, rows))
        self.assertNotIn("private", json.dumps(safe))
        self.assertEqual(safe[2]["target_epoch"], 2)
        result = metrics(board, safe)
        p = result["persistent"]
        for key in ("semantic_registered", "requests", "observation_requested",
                    "duplicate_events", "tracking_ready", "spatial_ready",
                    "plan_invalidated", "target_unavailable"):
            self.assertEqual(p[key], 1)
        self.assertEqual((p["local_posts"], p["local_receipts"], p["local_ok"]), (2, 2, 2))
        self.assertEqual([a["seq"] for a in p["per_action"]], [7, 9])
        self.assertAlmostEqual(p["per_action"][1]["post_to_down_ms"], 100)
        self.assertEqual(result["connection"]["total_tokens"]["total"], 12)
        self.assertEqual(result["segments_ms"]["model"]["n"], 1)
        self.assertNotIn("decision_to_post", result["segments_ms"])
        self.assertEqual(result["parsed_action_pairs"], 0)
        self.assertEqual((result["l1_ok"], result["l2_hits"], result["l3_observed"]), (2, 1, 2))
        hit = result["per_hit"][0]["segments_ms"]
        self.assertIsNone(hit["ttfb"])
        self.assertIsNone(hit["request_to_parsed"])
        self.assertAlmostEqual(hit["post_to_down"], 100)
        replay = metrics(board, safe + [safe[-3]])
        self.assertEqual(replay["persistent"]["deduplicated_posts"], 1)
        self.assertEqual(replay["posted_actions"], 2)
        self.assertIn("duplicate_post", replay["concurrency"]["violations"])

    def test_local_after_warmup(self):
        rows = [dict(kind="decision", request_id=1, request=1, at=2),
                dict(kind="post", request_id=1, action_id=4, local=True, at=4)]
        result = metrics(BOARD, rows)
        self.assertEqual(result["persistent"]["requests"], 0)
        self.assertEqual(result["missing_receipts"], 1)
        self.assertIsNone(result["persistent"]["per_action"][0]["post_to_receipt_ms"])

    def test_receipt_without_board_hit(self):
        board = BOARD[:4] + [dict(BOARD[-1], hits=0, misses=0)]
        result = metrics(board, ROWS)
        self.assertEqual(result["l1_ok"], 2)
        self.assertEqual(result["l2_hits"], 0)
        self.assertEqual(result["l3_observed"], 0)
        self.assertIsNone(result["connection"]["total_tokens"]["per_success"])

    def test_validated_and_superseded(self):
        board = list(BOARD)
        board[4] = dict(board[4], x=20, y=30)
        rows = [
            ROWS[0], dict(ROWS[1], request_id=2),
            dict(ROWS[2], request_id=2, x=20, y=30),
            dict(ROWS[-1], request_id=2),
            dict(kind="validated", request_id=2, seq=7, at=3.65),
            dict(kind="request_started", request_id=1, seq=7, at=3.1),
            dict(kind="request_started", request_id=2, seq=7, at=3.2),
            dict(kind="network", request_id=2, seq=7, at=4, request=3.2),
            dict(kind="network", request_id=2, seq=7, at=64, total_tokens=12),
            dict(kind="network", request_id=1, seq=7, at=64, superseded=1),
        ]
        self.assertEqual(clean(rows[4]), rows[4])
        result = metrics(board, list(map(clean, rows)))
        self.assertEqual(result["scheduled_requests"], 2)
        self.assertEqual(result["unique_starts"], 2)
        for name in ("superseded", "unique_requests", "scored_requests"):
            self.assertEqual(result[name], 1)
        self.assertEqual(result["missing_usage"], 0)
        for name, ms in [("decision_to_validated", 50), ("validated_to_down", 150)]:
            self.assertAlmostEqual(result["segments_ms"][name]["mean"], ms)
            self.assertAlmostEqual(result["per_hit"][0]["segments_ms"][name], ms)
        with self.assertRaises(ValueError):
            clean(dict(rows[-1], superseded=2))
        with self.assertRaises(ValueError):
            metrics(board, rows + [dict(rows[-2], total_tokens=13)])

    async def test_native_tools_opt_in(self):
        await self.simulate(False, native_tools=True)

    def test_batch_after_stale(self):
        board = list(BOARD)
        board[4] = dict(board[4], x=20.5, y=30.5)
        rows = [
            ROWS[0],
            dict(kind="stale", at=3.1, request_id=1),
            dict(ROWS[1], request_id=2),
            dict(ROWS[2], request_id=2, action_id=8, x=0, y=0),
            dict(ROWS[2], request_id=2, action_id=9, x=20, y=30, at=3.75),
            dict(ROWS[-1], request_id=2, action_id=9),
            dict(ROWS[-1], request_id=2, action_id=8, down=3.72, at=3.73),
            dict(kind="network", at=64, request_id=2, total_tokens=17),
        ]
        for aid in (8, 9):
            rows.append(dict(kind="validated", request_id=2, action_id=aid, at=3.65))
            rows.append(dict(kind="visual_feedback_observed", request_id=2,
                             action_id=aid, at=4))
        result = metrics(board, list(map(clean, rows)))
        self.assertEqual(result["l1_ok"], 2)
        self.assertEqual(result["l3_observed"], 2)
        self.assertEqual(result["per_hit"][0]["action_id"], 9)
        self.assertEqual(result["segments_ms"]["request_to_parsed"]["n"], 1)
        self.assertEqual(result["segments_ms"]["validated_to_down"]["n"], 2)
        self.assertAlmostEqual(result["per_hit"][0]["segments_ms"]["post_to_down"], 50)
        self.assertEqual(result["connection"]["total_tokens"]["total"], 17)
        rows.append(dict(ROWS[2], request_id=2, action_id=10, at=4))
        self.assertEqual(metrics(board, rows)["missing_receipts"], 1)
        with self.assertRaisesRegex(ValueError, "ambiguous action"):
            metrics(board, rows + [dict(ROWS[-1], request_id=2)])
