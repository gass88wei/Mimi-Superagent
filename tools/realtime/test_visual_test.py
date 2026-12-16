import unittest

from .visual_test import summarize


def events():
    return [
        {"kind": "visible", "turn": 0, "shown": 1},
        {"kind": "down", "turn": 0, "correct": True, "down": 4, "shown": 1},
        {"kind": "visible", "turn": 1, "shown": 5},
        {"kind": "down", "turn": 1, "correct": False, "down": 5.125, "shown": 5},
        {"kind": "down", "turn": 1, "correct": True, "down": 5.5, "shown": 5},
        {"kind": "visible", "turn": 2, "shown": 5.55},
        {"kind": "down", "turn": 2, "correct": True, "down": 6.55, "shown": 5.55},
        {"kind": "visible", "turn": 3, "shown": 6.6},
        {"kind": "complete", "deadline": 65, "hits": 2, "misses": 1, "turn": 3},
    ]


class VisualMetric(unittest.TestCase):
    def test_first_correct_unchanged_clock(self):
        r = summarize(events())
        self.assertEqual((r["hits"], r["misses"], r["unfinished"]), (2, 1, 1))
        self.assertAlmostEqual(r["mean_ms"], 750)
        self.assertAlmostEqual(r["p95_ms"], 1000)

    def test_incomplete_or_bad_clock(self):
        for i, key, v in [
            (4, "down", 4.9),
            (4, "shown", 4.9),
            (6, "down", 65),
            (8, "deadline", 60),
            (8, "kind", "aborted"),
            (8, "hits", 3),
            (8, "misses", 0),
        ]:
            data = events()
            data[i][key] = v
            with self.assertRaises(ValueError):
                summarize(data)
