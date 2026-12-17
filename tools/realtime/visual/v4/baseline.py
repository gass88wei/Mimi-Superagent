"""Replay the frozen dual-region baseline with Mimi's native solver. No provider calls."""
import argparse
import base64
import csv
import hashlib
import json
import math
from pathlib import Path
import statistics
import subprocess
import tempfile

import numpy as np
from PIL import Image

from analyze import read, dump, hit, side


def request(t, im, columns):
    # Only generation geometry and the *preceding* measured position go to Swift.
    cx, cy, hx, hy, sep = (float(t[k]) for k in ("cx","cy","hx","hy","sep"))
    def center(sign, name):
        return dict(x=cx+sign*hx*sep/2, y=cy+sign*hy*sep/2, hole=t["hole"]==name)
    x, y, r, b = im.getbbox()
    crop = np.asarray(im.crop((x,y,r,b)), dtype=np.uint8)
    previous = [float(t[k]) for k in ("prior_x","prior_y")] if t["prior_x"] else None
    return dict(width=r-x, height=b-y, scale=2, x=x/2, y=y/2, a=center(-1,"left"), b=center(1,"right"),
                previous=previous, columns=round(float(t["screen_w"])/float(t["step"])) if columns is None else columns, screenWidth=int(t["screen_w"]),
                ox=float(t["origin_x"]), oy=float(t["origin_y"]),
                data=base64.b64encode(crop.tobytes()).decode("ascii"))


def run(root, out, columns=None):
    src = Path(__file__).resolve().parents[4]
    trials = [t for t in read(root/"clicks.csv") if t["hx"]]
    prior = {(r["run"],r["case"]):r for r in read(root/"scores.csv") if r["method"]=="F05"}
    features = {(t["run"],t["case"]):t for t in read(root/"lobes.csv")}
    rows = []
    with tempfile.TemporaryDirectory() as tmp:
        binary = Path(tmp)/"solver"
        subprocess.run(["swiftc","-O",src/"mac/Realtime/SpatialSolver.swift",
                        src/"mac/RealtimeTests/SpatialProbe.swift","-o",binary], check=True)
        with subprocess.Popen([binary],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True) as proc:
            for t in trials:
                key = t["run"],t["case"]
                with Image.open(root/key[0]/"masks"/(key[1]+".png")) as im:
                    mask = np.asarray(im,dtype=bool)
                    assert hashlib.sha256(np.packbits(mask).tobytes()).hexdigest()==t["hash"]
                    payload = request(t,im,columns)
                proc.stdin.write(json.dumps(payload)+"\n")
                proc.stdin.flush()
                reply = json.loads(proc.stdout.readline())
                if "choices" not in reply:
                    raise ValueError(f"Abstention on {key}. Keep this failure in the experiment.")
                a,b = reply["choices"]
                if key in features:
                    for label,region in zip("AB",(a,b)):
                        for k in ("area","depth"):
                            assert math.isclose(region[k],float(features[key][k+"_"+label])),(key,k,label)
                def record(method,px,py):
                    dx,dy=px-float(t["x"]),py-float(t["y"])
                    ok=hit(mask,px,py)
                    match=side(t,px,py)==t["region"]
                    rows.append(dict(run=t["run"],case=t["case"],group=t["group"],method=method,
                                     chosen=side(t,px,py),actual=t["region"],region=int(match and ok),
                                     score_a=a["score"],score_b=b["score"],px=px,py=py,
                                     x=t["x"],y=t["y"],exact=int(max(abs(dx),abs(dy))<.001),
                                     near=int(max(abs(dx),abs(dy))<=float(t["step"])+.001),
                                     residual=math.hypot(dx,dy),hit=ok))
                original=prior[key]
                record("F05",float(original["px"]),float(original["py"]))
                predicted=reply["choices"][reply["selected"]]
                record("SLQ",predicted["x"],predicted["y"])
                # Label is used only here, after the model-free prediction is complete.
                oracle=reply["choices"][int(t["region"]=="B")]
                record("oracle",oracle["x"],oracle["y"])
    out.mkdir(exist_ok=False,parents=True)
    dump(out/"points.csv",rows)
    summary=[]
    for group in ("B","D","BD","F"):
        for method in ("F05","SLQ","oracle"):
            r=[z for z in rows if z["method"]==method and z["group"] in group]
            counts={k:sum(z[k] for z in r) for k in ("region","exact","near","hit")}
            summary.append(dict(group=group,method=method,n=len(r),**counts,
                                mean_pt=statistics.mean(z["residual"] for z in r)))
            print(summary[-1])
    dump(out/"summary.csv",summary)


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root",type=Path)
    parser.add_argument("out",type=Path)
    parser.add_argument("--columns",type=int,help="Explicit experimental grid, e.g. 1920. F05 is always historical.")
    args=parser.parse_args()
    run(args.root,args.out,args.columns)
