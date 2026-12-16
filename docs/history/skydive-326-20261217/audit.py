"""Cross-check with integer overlap weights, without resample.py scoring."""

import csv
import sys
from collections import Counter, defaultdict
from fractions import Fraction
from hashlib import sha256
from io import BytesIO
from pathlib import Path
from zipfile import ZipFile

import numpy as np
from PIL import Image
from scipy.ndimage import binary_fill_holes, distance_transform_cdt


def configure(selection=False):
    global data
    if not __debug__:
        raise RuntimeError("Run with assertions enabled")
    if len(sys.argv) != 3:
        raise SystemExit(f"Usage: {sys.argv[0]} SOURCE_ROOT OUTPUT_CSV")

    root = Path(sys.argv[1])

    data = root / "docs/history/realtime-vision-v3-20261217"
    visual = root / "tools/realtime/visual"
    sys.path.insert(0, str(visual))

    # Inputs from bc28d78078502a8ab72241b8c125c1c61c4c16b2.
    for name, digest in {
        "shapes.py": "393b03250fbc5ee68677675cc07579ed9ecad1392d949701bef73d3161aca80f",
        "trace_cases.py": "e4198d8832e0271f31ef252b507f35c7316d75dabefce87aefdac7bdfa9d278e",
        "trace_predict.py": "ab81fd2507d38526169882740674d65f47bc3c43ec996fd020037fea2e41d9df",
        "resample.py": "ab011b7bb102b73b32e0ce6732898308418882d67feb15c25de454adb3dad498",
        "trajectory/clicks.csv": "6b34d8763966ca685b44b38a0aaff08b80730674c1c5163b2f11e39d76bdf2c3",
        "trajectory/predictions.csv": "d666d570e1e5402c4ee6335d7d31aa0e8de4a42913d5569f6b5c6dc3b1ccda0f",
        "shapes/skydive.csv": "7ea5b0c9c8319b698b4ce16e4c0b568f42e358bc15dbfdaec5db88c3e4de6a3e",
        "shapes/resampling/inputs.zip": "5d8f775f40c92f4565edab78491c0ea99aa5e13faa6d4bfee823995bbe46b497",
    }.items():
        if selection and name not in (
            "trace_cases.py",
            "shapes.py",
            "trajectory/clicks.csv",
        ):
            continue
        base = visual if name.endswith(".py") else data
        assert sha256((base / name).read_bytes()).hexdigest() == digest, name


def sequence():
    from trace_cases import sequence as generate

    return generate()


def read(name):
    with (data / name).open() as f:
        return list(csv.DictReader(f))


