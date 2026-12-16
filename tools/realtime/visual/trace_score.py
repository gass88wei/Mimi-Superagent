"""Read only recorded trace files. Raw coordinates in top-left logical points."""
import argparse
import csv
import json
import math
import statistics as stats
from pathlib import Path


def load(path):
    with path.open() as f:
        return [json.loads(line) for line in f]


def write(path, rows):
    with path.open("w") as f:
        w = csv.DictWriter(f, fieldnames=list(dict.fromkeys(k for r in rows for k in r)),
                           lineterminator="\n")
        w.writeheader()
        w.writerows(rows)


def point(e):
    return e["x"],e["y"]


def run(root, name, cases):
    log = load(root/name/"sky.jsonl")
    assert log[-1]["kind"] == "complete"
    vis = {e["turn"]:e for e in log if e["kind"]=="visible"}
    downs = [e for e in log if e["kind"]=="down"]
    pid = {e["source"] for e in log if e["kind"]=="input_source"}
    assert len(pid)==1 and len(downs)==len(cases)==len(vis)
    moves = [e for e in log if e["kind"]=="move" and e["source"] in pid]
    assert all(e["case"]==i and e["shown"]==vis[i]["shown"] for i,e in enumerate(downs,1))
    fields = "origin_x origin_y window_w window_h screen_w screen_h pixel_w pixel_h scale mode".split()
    assert len({tuple(v[k] for k in fields) for v in vis.values()})==1
    geometry = {k:vis[1][k] for k in fields}
    w = geometry["screen_w"]
    def residual(p, step):
        return abs(p - round(p/step)*step)
    def fit(samples):
        points = [e[k]+geometry["origin_"+k] for e in samples for k in "xy"]
        return [n for n in range(1,w+1) if all(residual(p,w/n)<.001 for p in points)]
    # Select from the repeated pair only. Verify on all other shapes and translations.
    widths=fit(downs[:20])
    assert widths
    step=w/min(widths)
    out=[]
    for i,(case,e) in enumerate(zip(cases,downs)):
        global_xy = [e[k]+geometry["origin_"+k] for k in "xy"]
        r = dict(run=name, **case, **geometry, x=e["x"], y=e["y"], hit=int(e["correct"]),
                 gx=global_xy[0], gy=global_xy[1], shown=e["shown"], down=e["down"],
                 input=e["input"], elapsed_ms=1000*(e["down"]-e["shown"]),
                 step=step, kx=round(global_xy[0]/step), ky=round(global_xy[1]/step),
                 err=max(residual(p,step) for p in global_xy),
                 fixed_err=max(residual(p,47/18) for p in global_xy),
                 width1152_err=max(residual(p,w/1152) for p in global_xy))
        prev = downs[i-1] if i else None
        path=[m for m in moves if e["shown"] <= m["input"] <= e["input"]]
        r["moves"]=len(path)
        if path:
            r["motion_ms"]=1000*(e["input"]-path[0]["input"])
            r["first_move_ms"]=1000*(path[0]["input"]-e["shown"])
            r["end_gap"]=math.dist(point(path[-1]),point(e))
        if prev and path and math.dist(point(e),point(prev))>0:
            ax,ay=point(prev)
            dx,dy=e["x"]-ax,e["y"]-ay
            r["travel"]=math.hypot(dx,dy)
            r["max_cross_track"]=max(abs((m["x"]-ax)*dy-(m["y"]-ay)*dx)/r["travel"] for m in path)
        out.append(r)
    print(name,geometry, "first20",widths,"all",fit(downs),"hits",sum(i["hit"] for i in out))
    print("long",[(r["case"],round(r["elapsed_ms"])) for r in out if r["elapsed_ms"]>3000])
    for field in ["err","width1152_err","fixed_err","elapsed_ms","first_move_ms","motion_ms","max_cross_track","end_gap"]:
        v=sorted(i[field] for i in out[1:] if field in i)
        if v:
            print(field,len(v),stats.median(v),v[math.ceil(.95*len(v))-1],max(v))
    return out


if __name__=="__main__":
    p=argparse.ArgumentParser()
    p.add_argument("root",type=Path)
    args=p.parse_args()
    with (args.root/"frames/cases.csv").open() as f:
        schedule=list(csv.DictReader(f))
    write(args.root/"clicks.csv",[r for name in ("native","scaled") for r in run(args.root,name,schedule)])
