"""Check input pairing, emit compact native hit masks and near-center witness pixels."""
import hashlib,csv,sys
from pathlib import Path
import numpy as np
from PIL import Image
from scipy.ndimage import distance_transform_edt
from collections import Counter


def check(folder):
    rows=list(csv.DictReader(open(folder/'schedule.csv')))
    assert Counter(t['group'] for t in rows)==dict(A=120,B=100,C=100,D=160,E=60,F=60)
    assert all((int(t['case'])>540)==(t['group']=='F') for t in rows)
    assert Counter((int(t['case'])%2,t['rep']) for t in rows if t['kind']=='approach')=={(i,str(j)):20 for i in range(2) for j in range(2)}
    assert set(Counter((r['hash'],r['level']) for r in rows if r['kind']=='approach').values())=={2}
    assert sorted(Counter(r['hash'] for r in rows if r['group']=='E').values())==[10]*6
    prev=np.zeros((1280,1280),bool)
    for i,r in enumerate(rows,1):
        if r['kind']=='approach':
            prevrow=rows[i-2]
            assert prevrow['kind']=='anchor' and all(prevrow[k]==r[k] for k in ('key','level','rep'))
        m=np.asarray(Image.open(folder/'masks'/f'{i}.png'))
        assert m.shape==(1280,1280) and m.dtype==bool
        assert np.array_equal(np.asarray(Image.open(folder/'frames'/f'{i}.png'))>0,m)
        assert hashlib.sha256(np.packbits(m).tobytes()).hexdigest()==r['hash']
        fresh=m & ~prev
        assert fresh.any()
        y,x=np.nonzero(fresh)
        x0,y0=x.min(),y.min()
        crop=np.pad(fresh[y0:y.max()+1,x0:x.max()+1],1)
        depth=distance_transform_edt(crop)
        v,u=np.unravel_index(depth.argmax(),depth.shape)
        assert depth[v,u]>=3
        witness=(y0+v-1)*1280+x0+u-1
        (folder/'frames'/f'{i}.bits').write_bytes(int(witness).to_bytes(4,'little')+np.packbits(m).tobytes())
        prev=m
    print(folder.name,"verified",len(rows),flush=True)
    return rows


if __name__=='__main__':
    f=Path(sys.argv[1])
    a,b=[check(f/n) for n in ('native','scaled')]
    assert Counter(i['hash'] for i in a[:540])==Counter(i['hash'] for i in b[:540])
    unseen={i['hash'] for i in a[540:]+b[540:]}
    assert len(unseen)==120 and not unseen.intersection(i['hash'] for i in a[:540])
