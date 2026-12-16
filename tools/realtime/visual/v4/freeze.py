"""Compute all point forecasts before live acquisition. No click log argument."""
import csv,hashlib,json,sys
from pathlib import Path
import numpy as np
from PIL import Image
from candidates import predict


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(root,name):
    folder=root/name
    with (folder/'schedule.csv').open() as f:
        trials=list(csv.DictReader(f))
    prev=None
    with (folder/'forecasts.csv').open('x') as f:
        w=csv.writer(f,lineterminator='\n')
        w.writerow(['case','method','px','py'])
        for t in trials:
            a=np.asarray(Image.open(folder/'masks'/(t['case']+'.png')))
            assert hashlib.sha256(np.packbits(a).tobytes()).hexdigest()==t['hash']
            pts=predict(a,name,prev)
            assert sorted(pts)==[f'F{i:02d}' for i in range(1,13)]
            for key,value in sorted(pts.items()):
                w.writerow([t['case'],key,*value])
            prev=pts['F06']  # precommitted proxy, no preceding blind label is read


if __name__=='__main__':
    root=Path(sys.argv[1])
    run(root,sys.argv[2])
