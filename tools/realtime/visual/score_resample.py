"""Fit on the predeclared cases, freeze IDs, and only then score the test rows."""
import argparse
import csv
import gzip
import json
from pathlib import Path

import numpy as np


def errors(predictions, rows):
    actual = np.array([[float(r["x_pt"]),float(r["y_pt"])] for r in rows])
    delta = predictions[:,:,2:] - actual[:,None,:]
    return delta,np.hypot(delta[:,:,0],delta[:,:,1]),np.abs(delta).max(axis=2)<.001


def fit(ids, predictions, rows):
    _,dist,hit = errors(predictions,rows)
    groups = {"box":"box", "centroid":"centroid", "A":"A-", "C":"C-",
              "B":"B-", "B1152":"B-1152-", "B1152zero":"B-1152-0-0-"}
    count,mean = hit.sum(axis=0),dist.mean(axis=0)
    order = np.lexsort((ids,mean,-count))
    return {group:next(str(ids[i]) for i in order if ids[i].startswith(prefix))
            for group,prefix in groups.items()}


def main():
    p=argparse.ArgumentParser()
    p.add_argument("predictions",type=Path)
    p.add_argument("index",type=Path)
    p.add_argument("out",type=Path)
    p.add_argument("--fit",action="store_true")
    args=p.parse_args()
    data=np.load(args.predictions)
    ids, pred=data["ids"], data["predictions"]
    with args.index.open() as f:
        rows=list(csv.DictReader(f))
    assert [int(r["case"]) for r in rows]==list(range(1,43))
    assert [r["split"] for r in rows]==["train"]*21+["test"]*21
    assert len(set(ids))==len(ids) and np.isfinite(pred).all()
    args.out.mkdir(exist_ok=True)
    lock=args.out/"selected.json"
    if args.fit:
        selected=fit(ids,pred[:21],rows[:21])
        with lock.open("x") as f:
            json.dump(selected,f,indent=2)
            f.write("\n")
        print(json.dumps(selected,indent=2))
        return
    selected=json.loads(lock.read_text())
    assert selected==fit(ids,pred[:21],rows[:21])
    mapping={v:k for k,v in enumerate(ids)}
    delta,dist,exact=errors(pred,rows)
    with (args.out/"summary.csv").open("w") as f:
        w=csv.writer(f,lineterminator="\n")
        w.writerow(["family","id","split","exact","n","median_pt","mean_pt","max_pt"])
        for group,key in selected.items():
            for split,idx in (("train",slice(0,21)),("test",slice(21,42))):
                i=mapping[key]
                d=dist[idx,i]
                w.writerow([group,key,split,exact[idx,i].sum(),len(d),np.median(d),d.mean(),d.max()])
    with (args.out/"by_shape.csv").open("w") as f:
        w=csv.writer(f,lineterminator="\n")
        w.writerow(["held_out","family","id","exact","n","mean_pt"])
        for shape in sorted({r["shape"] for r in rows}):
            keep=np.array([r["shape"]!=shape for r in rows])
            fitted=fit(ids,pred[keep],[r for r,k in zip(rows,keep) if k])
            for group,key in fitted.items():
                i=mapping[key]
                w.writerow([shape,group,key,exact[~keep,i].sum(),(~keep).sum(),dist[~keep,i].mean()])
    columns="case split shape edge id observed_x observed_y before_q_x before_q_y pred_x pred_y dx dy residual_pt exact".split()
    with gzip.open(args.out/"all.csv.gz","wt",newline="") as full, (args.out/"heldout.csv").open("w") as short:
        a,b=[csv.writer(f,lineterminator="\n") for f in (full,short)]
        a.writerow(columns)
        b.writerow(columns)
        chosen=set(selected.values())
        for j,r in enumerate(rows):
            fixed=[r[k] for k in ("case","split","shape","edge")]
            for i,key in enumerate(ids):
                values=(*pred[j,i],*delta[j,i],dist[j,i])
                row=[*fixed,key,r["x_pt"],r["y_pt"],*[f"{v:.9f}" for v in values],int(exact[j,i])]
                a.writerow(row)
                if j>=21 and key in chosen:
                    b.writerow(row)


if __name__=="__main__":
    main()
