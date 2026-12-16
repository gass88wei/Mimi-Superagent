"""Seeded off-grid targets. The only data sent to the model is rendered pixels."""
import argparse
import csv
import json
import math
import random
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw
from scipy.ndimage import distance_transform_edt

SHAPES = ("square", "bar", "L", "ring", "crescent", "polygon", "button")
BLUE = [82, 158, 250]


def targets():
    rng = random.Random(5197396089148017326)
    last = (320, 320)
    for edge in (96, 64, 128, 64, 128, 96):
        order = list(SHAPES)
        rng.shuffle(order)
        for name in order:
            mask = Image.new("L", (edge, edge))
            d = ImageDraw.Draw(mask)
            def box(a,b,c,e):
                return round(a*edge), round(b*edge), round(c*edge)-1, round(e*edge)-1
            full = box(0,0,1,1)
            if name == "square":
                d.rectangle(full, 1)
            elif name == "bar":
                d.rectangle(box(0,.34,1,.66), 1)
            elif name == "L":
                d.rectangle(box(0,0,.32,1), 1)
                d.rectangle(box(0,.68,1,1), 1)
            elif name == "ring":
                d.ellipse(full,1)
                d.ellipse(box(.21,.21,.79,.79),0)
            elif name == "crescent":
                d.ellipse(full,1)
                d.ellipse(box(.28,.02,1.18,.98),0)
            elif name == "polygon":
                d.polygon([(round(x*(edge-1)),round(y*(edge-1))) for x,y in
                           [(0,.2),(.48,0),(1,.85),(.55,.72),(.16,1)]],1)
            else:
                d.rounded_rectangle(box(0,.12,1,.88),radius=edge//8,fill=1)
                d.ellipse(box(.23,.26,.71,.74),0)
            local = np.rot90(np.asarray(mask),rng.randrange(4))
            while True:
                x,y = rng.randrange(16,625-edge), rng.randrange(16,625-edge)
                center = x+edge//2, y+edge//2
                if math.dist(center,last)>190:
                    last = center
                    break
            target = np.zeros((640,640),bool)
            target[y:y+edge,x:x+edge] = local
            yield name,edge,target


def render(out):
    out.mkdir(exist_ok=False, parents=True)
    for i,(_,_,mask) in enumerate(targets(),1):
        rgb = np.empty((640,640,3),np.uint8)
        rgb[:] = (26,31,43)
        rgb[mask] = BLUE
        Image.fromarray(rgb).save(out/f"{i}.png")
        (out/f"{i}.bgra").write_bytes(Image.fromarray(rgb).convert("RGBA").tobytes("raw","BGRA"))


def compare(log, output):
    rows = [json.loads(l) for l in log.read_text().splitlines()]
    board = rows[0].get("kind") == "ready"
    if board:
        if rows[-1].get("kind") != "complete" or any(r.get("kind")=="unscored_input" for r in rows):
            raise ValueError("Board was incomplete or ambiguous")
        rows = [r for r in rows if r["kind"]=="down"]
    if [r["case"] for r in rows] != list(range(1,43)):
        raise ValueError("Expected one record per image in order")
    results = []
    for item,(name,edge,mask) in zip(rows,targets()):
        y,x = np.nonzero(mask)
        mean = x.mean(), y.mean()
        dist = distance_transform_edt(mask)
        best_y,best_x = np.where(dist==dist.max())
        best = min(zip(best_x,best_y),key=lambda p:math.dist(p,mean))
        actual = (math.floor(item["x"]),math.floor(item["y"])) if board else (item.get("x"),item.get("y"))
        pts = dict(bounds=((x.min()+x.max())/2,(y.min()+y.max())/2),
                   centroid=mean, edt=best, actual=actual)
        result = dict(case=item["case"], shape=name, edge=edge)
        for label, point in pts.items():
            if None in point:
                result[label+"_hit"] = 0
                continue
            u,v = (math.floor(c+.5) for c in point)
            result.update({label+"_x":u, label+"_y":v, label+"_hit":int(mask[v,u]),
                           label+"_margin":round(dist[v,u],3)})
        if item.get("x") is not None:
            point = pts["actual"]
            for label in ["bounds","centroid"]:
                result[label+"_distance"] = round(math.dist(point,pts[label]),3)
            result["edt_distance"] = round(float(np.hypot(best_x-point[0],best_y-point[1]).min()),3)
        if board:
            assert item["correct"] == bool(result["actual_hit"])
            # Test the previously observed lattice, with all tied EDT maxima.
            step, offset = 47/18, 13/9
            observed = np.array([item["x"],item["y"]])
            indices = np.rint((observed-offset)/step)
            err = np.max(np.abs(observed-(offset+step*indices)))
            lines = np.arange(0,245)*step+offset
            cells = np.floor(lines[lines<640]).astype(int)
            best_grid = dist[np.ix_(cells,cells)].max()
            solutions = np.column_stack((best_x,best_y)) + .5
            projected = np.rint((solutions-offset)/step)
            result.update(raw_x=item["x"],raw_y=item["y"],lattice_error=round(float(err),7),
                          projected_edt=int(np.any(np.all(projected==indices,axis=1))) if err<.001 else None,
                          grid_max=round(float(best_grid),3),
                          grid_optimal=int(dist[actual[1],actual[0]]==best_grid) if err<.001 else None,
                          visible_to_down_ms=round(1000*(item["down"]-item["shown"]),3))
        for k in ("ready_ms","reasoning_tokens","model_mismatch","error","calls"):
            if k in item:
                result[k] = item[k]
        results.append(result)
    with output.open("x") as f:
        w=csv.DictWriter(f,fieldnames=list(dict.fromkeys(k for r in results for k in r)),lineterminator="\n")
        w.writeheader()
        w.writerows(results)
    for name in (*SHAPES,"all"):
        group=[r for r in results if r["shape"]==name or name=="all"]
        print(name,len(group),{k:sum(r[k+"_hit"] for r in group) for k in pts})


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    mode=parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--render",type=Path)
    mode.add_argument("--score",nargs=2,type=Path,metavar=("LOG","CSV"))
    arg=parser.parse_args()
    if arg.render:
        render(arg.render)
    else:
        compare(*arg.score)
