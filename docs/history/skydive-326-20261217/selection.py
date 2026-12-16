"""Retrospective sensitivity. Rank with native data only, one vote per mask."""

import csv
import sys
from concurrent.futures import ProcessPoolExecutor
from fractions import Fraction
from itertools import product

import audit
import numpy as np


def test(params):
    px, py, cutoff, tie = params
    step = Fraction(47, 18)
    origin = np.array([1184, 526])
    stats = np.zeros((len(rows), 9))
    for mask, members in groups:
        pt, direction, _, _ = audit.select(mask, origin, step, px, py, cutoff, tie)
        k = (pt + np.arange(9)[:, None] * direction + 4) // 8
        for i in members:
            stats[i] = np.linalg.norm(k * float(step) - origin - actual[i], axis=1)
    eq = stats < 0.001
    return [
        [
            px / 4,
            py / 4,
            cutoff,
            tie,
            j / 8,
            int(eq[:, j].sum()),
            int(eq[first, j].sum()),
            round(float(weights @ eq[:, j]), 8),
            round(float(weights @ stats[:, j]) / len(first), 10),
        ]
        for j in range(9)
    ]


def init():
    global rows, actual, masks, hashes, first, groups, weights
    audit.configure(selection=True)
    rows = [r for r in audit.read("trajectory/clicks.csv") if r["run"] == "native"]
    actual = np.array([[float(r["x"]), float(r["y"])] for r in rows])
    masks = [m for _, _, m in audit.sequence()]
    hashes = [r["mask_sha256"] for r in rows]
    first = [hashes.index(h) for h in dict.fromkeys(hashes)]
    groups = [
        (masks[i], [j for j, h in enumerate(hashes) if h == hashes[i]]) for i in first
    ]
    assert len(first) == 130 and all(
        audit.sha256(m.tobytes()).hexdigest() == h
        for m, h in zip(masks, hashes, strict=True)
    )
    weights = np.array([1 / hashes.count(h) for h in hashes])


if __name__ == "__main__":
    audit.configure(selection=True)
    with ProcessPoolExecutor(4, initializer=init) as executor:
        tasks = list(product(range(4), range(4), (25, 50, 75), ("bounds", "centroid")))
        results = [r for batch in executor.map(test, tasks) for r in batch]
    results.sort(key=lambda r: (-r[-2], r[-1]))
    with open(sys.argv[2], "w") as f:
        writer = csv.writer(f, lineterminator="\n")
        writer.writerow(
            [
                "px",
                "py",
                "area",
                "tie",
                "shift",
                "clicks_exact",
                "first_exact",
                "equal_mask_score",
                "equal_mask_mean_pt",
            ]
        )
        writer.writerows(results)
    for r in results[:10]:
        print(r)
