"""Retrospective fit on existing targets. No network, model, or desktop input."""
import argparse
import itertools
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
from PIL import Image
from scipy.ndimage import distance_transform_cdt, distance_transform_edt, map_coordinates

WIDTHS = (576,720,864,960,1024,1120,1152,1184,1200,1280,1440,1536,1728,1920,2304)
PHASES = (0, .25, .5, .75)
METRICS = ("euclidean", "taxicab", "chessboard")
TIES = ("centroid", "bounds", "first", "last")
STEP, OFFSET = 47/18, 13/9
ORIGIN = (1184, 526)


def quantize(v):
    return OFFSET + STEP * np.floor((v-OFFSET)/STEP + .5 + 1e-10)


def distances(mask, metric):
    if metric == "euclidean":
        return distance_transform_edt(mask)
    return distance_transform_cdt(mask, metric=metric)


def choices(mask, score, x, y):
    """Independent of true clicks. Axes of the candidate pixel centers are in pt."""
    iy, ix = np.nonzero(mask)
    if not len(ix):
        raise ValueError("empty after resampling")
    maxima = np.flatnonzero(score == score.max())
    yy, xx = np.unravel_index(maxima, mask.shape)
    def closest(cx, cy):
        d2 = (xx-cx)**2 + (yy-cy)**2
        return np.flatnonzero(d2 <= d2.min()+1e-9)[0]
    ids = [closest(ix.mean(),iy.mean()), closest((ix.min()+ix.max())/2,(iy.min()+iy.max())/2),
           0, len(maxima)-1]
    return np.stack((x[xx[ids]],y[yy[ids]]),axis=1)


def sample_axis(lo, hi, origin, step, phase):
    # Work on a crop but keep the global sample phase. Two background cells
    # surround every target so that padding cannot change any inner distance.
    first = int(np.floor((lo+origin)/step-phase))-2
    last = int(np.ceil((hi+origin)/step-phase))+2
    return (np.arange(first,last+1)+phase)*step-origin


def masks(pixels, integral, x, y, h):
    # x,y are center coordinates local to the crop. Continuous pixel extent [i,i+1).
    x, y = np.round(x,10),np.round(y,10)
    yield "nearest", pixels[np.ix_(np.floor(y).astype(int),np.floor(x).astype(int))] >= .5
    def bilinear(a,xs,ys):
        return map_coordinates(a,np.meshgrid(ys,xs,indexing="ij"),order=1,prefilter=False)
    yield "linear50", bilinear(pixels,x-.5,y-.5) >= .5-1e-9
    # Bilinear interpolation of an integral image integrates a piecewise
    # constant pixel field exactly for fractional rectangular footprints.
    borders = bilinear(integral,np.r_[x-h/2,x[-1]+h/2],np.r_[y-h/2,y[-1]+h/2])
    coverage = np.diff(np.diff(borders,axis=0),axis=1)/(h*h)
    for cutoff in (25,50,75):
        yield f"area{cutoff}", coverage >= cutoff/100-1e-9


def predict(path):
    # Do not pass the measured click to the prediction worker.
    rgb = np.asarray(Image.open(path).convert("RGB")).astype(float)
    alpha = np.sum((rgb-[26,31,43])*[56.,127.,207.],axis=2) / (56**2+127**2+207**2)
    mask = alpha >= .5
    iy,ix = np.nonzero(mask)
    left,top = ix.min(),iy.min()
    right,bottom = ix.max()+1,iy.max()+1
    x0,y0 = left-32,top-32
    pixels = np.pad(alpha[top:bottom,left:right],32)
    integral = np.pad(pixels.cumsum(0).cumsum(1),((1,0),(1,0)))
    native = pixels >= .5
    xx = np.arange(native.shape[1])+x0+.5
    yy = np.arange(native.shape[0])+y0+.5
    gx = sample_axis(left,right,ORIGIN[0],STEP,0)
    gy = sample_axis(top,bottom,ORIGIN[1],STEP,0)
    assert np.allclose(gx,quantize(gx)) and np.allclose(gy,quantize(gy))
    grid = np.ix_(np.floor(gy).astype(int)-y0,np.floor(gx).astype(int)-x0)
    coords = [[(left+right)/2,(top+bottom)/2],[ix.mean()+.5,iy.mean()+.5]]
    for metric in METRICS:
        d = distances(native,metric)
        coords.extend(choices(native,d,xx,yy))
        coords.extend(choices(native[grid],d[grid],gx,gy))
    for width in WIDTHS:
        h = 3008/width
        for px,py in itertools.product(PHASES,repeat=2):
            x = sample_axis(left,right,ORIGIN[0],h,px)
            y = sample_axis(top,bottom,ORIGIN[1],h,py)
            for _,low in masks(pixels,integral,x-x0,y-y0,h):
                for metric in METRICS:
                    coords.extend(choices(low,distances(low,metric),x,y))
    raw = np.asarray(coords)
    return np.column_stack((raw,quantize(raw)))


def ids():
    yield "box"
    yield "centroid"
    for metric in METRICS:
        for method in ("A","C"):
            for tie in TIES:
                yield f"{method}-{metric}-{tie}"
    for width,px,py,kernel,metric,tie in itertools.product(
            WIDTHS,PHASES,PHASES,("nearest","linear50","area25","area50","area75"),METRICS,TIES):
        yield f"B-{width}-{px}-{py}-{kernel}-{metric}-{tie}"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("images",type=Path)
    parser.add_argument("output",type=Path)
    parser.add_argument("--workers",type=int,default=6)
    args = parser.parse_args()
    names = list(ids())
    with ProcessPoolExecutor(args.workers) as pool:
        predictions = np.stack(list(pool.map(predict,[args.images/f"{i}.png" for i in range(1,43)])))
    assert predictions.shape == (42,len(names),4)
    np.savez_compressed(args.output,ids=names,predictions=predictions)
    print(predictions.shape,flush=True)


if __name__ == "__main__":
    main()
