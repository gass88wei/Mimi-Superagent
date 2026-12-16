"""Seeded two-resolution V4 design. All distances in display points except mask indices."""
import csv, hashlib, itertools, math, random, sys
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFilter
from scipy.ndimage import distance_transform_edt
from scipy.spatial import ConvexHull

KIND="convex concave star crescent ring holes rounded tail spiral bezier cross eroded".split()
DELTAS=(-4,-2,-1,0,1,2,4)
SIDE=1280
SEED=2026121704


def free(kind,r):
    im=Image.new("L",(320,320))
    d=ImageDraw.Draw(im)
    a=r.randint(94,131)
    b=r.randint(71,119)
    x,y=160,160
    if kind in ("convex","concave","star","bezier"):
        n=r.randint(5,10)*2
        theta=np.arange(n)*math.tau/n
        radial=np.array([r.uniform(.75,1.1) for _ in theta])
        if kind!="convex":
            radial[1::2]*=r.uniform(.26,.52) if kind=="star" else r.uniform(.45,.78)
        p=np.column_stack((x+a*radial*np.cos(theta),y+b*radial*np.sin(theta)))
        if kind=="convex":p=p[ConvexHull(p).vertices]
        if kind=="bezier":
            # Quadratic Bezier arcs share edge midpoints.
            left=(p+np.roll(p,1,axis=0))/2
            right=np.roll(left,-1,axis=0)
            t=np.arange(20)[None,:,None]/20
            p=((1-t)**2*left[:,None]+2*t*(1-t)*p[:,None]+t**2*right[:,None]).reshape(-1,2)
        d.polygon(list(map(tuple,p)),fill=255)
    if kind in ("crescent","ring"):
        d.ellipse((x-a,y-b,x+a,y+b),255)
        dx=r.randint(12,23) if kind=="ring" else r.randint(56,82)
        dy=r.randint(-14,14)
        w,h=(a*.54,b*.51) if kind=="ring" else (a*.88,b*.96)
        d.ellipse((x+dx-w,y+dy-h,x+dx+w,y+dy+h),0)
    if kind in ("rounded","holes","eroded"):
        d.rounded_rectangle((x-a,y-b,x+a,y+b),radius=r.randint(15,65),fill=255)
        if kind=="rounded":
            d.rounded_rectangle((x-a,y-b,x+r.randint(0,35),y+12),radius=6,fill=255)
            d.rounded_rectangle((x-20,y-b-r.randint(7,22),x+a,y+20),radius=28,fill=255)
        elif kind=="holes":
            for k in (-1,0,1):
                u=x+k*a*.61; v=y+r.randint(-24,24); rad=r.randint(14,26)
                d.ellipse((u-rad,v-rad,u+rad,v+rad),0)
        else:
            points=np.random.default_rng(r.getrandbits(32))
            original=np.asarray(im)>0
            depth=distance_transform_edt(original)
            m=original & ~((depth<=r.randint(5,21)) & (points.random(depth.shape)<.37))
            im=Image.fromarray(m.astype('uint8')*255)
    if kind=="spiral":
        t=np.linspace(0,math.pi*r.uniform(4.4,5.8),300)
        rad=np.linspace(.09,1,t.size)
        d.line(list(zip(x+rad*a*np.cos(t),y+rad*b*np.sin(t))),fill=255,width=r.randint(13,23),joint='curve')
    if kind=="cross":
        w=r.randint(19,47);h=r.randint(15,42)
        d.rectangle((x-w,30,x+w,275),255)
        d.rectangle((30,y-h-28,260,y+h-28),255)
    if kind=="tail":
        d.ellipse((17,160-b*.8,148,160+b*.8),255)
        d.line([(90,159),(216,130),(r.randint(253,295),r.randint(35,260))],fill=255,width=r.randint(7,28))
    im=im.rotate(r.uniform(0,360),resample=Image.Resampling.NEAREST,expand=True)
    return np.asarray(im.crop(im.getbbox()))>0


