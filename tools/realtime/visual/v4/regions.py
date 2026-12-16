"""Descriptive A-E diagnostics. No F labels or changes to frozen predictions."""
import sys,math,statistics as stats
from collections import Counter,defaultdict
from pathlib import Path
import numpy as np
from PIL import Image
from scipy.ndimage import distance_transform_edt
from analyze import read,dump


def compare(a,b,tol=0):
    return "" if abs(a-b)<=tol else ("A" if a>b else "B")


def lobes(root,t):
    path=root/t['run']/'masks'/(t['case']+'.png')
    im=Image.open(path)
    x,y,u,v=im.getbbox()
    m=np.asarray(im.crop((x,y,u,v)))
    depth=distance_transform_edt(np.pad(m,1))[1:-1,1:-1]
    yy,xx=np.nonzero(m)
    xx=(x+xx+.5)/2
    yy=(y+yy+.5)/2
    d=depth[m]/2
    cx,cy,hx,hy=[float(t[k]) for k in ('cx','cy','hx','hy')]
    b=(xx-cx)*hx+(yy-cy)*hy>=0
    a=~b
    u=np.array([float(t['prior_x']),float(t['prior_y'])]) if t['prior_x']!='' else None
    left=np.array([cx,cy])-np.array([hx,hy])*float(t['sep'])/2
    right=np.array([cx,cy])+np.array([hx,hy])*float(t['sep'])/2
    area=[i.sum()/4 for i in (a,b)]
    margin=[d[i].max() for i in (a,b)]
    first='A' if a[0] else 'B'
    nearest=compare(math.dist(u,right),math.dist(u,left),.001) if u is not None else ''
    return dict(run=t['run'],case=t['case'],group=t['group'],kind=t['kind'],key=t['key'],level=t['level'],
        hole=t['hole'],rep=t['rep'],anchor=t['anchor'],hit=t['hit'],chosen=t['region'],
        area_A=area[0],area_B=area[1],depth_A=margin[0],depth_B=margin[1],
        larger=compare(*area),deeper=compare(*margin),nearer=nearest,scan=first,
        screen_left=compare(-left[0],-right[0]),screen_upper=compare(-left[1],-right[1]),
        prior_distance=math.dist(u,(cx,cy)) if u is not None else '')


def main(root):
    c=read(root/'dev_clicks.csv')
    d=[lobes(root,t) for t in c if t['hx']!='']
    dump(root/'lobes.csv',d)
    rules=[]
    for run in ('both','native','scaled'):
        z=[r for r in d if run=='both' or r['run']==run]
        for label,group in [('B',[r for r in z if r['group']=='B']),
                            ('radius_no_hole',[r for r in z if r['kind']=='radius' and r['hole']=='none']),
                            ('radius_hole',[r for r in z if r['kind']=='radius' and r['hole']!='none']),
                            ('conflict',[r for r in z if r['kind']=='area_conflict']),
                            ('D',[r for r in z if r['group']=='D'])]:
            for field in ('larger','deeper','nearer','scan','screen_left','screen_upper'):
                eligible=[r for r in group if r[field] and r['hit']=='1']
                rules.append(dict(run=run,group=label,rule=field,n=len(group),eligible=len(eligible),
                         match=sum(r[field]==r['chosen'] for r in eligible)))
    dump(root/'rules.csv',rules)
    curves=[]
    for run in ('native','scaled'):
        for hole in ('none','left','right','middle'):
            for delta in (-4,-2,-1,0,1,2,4):
                g=[r for r in d if r['run']==run and r['kind']=='radius' and r['hole']==hole and int(r['level'])==delta]
                curves.append(dict(run=run,hole=hole,delta=delta,n=len(g),B=sum(t['chosen']=='B' for t in g),
                                    misses=sum(t['hit']=='0' for t in g)))
    dump(root/'radius.csv',curves)
    repeated=[]
    for run in ('native','scaled'):
        for k in range(6):
            g=[t for t in c if t['run']==run and t['key']=='E'+str(k)]
            assert len(g)==10 and len(set(t['hash'] for t in g))==1
            counts=Counter((round(float(t['x']),3),round(float(t['y']),3)) for t in g)
            repeated.append(dict(run=run,key='E'+str(k),kind=g[0]['kind'],unique=len(counts),
                        modal=max(counts.values()),hit=sum(int(t['hit']) for t in g),
                        sessions=len(set(t['session'] for t in g))))
    dump(root/'repeats.csv',repeated)
    print('B D',len(d),'modal E',sum(t['modal'] for t in repeated), 'of',len(repeated)*10)
    print('opposing',Counter((t['larger'],t['deeper'],t['chosen']) for t in d if t['kind']=='area_conflict'))
    print('D nearest',Counter(t['nearer']==t['chosen'] for t in d if t['group']=='D'))
    print('D distance',min(t['prior_distance'] for t in d if t['group']=='D'),max(t['prior_distance'] for t in d if t['group']=='D'))


if __name__=='__main__':
    main(Path(sys.argv[1]))
