"""Frozen, mask-only V4 hypotheses. All positions are local (x, y) in points.

F01/F02 use the box and area centers. F03..05 maximize Euclidean, Manhattan
and chessboard depth at source pixel centers. F06 is trace_predict's B2 on
the 2 px/pt input. F07..12 are explicit variants, not historical fits.
All peak ties use nearest foreground box center, then row-major order,
except F08 which substitutes the sampled foreground centroid.
"""

import math

import numpy as np
from scipy import ndimage as ndi


_RUNS = {"native": ((1184, 526), 47 / 18), "scaled": ((960, 400), 80 / 33)}


def _center(weights):
    """First moment in array indices (integer indices denote cell centers)."""
    x = weights.sum(axis=0, dtype=float)
    y = weights.sum(axis=1, dtype=float)
    mass = x.sum()
    return (x * np.arange(x.size)).sum() / mass, (y * np.arange(y.size)).sum() / mass


def _extent(occupied):
    indices = np.flatnonzero(occupied)
    return int(indices[0]), int(indices[-1]) + 1


def _box(mask):
    left, right = _extent(mask.any(axis=0))
    top, bottom = _extent(mask.any(axis=1))
    return (left + right - 1) / 2, (top + bottom - 1) / 2


def _peak(field, center, tol=0.0):
    y, x = np.nonzero(field >= field.max() - tol)
    d2 = (x - center[0]) ** 2 + (y - center[1]) ** 2
    i = np.argmax(d2 <= d2.min() + 1e-9)
    return x[i], y[i]


def _axis(start_px, size_px, origin, pitch):
    # Phase .75 is anchored to desktop zero, even on a tight crop.
    first = math.floor((origin + start_px / 2) / pitch - .75) - 2
    last = math.ceil((origin + (start_px + size_px) / 2) / pitch - .75) + 2
    return (np.arange(first, last + 1) + .75) * pitch - origin


def _sample(array, x, y):
    return ndi.map_coordinates(array, np.meshgrid(y, x, indexing="ij"),
                               order=1, prefilter=False)


def _grid(integral, offset, origin, pitch):
    """Area75 via bilinear integral-image evaluation, then chessboard depth."""
    axes, edges = [], []
    for start, length, base in zip(offset, integral.shape[::-1], origin):
        axis = _axis(start, length - 1, base, pitch)
        axes.append(axis)
        # Half a sample pitch in points is one pitch in input pixels.
        centers = np.round(2 * axis - start, 10)
        edge = np.r_[centers - pitch, centers[-1] + pitch]
        # The integral is constant beyond the crop (zero outside foreground).
        edges.append(np.clip(edge, 0, length - 1))
    corners = _sample(integral, *edges)
    area = np.diff(np.diff(corners, axis=0), axis=1)
    low = area >= (.75 - 1e-9) * (2 * pitch) ** 2
    return (*axes, ndi.distance_transform_cdt(low, metric="chessboard").astype(float))


def predict(mask, run, previous=None):
    """Return F01..F12 as float pairs on the global zero lattice, in local pt.

    mask is a nonempty 1280x1280 boolean image. previous is a local point
    or None and affects only F10. Outside the image is background. If area75
    erases the target, all B2-based variants fall back to full-resolution F05.
    """
    origin, step = _RUNS[run]
    mask = np.asarray(mask, dtype=bool)
    if mask.shape != (1280, 1280) or not mask.any():
        raise ValueError("expected a nonempty 1280x1280 mask")

    def project(x, y):
        return tuple(math.floor((float(v) + o) / step + .5 + 1e-10) * step - o
                     for v, o in zip((x, y), origin))

    left, right = _extent(mask.any(axis=0))
    top, bottom = _extent(mask.any(axis=1))
    crop = mask[top:bottom, left:right]
    result = {"F01": project((left + right) / 4, (top + bottom) / 4)}
    x, y = _center(crop)
    result["F02"] = project((left + x + .5) / 2, (top + y + .5) / 2)

    padded = np.pad(crop, 1)
    box = ((padded.shape[1] - 1) / 2, (padded.shape[0] - 1) / 2)
    for key, metric in (("F03", "euclidean"), ("F04", "taxicab"), ("F05", "chessboard")):
        depth = (ndi.distance_transform_edt(padded) if metric == "euclidean"
                 else ndi.distance_transform_cdt(padded, metric=metric))
        x, y = _peak(depth, box)
        result[key] = project((left + x - .5) / 2, (top + y - .5) / 2)
    del padded, depth

    integral = np.zeros((crop.shape[0] + 1, crop.shape[1] + 1))
    crop.cumsum(axis=1, dtype=float, out=integral[1:, 1:])
    integral.cumsum(axis=0, out=integral)
    pitch = step / 2
    u, v, depth = _grid(integral, (left, top), origin, pitch)
    radius = depth.max()
    if not radius:
        result.update({f"F{i:02d}": result["F05"] for i in range(6, 13)})
        return result

    low = depth > 0
    box = _box(low)

    def at(indices):
        x, y = indices
        return project(u[x], v[y])

    x, y = _peak(depth, box)
    result["F06"] = at((x, y))

    # F07: move one B2 cell radially away from the sampled box center.
    # A half-cell could only change rounding toward positive coordinates
    # at phase .75. Ignore even-sized central pixel ties.
    dx, dy = x - box[0], y - box[1]
    delta = pitch / math.hypot(dx, dy) if max(abs(dx), abs(dy)) > .5 else 0.
    result["F07"] = project(u[x] + dx * delta, v[y] + dy * delta)
    result["F08"] = at(_peak(depth, _center(low)))

    # F09: among deepest cells prefer most foreground in a square of
    # half-width twice the maximum depth. Counts avoid floating-point ties.
    size = 4 * int(radius) + 1
    density = ndi.uniform_filter(low.astype(float), size=size, mode="constant")
    counts = np.rint(density * size**2)
    result["F09"] = at(_peak(np.where(depth == radius, counts, -1), box))

    # F10: discount depth by 1/(1 + distance / canvas width).
    result["F10"] = result["F06"]
    if previous is not None:
        distance = np.hypot(u - previous[0], v[:, None] - previous[1])
        result["F10"] = at(_peak(depth / (1 + distance / 640), box, 1e-10))

    # F11: sum depths in pt at N, 2N, 4N with weights 1:2:1. Bilinearly
    # align to B2, retaining only B2 foreground. An empty scale adds zero.
    combined = 2 * pitch * depth
    for h in (step, step / 4):
        a, b, other = _grid(integral, (left, top), origin, h)
        combined += h * _sample(other, (u - a[0]) / h, (v - b[0]) / h)
    result["F11"] = at(_peak(combined * low, box, 1e-9))

    # F12: fourth-power centroid of Gaussian-smoothed depth on foreground.
    # Sigma is a quarter of the maximum depth, at least one B2 cell.
    smooth = ndi.gaussian_filter(depth, sigma=max(1., radius / 4), mode="constant")
    x, y = _center(low * smooth**4)
    result["F12"] = project(u[0] + x * pitch, v[0] + y * pitch)
    return result
