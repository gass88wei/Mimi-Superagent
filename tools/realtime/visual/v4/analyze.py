"""Separate development scoring, frozen selection, and reveal. All inputs are local."""
import argparse,csv,hashlib,json,math,statistics as stats
from collections import Counter, defaultdict
from pathlib import Path

import numpy as np
from PIL import Image
from candidates import predict

MODES={"native":(50,3008,1692,1184,526,47/18),"scaled":(45,2560,1440,960,400,80/33)}
METHODS=[f'F{i:02}' for i in range(1,13)]


def read(p):
    with p.open() as f:
        return list(csv.DictReader(f))


def dump(p,rows):
    with p.open("w") as f:
        w=csv.DictWriter(f,fieldnames=list(dict.fromkeys(k for r in rows for k in r)),lineterminator="\n")
        w.writeheader()
        w.writerows(rows)


def verify(root):
    for line in (root/'locked.sha256').read_text().splitlines():
        d,name=line.split()
        assert hashlib.sha256((root/name).read_bytes()).hexdigest()==d


def side(row,x,y):
    if row["hx"]=="":return ""
    return 'B' if (x-float(row['cx']))*float(row['hx'])+(y-float(row['cy']))*float(row['hy'])>=0 else 'A'


def hit(mask,x,y):
    return int(0<=x<640 and 0<=y<640 and mask[math.floor(y*2),math.floor(x*2)])


def one(root,run,blind=False,partial=False):
    p=root/run
    mode,w,h,ox,oy,step=MODES[run]
    sched=read(p/'schedule.csv')
    forecast=defaultdict(dict)
    for r in read(p/'forecasts.csv'):
        forecast[int(r['case'])][r['method']]=tuple(float(r[k]) for k in ('px','py'))
    event=[]; captures={}
    for seg in sorted(p.glob("segment-*"),key=lambda x:int(x.name.split('-')[1])):
        for name in (['dev','sealed'] if blind else ['dev']):
            with (seg/(name+'.jsonl')).open() as f:
                for line in f:
                    if not line.endswith('\n') and partial:break
                    e=json.loads(line)
                    e["segment"]=seg.name
                    event.append(e)
                    if e['kind']=='visible':captures[e['turn']]=seg/'captures'/f"frame-{e['turn']}.png"
    visible={e['turn']:e for e in event if e['kind']=='visible'}
    sources={e['case']:e['source'] for e in event if e['kind']=='input_source'}
    downs=[e for e in event if e['kind']=='down']
    moves=defaultdict(list)
    for e in event:
        if e['kind']=='move' and e['source']==sources.get(e['case']):moves[e["case"]].append(e)
    assert [e['case'] for e in downs]==list(range(1,len(downs)+1))
    if not partial:assert len(downs)==(600 if blind else 540)
    assert blind or len(downs)<=540
    clicks=[];scores=[];history=[];segments=0
    marks=[]
    if (p/'sessions.csv').exists():
        marks=[int(r['first']) for r in read(p/'sessions.csv')]
    for i,e in enumerate(downs,1):
        a=sched[i-1];v=visible[i]
        assert int(a['case'])==i and v['shown']==e['shown']
        assert [v[k] for k in ('mode','screen_w','screen_h','origin_x','origin_y','window_w','window_h','scale')]==[mode,w,h,ox,oy,640,640,2]
        mask=np.asarray(Image.open(p/'masks'/f'{i}.png'))
        assert hashlib.sha256(np.packbits(mask).tobytes()).hexdigest()==a['hash']
        x,y=e['x'],e['y']
        assert hit(mask,x,y)==int(e['correct'])
        if i in marks or not segments:segments+=1
        image=captures[i]
        diff=''
        if not partial or image.exists():
            captured=np.asarray(Image.open(image))[:,:,2]>143
            diff=int(np.count_nonzero(captured!=mask))
        prev=downs[i-2] if i>1 else {}
        track=[m for m in moves[i] if e['shown']<=m['input']<=e['input']]
        t=track[0] if track else {}
        z=dict(a,run=run,mask_x_px=a["x"],mask_y_px=a["y"],session=segments,segment=e['segment'],screen_w=w,screen_h=h,
            pixel_w=v['pixel_w'],pixel_h=v['pixel_h'],origin_x=ox,origin_y=oy,step=step,
            prior_hash=sched[i-2]['hash'] if i>=2 else '',prior2_hash=sched[i-3]['hash'] if i>=3 else '',
            prior_x=prev.get('x',''),prior_y=prev.get('y',''),move_x=t.get('x',''),move_y=t.get('y',''),
            x=x,y=y,hit=int(e['correct']),region=side(a,x,y),shown=e['shown'],event=e['input'],down=e['down'],
            latency_ms=(e['down']-e['shown'])*1000,moves=len(track),source=sources[i],mask_diff=diff,
            motion_ms=1000*(e['input']-t['input']) if track else '',
            grid_err=max(abs(round(q/step)*step-q) for q in (ox+x,oy+y)))
        clicks.append(z)
        assert len(forecast[i])==12
        methods=forecast[i].copy()
        if i<=540 and prev and not partial:
            methods['history']=predict(mask,run,(prev['x'],prev['y']))['F10']
        for k,(px,py) in methods.items():
            dx,dy=px-x,py-y
            err=math.hypot(dx,dy)
            ok=hit(mask,px,py)
            local='' if not z['region'] else int(ok and z['hit'] and z['region']==side(a,px,py))
            score=dict(run=run,case=i,group=a['group'],kind=a['kind'],method=k,x=x,y=y,px=px,py=py,dx=dx,dy=dy,
                       error=err,exact=int(max(abs(dx),abs(dy))<.001),near=int(max(abs(dx),abs(dy))<=step+.001),
                       region=local,hit=ok)
            (history if k=='history' else scores).append(score)
    return clicks,scores,history