def adversarial(kind,r):
    def gap(m):
        ys,xs=np.where(m)
        y,x=np.unravel_index(distance_transform_edt(np.pad(m,1)).argmax(),(m.shape[0]+2,m.shape[1]+2))
        pts=[(x-1,y-1),(xs.mean(),ys.mean()),((xs.min()+xs.max())/2,(ys.min()+ys.max())/2)]
        return max(math.dist(a,b) for a,b in itertools.combinations(pts,2))
    return max((free(kind,r) for _ in range(4)),key=gap)


def lobes(angle,delta,sep,width,radius,hole,extra):
    # A = negative axial direction. Extra length increases A's area without increasing radius.
    hx,hy=math.cos(angle),math.sin(angle)
    u=np.arange(-288,288)*.5+.25
    x=u[None,:];y=u[:,None]
    s=x*hx+y*hy;t=-x*hy+y*hx
    da=np.maximum(np.abs(s+sep/2+extra/2)-extra/2,0)
    a=da**2+t**2 <= radius**2
    b=(s-sep/2)**2+t**2 <= (radius+delta)**2
    m=a|b|((np.abs(s)<=sep/2)&(np.abs(t)<=width/2))
    if hole!='none':
        c={'left':-sep/2,'right':sep/2,'middle':0}[hole]
        rad=radius*.33 if c else min(6,width*.36)
        m &= (s-c)**2 + t**2 > rad**2
    return m


