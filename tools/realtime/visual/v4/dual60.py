"""Build an independent 60s board from all V4 B/D two-lobe stimuli, without click labels."""
import argparse
import csv
import hashlib
import random
from pathlib import Path

from PIL import Image
import numpy as np
from scipy.ndimage import distance_transform_edt


def prepare(root, out, seed):
    with (root/'schedule.csv').open() as f:
        cases=[r for r in csv.DictReader(f) if r["group"] in ("B","D") and r["hx"]]
    assert len(cases)==180
    rng=random.Random(seed)
    # The runtime observes disappearance at the last down. Keep every trial
    # and shuffle until each consecutive foreground pair is disjoint.
    solids={}
    for c in cases:
        with Image.open(root/'masks'/(c['case']+'.png')) as img:
            solids[c['case']]=int.from_bytes(img.tobytes(),'little')
    def separate(a,b):
        return not (solids[a['case']] & solids[b['case']])
    for _ in range(500):
        pending=cases.copy()
        rng.shuffle(pending)
        order=[pending.pop()]
        while pending:
            i=next((j for j,v in enumerate(pending) if separate(v,order[-1])),None)
            if i is None:break
            order.append(pending.pop(i))
        if not pending and separate(order[-1],order[0]):
            cases=order
            break
    else:
        raise ValueError("cannot build a disjoint cyclic order")
    out.mkdir(exist_ok=False,parents=True)
    with (out.parent/"order.csv").open("x") as f:
        w=csv.writer(f,lineterminator="\n")
        w.writerow(["turn","source_case","sha256"])
        prev=None
        for turn,case in enumerate(cases):
            src=root/'frames'/(case['case']+'.png')
            mask=np.asarray(Image.open(src).convert('RGB'))[:,:,2]>205
            assert hashlib.sha256(np.packbits(mask).tobytes()).hexdigest()==case["hash"]
            fresh=mask.copy() if prev is None else mask & ~prev
            if turn==0: first=mask
            if turn==len(cases)-1: assert not np.array_equal(first,mask)
            assert fresh.any(), "adjacent identical targets"
            yy,xx=np.nonzero(fresh)
            crop=fresh[yy.min():yy.max()+1,xx.min():xx.max()+1]
            d=distance_transform_edt(np.pad(crop,1))
            v,u=np.unravel_index(d.argmax(),d.shape)
            idx=int((v-1+yy.min())*1280+(u-1+xx.min()))
            base=out/str(turn+1)
            base.with_suffix('.png').write_bytes(src.read_bytes())
            base.with_suffix('.bits').write_bytes(idx.to_bytes(4,'little')+np.packbits(mask).tobytes())
            w.writerow([turn,case["case"],case["hash"]])
            prev=mask


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('root',type=Path)
    p.add_argument('out',type=Path)
    p.add_argument('--seed',type=int,default=5197396089148017326)
    a=p.parse_args()
    prepare(a.root,a.out,a.seed)