def rank(rows):
    result=[]
    for m in METHODS:
        block=[s for s in rows if s['method']==m and s['kind']!='anchor']
        if not block:continue
        valid=[s['region'] for s in block if s['region']!='']
        err=[s['error'] for s in block]
        result.append(dict(method=m,n=len(block),regions=len(valid),region=sum(valid),
            exact=sum(s['exact'] for s in block),near=sum(s['near'] for s in block),hit=sum(s['hit'] for s in block),
            mean=stats.mean(err),median=stats.median(err),p95=sorted(err)[math.ceil(.95*len(err))-1]))
    return sorted(result,key=lambda t:(-t['region'],-t['exact'],t['mean'],t['method']))


def main():
    ap=argparse.ArgumentParser()
    ap.add_argument('root',type=Path)
    ap.add_argument('--stage',required=True,choices=['dev','reveal','partial'])
    ap.add_argument('--runs',nargs='+',default=list(MODES))
    args=ap.parse_args()
    root=args.root
    verify(root)
    lock=root/'selection.json'
    if args.stage=='reveal':
        saved=json.loads(lock.read_text())
        assert saved['dev_sha256']==hashlib.sha256((root/'dev.csv').read_bytes()).hexdigest()
        assert saved['script_sha256']==hashlib.sha256(Path(__file__).read_bytes()).hexdigest()
    clicks=[];allrows=[];other=[]
    for run in args.runs:
        a,b,hist=one(root,run,args.stage=='reveal',args.stage=='partial')
        print(run,len(a),sum(r['hit'] for r in a),Counter(r['group'] for r in a),
              'diff',sum(int(r['mask_diff'] or 0)>0 for r in a), 'max-lattice',max(r['grid_err'] for r in a))
        clicks+=a;allrows+=b;other+=hist
    if args.stage=='partial':
        print(rank(allrows)[:2])
        return
    assert args.runs==list(MODES)
    dev=rank([r for r in allrows if r['group']!='F'])
    if args.stage=='dev':
        assert not lock.exists()
        dump(root/'dev.csv',dev)
        dump(root/'dev_scores.csv',allrows)
        dump(root/'dev_clicks.csv',clicks)
        dump(root/'history_sensitivity.csv',other)
        saved=dict(winner=dev[0]['method'],dev_sha256=hashlib.sha256((root/'dev.csv').read_bytes()).hexdigest(),
                   script_sha256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest())
        lock.write_text(json.dumps(saved,indent=2)+'\n')
        print(saved)
    else:
        assert saved['winner']==dev[0]['method']
        dump(root/'scores.csv',allrows)
        dump(root/'clicks.csv',clicks)
        blind=rank([r for r in allrows if r['group']=='F'])
        dump(root/'blind.csv',blind)
        print('locked',next(b for b in blind if b['method']==saved['winner']))
        print('other results descriptive only',blind[:2])
        summary=[]
        for run in ['both',*MODES]:
            for group in 'ABCDEF':
                summary.extend(dict(run=run,group=group,**r) for r in rank([s for s in allrows
                    if (run=='both' or s['run']==run) and s['group']==group]))
        dump(root/'groups.csv',summary)


if __name__=='__main__':
    main()