def make(run,dest):
    # A-E shared inputs. Independent permutations, disjoint blind seeds.
    r=random.Random(SEED)
    shuffle=random.Random(SEED+(10 if run=="native" else 20))
    root=dest/run
    for f in ['masks','frames']: (root/f).mkdir(exist_ok=True,parents=True)
    def obj(g,kind,key,level,m,c=None,angle=None,**kw):
        h,w=m.shape
        if c is None:
            c=(r.randint(w//2+50,1230-w//2)/2,r.randint(h//2+50,1230-h//2)/2)
        x,y=round(c[0]*2)-w//2,round(c[1]*2)-h//2
        assert x>0 and y>0 and x+w<SIDE and y+h<SIDE
        return dict(group=g,kind=kind,key=key,level=level,cx=c[0],cy=c[1],
                    hx='' if angle is None else math.cos(angle),hy='' if angle is None else math.sin(angle),
                    x=x,y=y,mask=m,**kw)
    singles=[]
    for kind in KIND:
        for j in range(10):
            singles.append(obj('A',kind,f'a-{kind}-{j}',j,adversarial(kind,r)))
    def twin(g,j,kind,angle,delta,sep,width,radius,hole,extra,c):
        return obj(g,kind,f'{g}{j}',delta,lobes(angle,delta,sep,width,radius,hole,extra),c,angle,
                   sep=sep,width=width,radius=radius,hole=hole,extra=extra)
    for j in range(12):
        angle=r.random()*math.tau;sep=r.randint(91,143);width=[2,6,12,18,24,30][j%6]
        radius=r.randint(24,35);hole=['none']*6+['left','right','middle']*2
        c=(r.randint(145,495),r.randint(145,495))
        for delta in DELTAS:
            singles.append(twin('B',j,'radius',angle,delta,sep,width,radius,hole[j],0,c))
    for j in range(16):
        singles.append(twin('B',j+12,'area_conflict',r.random()*math.tau,r.choice([1,2,4]),r.randint(92,123),
                            r.randint(3,21),r.randint(23,31),'none',r.randint(27,44),(r.randint(155,485),r.randint(155,485))))
    for j,k in enumerate(KIND[1:11]):
        m=free(k,r); c=(r.randint(140,500),r.randint(140,500))
        offsets=r.sample(list(itertools.product(range(-32,33),repeat=2)),10)
        for n,(dx,dy) in enumerate(offsets):
            singles.append(obj('C',k,f'C{j}',n,m,(c[0]+dx/2,c[1]+dy/2),dx=dx/2,dy=dy/2))
    # D: same five masks. Equal center-to-center distance. Keep pairs atomic.
    paired=[[],[]]
    for j in range(5):
        a=.23+j*math.pi/5
        c=(r.randint(249,391),r.randint(249,391))
        t=twin('D',j,'approach',a,0,112,12+2*j,32,'none',0,c)
        for d in range(8):
            ang=d*math.pi/4
            loc=tuple(round(v*2)/2 for v in (c[0]+195*math.cos(ang),c[1]+195*math.sin(ang)))
            for rep in range(2):
                shape=(rep+j+d)%2
                q=np.arange(120)-59.5
                m=(q[:,None]**2+q[None,:]**2<=57**2) if not shape else np.ones((120,120),bool)
                anchor=obj('D','anchor',f'D{j}',d,m,loc,rep=rep,anchor=shape)
                paired[rep].append([anchor,dict(t,level=d,rep=rep,anchor=shape)])
    for j,k in enumerate(('ring','cross','crescent','holes','spiral','tail')):
        e=obj('E',k,f'E{j}',0,free(k,r))
        for n in range(10):singles.append(dict(e,level=n))
    assert len(singles)==380
    # Shuffle singleton trials independently, constrain only adjacency and D parity.
    shuffle.shuffle(singles)
    order=[]
    def separated(a,b):
        return math.hypot(a['cx']-b['cx'],a['cy']-b['cy'])>130
    def arrange(blocks):
        for _ in range(500):
            pending=list(blocks);shuffle.shuffle(pending)
            prev=order[-1] if order else None;part=[]
            while pending:
                k=next((i for i,q in enumerate(pending) if not prev or separated(prev,q[0])),None)
                if k is None:break
                part.extend(pending.pop(k));prev=part[-1]
            if not pending and sum(1 for i,e in enumerate(part) if e['kind']=='approach' and i%2)==len([e for e in part if e['kind']=='approach'])//2:
                return part
        raise RuntimeError('schedule')
    for rep in range(2):
        order+=arrange([[x] for x in singles[rep*190:(rep+1)*190]]+paired[rep])
    r=random.Random(SEED+(111 if run=='native' else 222))
    blind=[]
    for j in range(60):
        if j%2:
            k=r.choice(KIND)
            blind.append([obj('F',k,f'F{j}',j,free(k,r))])
        else:
            blind.append([twin('F',j,'blind_pair',r.random()*math.tau,r.choice(DELTAS),r.randint(94,143),
                               r.randint(3,29),r.randint(24,35),r.choice(['none','left','right','middle']),
                               r.choice([0,0,26]),(r.randint(154,486),r.randint(154,486)))])
    order+=arrange(blind)
    assert len(order)==600
    fields='case group kind key level cx cy hx hy x y sep width radius hole extra dx dy rep anchor hash'.split()
    with (root/'schedule.csv').open('w') as f:
        w=csv.DictWriter(f,fields,lineterminator='\n');w.writeheader()
        for i,item in enumerate(order,1):
            meta=item.copy();m=meta.pop('mask')
            # Palette preserves the same blue and neutral background across all conditions.
            img=Image.new("1",(SIDE,SIDE))
            img.paste(Image.fromarray(m),(meta['x'],meta['y']))
            meta.update(case=i,hash=hashlib.sha256(img.tobytes()).hexdigest())
            img.save(root/f'masks/{i}.png',compress_level=1)
            im=img.convert("L").point([0]*255+[1]).convert("P")
            im.putpalette([26,31,43,82,158,250])
            im.save(root/f'frames/{i}.png',bits=1,compress_level=1)
            w.writerow(meta)
    print(run,len(order),flush=True)


if __name__=="__main__":
    make(sys.argv[1],Path(sys.argv[2]))
