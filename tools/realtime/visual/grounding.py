"""Offline scoring only. Never supply this module or target metadata to an agent."""
import argparse
import csv
import json
import math
import statistics
from collections import defaultdict
from pathlib import Path


def fit(points, screen):
    # Isotropic, zero-phase screen coordinates. Report the coarsest compatible
    # integer width; finer harmonics can produce exactly the same observations.
    width, height = screen
    if not points:
        return None
    coords = [v for pair in points for v in pair]
    def residual(step):
        return max(abs(v - round(v / step) * step) for v in coords)
    step = min((width / n for n in range(1, math.ceil(width) + 1)), key=lambda s: max(0, residual(s) - .001))
    error = residual(step)
    return dict(samples=len(coords), step_pt=step, width=width/step, height=height/step,
                max_error_pt=error, fits_within_001pt=error <= .001,
                fixed_step_error_pt=residual(47/18), width1152_error_pt=residual(width/1152))


def score(rows):
    from tools.realtime.visual_test import summarize
    result = summarize(rows)
    visible = {r["turn"]: r for r in rows if r["kind"] == "visible" and r["turn"]}
    clicks = defaultdict(list)
    for r in rows:
        if r["kind"] == "down" and r["turn"]:
            clicks[r["turn"]].append(r)
    screens = {(r["screen_w"], r["screen_h"], r["scale"], r["moving"]) for r in visible.values()}
    if len(screens) != 1:
        raise ValueError("inconsistent display or mode")
    w, h, scale, moving = screens.pop()
    sizes = {}
    points = []
    for size in (4, 8, 16, 32):
        turns = [i for i, r in visible.items() if r["size_pt"] == size]
        errors, elapsed = [], []
        hits = first = 0
        for i in turns:
            r = visible[i]
            for j, c in enumerate(clicks[i]):
                points.append((c["x"]+r["origin_x"], c["y"]+r["origin_y"]))
                if j == 0:
                    errors.append(math.hypot(c["x"]-r["center_x"], c["y"]-r["center_y"]))
                    first += int(c["correct"])
                if c["correct"]:
                    hits += 1
                    elapsed.append((c["down"]-r["shown"])*1000)
        sizes[size] = dict(visible=len(turns), attempted=len(errors), first_hits=first, hits=hits,
                           unresolved=len(turns)-hits, clicks=sum(len(clicks[i]) for i in turns),
                           median_first_error_pt=statistics.median(errors) if errors else None,
                           median_hit_ms=statistics.median(elapsed) if elapsed else None)
    result.update(screen_pt=[w,h], scale=scale, moving=bool(moving), sizes=sizes, lattice=fit(points,(w,h)))
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--legacy-screen", nargs=2, type=int, metavar=("WIDTH","HEIGHT"))
    args = parser.parse_args()
    with args.log.open() as f:
        if args.legacy_screen:
            w, h = args.legacy_screen
            pts = [(float(r["x_pt"])+(w-640)//2, float(r["y_pt"])+(h-640)//2)
                   for r in csv.DictReader(f) if r["actor"] == "Skydive" and r["outcome"] == "hit"]
            report = fit(pts, (w,h))
        else:
            report = score([json.loads(line) for line in f])
    print(json.dumps(report, indent=2))