def select(mask, origin, step, px, py=3, cutoff=75, tie="bounds"):
    """Phases in quarters of a sample. Return global point in eighths of a cell."""
    # Units of 1/(8 * step.denominator) pt. A sample spans half a cell.
    a, unit = step.numerator, step.denominator * 8
    y, x = np.nonzero(mask)
    left, t, r, b = x.min(), y.min(), x.max() + 1, y.max() + 1
    field = mask[t:b, left:r]

    def axis(start, end, offset, phase):
        edges = (np.arange(start, end + 1) + offset) * unit
        i0, i1 = edges[0] // (4 * a) - 3, edges[-1] // (4 * a) + 4
        centers = (4 * np.arange(i0, i1) + phase) * a
        # Exact lengths of intersection with each foreground pixel column/row
        widths = np.diff(np.clip(edges[None, :] - centers[:, None], -2 * a, 2 * a))
        return centers, widths

    u, U = axis(left, r, origin[0], px)
    v, V = axis(t, b, origin[1], py)
    low = (V @ field @ U.T) * 100 >= cutoff * (4 * a) ** 2
    d = distance_transform_cdt(low, metric="chessboard")
    iy, ix = np.nonzero(low)
    yy, xx = np.nonzero(d == d.max())
    if tie == "bounds":
        weight = (xx * 2 - ix.min() - ix.max()) ** 2 + (
            yy * 2 - iy.min() - iy.max()
        ) ** 2
    else:
        weight = (xx * len(ix) - ix.sum()) ** 2 + (yy * len(iy) - iy.sum()) ** 2
    # Secondary ties use the first maximum in row-major order.
    j = np.argmin(weight)
    picked = np.array([u[xx[j]], v[yy[j]]])
    delta = picked - (np.array([left + r, t + b]) + 2 * origin) * (unit // 2)
    direction = np.zeros(2, dtype=int)
    holes = np.any(binary_fill_holes(field) != field)
    if holes:
        axis_id = np.argmax(abs(delta))
        direction[axis_id] = np.sign(delta[axis_id])
    return picked // a, direction, len(xx), int((weight == weight[j]).sum())


def template(m):
    y, x = np.nonzero(m)
    tile = m[y.min() : y.max() + 1, x.min() : x.max() + 1]
    return tile.shape, np.packbits(tile).tobytes()


def compute():
    stimuli = list(sequence())
    from shapes import targets
    from trace_predict import models

    old = list(targets())
    with ZipFile(data / "shapes/resampling/inputs.zip") as z:
        for i, (_, _, m) in enumerate(old, 1):
            with Image.open(BytesIO(z.read(f"inputs/images/{i}.png"))) as im:
                assert np.array_equal(np.asarray(im)[:, :, 2] > 205, m)
    assert len(stimuli) == 163 and len(old) == 42
    templates = {template(m) for _, _, m in stimuli}
    print(
        "Old image ids shared up to translation",
        [i for i, (_, _, m) in enumerate(old, 1) if template(m) in templates],
    )
    clicks = read("trajectory/clicks.csv")
    archive = {
        (p["run"], int(p["case"]), p["method"]): p
        for p in read("trajectory/predictions.csv")
    }
    assert len(archive) == 2282 and len(clicks) == 326
    for run in ("native", "scaled"):
        group = [c for c in clicks if c["run"] == run]
        assert [int(c["case"]) for c in group] == list(range(1, 164))
        width = int(group[0]["screen_w"])

        def fits(n, sample, width=width):
            s = width / n
            return all(
                abs(p - round(p / s) * s) < 0.001
                for r in sample
                for p in (float(r["gx"]), float(r["gy"]))
            )

        ns = [n for n in range(1, width + 1) if fits(n, group[:20])]
        assert fits(min(ns), group) and min(ns) == (1152 if run == "native" else 1056)
        print("Lattices", run, ns)
    baseline = Counter()
    rows = []
    for record in clicks + read("shapes/skydive.csv"):
        case = int(record["case"])
        run = record.get("run", "old")
        if run == "old":
            group, level, mask = old[case - 1]
            assert group == record["shape"] and level == int(record["edge"])
            origin, step = np.array([1184, 526]), Fraction(47, 18)
            xy = np.array([float(record["raw_" + k]) for k in "xy"])
        else:
            group, level, mask = stimuli[case - 1]
            assert group == record["group"] and level == int(record["level"])
            origin = np.array([int(record["origin_" + k]) for k in "xy"])
            step = Fraction(47, 18) if run == "native" else Fraction(80, 33)
            xy = np.array([float(record[k]) for k in "xy"])
            assert sha256(mask.tobytes()).hexdigest() == record["mask_sha256"]
        s = float(step)
        obs = np.rint((xy + origin) / s).astype(int)
        assert np.max(abs(obs * s - origin - xy)) < 0.001
        row = {
            "run": run,
            "case": case,
            "group": group,
            "level": level,
            "mask": sha256(mask.tobytes()).hexdigest(),
            "x": xy[0],
            "y": xy[1],
            "kx": obs[0],
            "ky": obs[1],
            "step": s,
        }
        assert mask[int(xy[1]), int(xy[0])]
        width, n = (2560, 1056) if run == "scaled" else (3008, 1152)
        if run != "old":
            assert np.array_equal(
                xy + origin, [float(record["gx"]), float(record["gy"])]
            )
            assert [int(record["kx"]), int(record["ky"])] == obs.tolist()
            assert int(record["screen_w"]) == width and float(record["step"]) == s
        for method, point0 in models(mask, width, origin, n):
            exact = int(max(abs(point0 - xy)) < 0.001)
            baseline[run, method] += exact
            if run != "old":
                pred0 = archive.pop((run, case, method))
                assert (
                    max(abs(point0 - [float(pred0["pred_" + a]) for a in "xy"])) < 1e-9
                )
                assert int(pred0["exact"]) == exact
            if method in ("A", "B2"):
                row[method + "_x"], row[method + "_y"] = point0
                row[method + "_eq"] = exact
                if method == "A":
                    row["A_pt"] = np.linalg.norm(point0 - xy)
        for px, label, fixed, tie in [
            (3, "B2", "out", "bounds"),
            (2, "phase", "both", "bounds"),
            (2, "ct", "ct_out", "centroid"),
        ]:
            point, direction, count, ties = select(mask, origin, step, px, tie=tie)
            row.update(
                {
                    label + "_maxima": count,
                    label + "_ties": ties,
                    label + "_ux8": point[0],
                    label + "_uy8": point[1],
                    label + "_dirx": direction[0],
                    label + "_diry": direction[1],
                }
            )
            for key, shift in [(label, 0), (fixed, 6)]:
                k = (point + shift * direction + 4) // 8
                pred = k * s - origin
                if key == "B2":
                    assert max(abs(pred - [row["B2_x"], row["B2_y"]])) < 1e-9
                row[key + "_x"], row[key + "_y"] = pred
                assert (max(abs(pred - xy)) < 0.001) == np.array_equal(k, obs)
                diff = k - obs
                row.update(
                    {
                        key + "_dx": diff[0],
                        key + "_dy": diff[1],
                        key + "_pt": np.linalg.norm(pred - xy),
                        key + "_eq": int(not diff.any()),
                        key + "_near": int(abs(diff).max() <= 1),
                        key + "_hit": int(
                            mask[tuple(np.floor(pred[::-1] + 1e-10).astype(int))]
                        ),
                    }
                )
        rows.append(row)
    assert not archive
    print("Frozen models, exact:", dict(baseline))
    return rows


def diagnostics(rows):
    for extra in ("none", "previous", "parity", "previous_and_xy"):
        keys = defaultdict(Counter)
        for i, r in enumerate(rows):
            prev = rows[i - 1] if r["case"] > 1 else None
            aux = {
                "none": None,
                "previous": prev and prev["mask"],
                "parity": r["case"] % 2,
                "previous_and_xy": prev and (prev["mask"], prev["kx"], prev["ky"]),
            }[extra]
            keys[r["run"], r["mask"], aux][int(r["kx"]), int(r["ky"])] += 1
        print(
            extra,
            "keys",
            len(keys),
            "singletons",
            sum(sum(c.values()) == 1 for c in keys.values()),
            "upper bound",
            sum(max(c.values()) for c in keys.values()),
        )
        for key, c in keys.items():
            if len(c) > 1:
                print("  conflict", key, c)
    freq = Counter((r["run"], r["mask"]) for r in rows)
    assert len(freq) == 260
    for k in ("A", "B2", "out", "phase", "both", "ct_out"):
        macro = sum(r[k + "_eq"] / freq[r["run"], r["mask"]] for r in rows) / len(freq)
        print(k, "mask-weighted exact rate", macro)
    for name, rs in [
        ("all", rows),
        ("repeat31 + x31", [r for r in rows if r["group"] in ("repeat31", "x31")]),
        ("remaining", [r for r in rows if r["group"] not in ("repeat31", "x31")]),
    ]:
        print(
            name,
            "paired exact flags (B2,both)",
            Counter((r["B2_eq"], r["both_eq"]) for r in rs),
        )
    assert all(r["B2_dy"] == -1 for r in rows if r["group"] in ("repeat31", "x31"))
    print("beyond one", Counter(r["group"] for r in rows if not r["both_near"]))
    print(
        "euclidean <=1 cell",
        sum(r["both_dx"] ** 2 + r["both_dy"] ** 2 <= 1 for r in rows),
    )
    print(
        "residual share >10pt",
        sum(r["both_pt"] for r in rows if r["both_pt"] > 10)
        / sum(r["both_pt"] for r in rows),
    )


if __name__ == "__main__":
    configure()
    rows = compute()
    diagnostics([r for r in rows if r["run"] != "old"])
    with open(sys.argv[2], "w") as f:
        w = csv.DictWriter(f, fieldnames=rows[0].keys(), lineterminator="\n")
        w.writeheader()
        for row in rows:
            w.writerow(
                {
                    k: round(float(v), 10) if isinstance(v, (float, np.floating)) else v
                    for k, v in row.items()
                }
            )
    for group in ["native", "scaled", "all", "old"]:
        rr = [
            r
            for r in rows
            if (r["run"] != "old" if group == "all" else r["run"] == group)
        ]
        for k in ("B2", "out", "phase", "both", "ct_out"):
            eq = [r[k + "_eq"] for r in rr]
            errors = [r[k + "_pt"] for r in rr]
            print(
                group,
                k,
                len(rr),
                sum(eq),
                sum(r[k + "_near"] for r in rr),
                np.mean(errors),
                np.median(errors),
                max(errors),
                sum(r[k + "_hit"] for r in rr),
            )
        for g in dict.fromkeys(r["group"] for r in rr):
            gg = [r for r in rr if r["group"] == g]
            print(
                g,
                len(gg),
                *[
                    sum(r[k + "_eq"] for r in gg)
                    for k in ("B2", "out", "phase", "both", "ct_out")
                ],
                sum(r["both_near"] for r in gg),
            )
