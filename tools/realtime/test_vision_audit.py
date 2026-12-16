import unittest

from tools.realtime.vision_audit import audit, percentiles


class AuditTests(unittest.TestCase):
    def setUp(self):
        self.board = [
            dict(kind="visible", turn=0, shown=1),
            dict(kind="down", turn=0, correct=True),
            dict(kind="visible", turn=1, shown=2),
            dict(kind="down", turn=1, correct=True, down=2.2, x=4.5, y=5.5),
            dict(kind="complete", deadline=62, hits=1, misses=0),
        ]
        ids = dict(seq=8, request_id=3, action_id=3)
        self.runtime = [
            dict(kind="post", at=2.1, x=4, y=5, **ids),
            dict(kind="receipt", at=2.16, down=2.15, ok=True, **ids),
            dict(kind="feedback", shown=2.25, at=2.3, target_changed=True, **ids),
        ]

    def result_for_pair(self):
        return audit(self.board, self.runtime)

    def test_pair(self):
        report = self.result_for_pair()
        self.assertEqual(report["verdict"], "PASS")
        self.assertEqual(report["visible_to_board_down_ms"]["P50"], 200)
        self.assertEqual(report["l1_to_l3_ms"]["P99"], 100)
        self.assertEqual(list(percentiles(range(1, 101)).values()), [50000,90000,95000,99000])

    def test_miss(self):
        self.board[3]["correct"] = False
        self.board[-1].update(hits=0, misses=1)
        report = self.result_for_pair()
        self.assertEqual((report["verdict"], report["misses"], report["false_matches"]),
                         ("FAIL", 1, 1))

    def test_wrong_point(self):
        self.runtime[0]["x"] = 9
        self.assertEqual(self.result_for_pair()["false_matches"], 1)

    def test_unknown(self):
        self.runtime.pop()
        self.assertEqual(self.result_for_pair()["unknowns"], 1)

    def test_ambiguous(self):
        self.runtime.append(dict(self.runtime[0], action_id=4, request_id=4))
        self.assertEqual(self.result_for_pair()["unknowns"], 1)

    def test_incomplete(self):
        self.board.pop()
        self.assertEqual(self.result_for_pair()["verdict"], "NOT_RUN")

    def test_bad_window(self):
        self.board[-1]["deadline"] = 63
        self.assertEqual(self.result_for_pair()["verdict"], "FAIL")

    def test_wrong_id(self):
        self.runtime[1]["action_id"] = 2
        self.assertEqual(self.result_for_pair()["verdict"], "FAIL")

    def add_batch(self):
        self.board[-1:-1] = [
            dict(kind="visible", turn=2, shown=2.21),
            dict(kind="down", turn=2, correct=True, down=2.5, x=7.5, y=8.5),
        ]
        self.board[-1]["hits"] = 2
        ids = dict(seq=8, request_id=3, action_id=5)
        self.runtime.insert(2, dict(kind="post", at=2.22, x=7, y=8, **ids))
        self.runtime.extend([
            dict(kind="receipt", at=2.4, down=2.35, ok=True, **ids),
            dict(kind="feedback", shown=2.55, at=2.6, target_changed=True, **ids),
        ])

    def test_batch_delayed_feedback_and_id_gap(self):
        self.add_batch()
        report = self.result_for_pair()
        self.assertEqual((report["verdict"], report["matched"]), ("PASS", 2))

    def test_stale_request_without_action(self):
        self.runtime.insert(0, dict(kind="stale", request_id=2, seq=6))
        for row in self.runtime[1:]:
            row["action_id"] = 1
        self.assertEqual(self.result_for_pair()["verdict"], "PASS")

    def test_batch_invalid_identity(self):
        self.add_batch()
        for field, value in (("action_id", 3), ("action_id", 2), ("seq", 9)):
            with self.subTest(field=field, value=value):
                rows = [dict(row, **{field: value}) if row["action_id"] == 5 else row
                        for row in self.runtime]
                self.assertEqual(audit(self.board, rows)["reason"], "invalid_trace")

    def test_parent_and_frame_mismatch(self):
        for i, field in ((1, "request_id"), (2, "seq")):
            rows = self.runtime.copy()
            rows[i] = dict(rows[i], **{field: 10})
            self.assertEqual(audit(self.board, rows)["reason"], "invalid_trace")
        self.runtime.insert(0, dict(kind="request_started", request_id=3, seq=7))
        self.assertEqual(self.result_for_pair()["reason"], "invalid_trace")

    def test_same_request_ambiguous_down(self):
        self.runtime.insert(1, dict(self.runtime[0], action_id=4))
        report = self.result_for_pair()
        self.assertEqual((report["matched"], report["unknowns"], report["unmatched_posts"]),
                         (0, 1, 2))
