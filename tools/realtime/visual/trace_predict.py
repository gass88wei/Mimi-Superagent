"""Apply frozen algorithms to captured stimuli. No fitting on the new clicks."""
import csv
import math
import sys
from pathlib import Path
import numpy as np
from PIL import Image
from resample import sample_axis, choices, distances, masks


def models(image, width, origin, n):
    y,x = np.nonzero(image)
    l,t,r,b=x.min(),y.min(),x.max()+1,y.max()+1
    x0,y0=l-32,t-32
    field=np.pad(image[t:b,l:r],32)
    dist=distances(field,"euclidean")
    integral=np.pad(field.astype(float).cumsum(0).cumsum(1),((1,0),(1,0)))
    q=width/n
    def project(pt):
        return np.floor((np.array(pt)+origin)/q+.5+1e-10)*q-origin
    yield "box",project(((l+r)/2,(t+b)/2))
    yield "centroid",project((x.mean()+.5,y.mean()+.5))
    u=np.arange(field.shape[1])+x0+.5
    v=np.arange(field.shape[0])+y0+.5
    yield "A",project(choices(field,dist,u,v)[1])
    for name,m,px,py,kernel,metric in [
            ("B2",2*n,.75,.75,"area75","chessboard"),
            ("B1",n,0,.25,"nearest","euclidean"),
            ("B0",n,0,0,"area50","euclidean")]:
        step=width/m
        u=sample_axis(l,r,origin[0],step,px)
        v=sample_axis(t,b,origin[1],step,py)
        low=dict(masks(field.astype(float),integral,u-x0,v-y0,step))[kernel]
        yield name,project(choices(low,distances(low,metric),u,v)[1])
        if name=="B0":
            g=np.ix_(np.floor(v).astype(int)-y0,np.floor(u).astype(int)-x0)
            yield "C",project(choices(field[g],dist[g],u,v)[1])


def main(folder):
    with (folder/"clicks.csv").open() as f:
        clicks=list(csv.DictReader(f))
    with (folder/"predictions.csv").open("w") as f:
        w=csv.writer(f,lineterminator="\n")
        w.writerow("run case group level method pred_x pred_y observed_x observed_y dx dy residual_pt exact".split())
        for c in clicks:
            m=np.asarray(Image.open(folder/"frames"/(c["case"]+".png")).convert("RGB"))
            m=np.any(m!=m[0,0],axis=2)
            width=int(c["screen_w"])
            origin=np.array([float(c["origin_x"]),float(c["origin_y"])])
            observed=np.array([float(c["x"]),float(c["y"])])
            for label,p in models(m,width,origin,round(width/float(c["step"]))):
                err=p-observed
                w.writerow([c["run"],c["case"],c["group"],c["level"],label,*p,*observed,
                            *err,math.hypot(*err),int(abs(err).max()<.001)])


if __name__=="__main__":
    main(Path(sys.argv[1]))
