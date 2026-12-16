"""Post-reveal trace integrity, out-of-grid checks and motion event table."""
import sys,hashlib,math,statistics as st
from pathlib import Path
from collections import Counter,defaultdict
from analyze import read,dump,verify
import json


def main(root):
    verify(root)
    clicks=read(root/'clicks.csv')
    assert len(clicks)==1200
    motion=[]; exceptions=[]; summary=[]; checks=[]
    for run in ['native','scaled']:
        c=[r for r in clicks if r['run']==run]
        assert [int(r['case']) for r in c]==list(range(1,601))
        assert len({r['source'] for r in c})==1
        p=root/run
        events=[]
        for seg in sorted(p.glob("segment-*"),key=lambda x:int(x.name.split('-')[1])):
            for part in ['dev','sealed']:
                events.extend(map(json.loads,open(seg/(part+'.jsonl'))))
        print(run,Counter(r['kind'] for r in events))
        assert sum(r['kind']=='down' for r in events)==600
        assert not any(r['kind']=='unscored_input' for r in events)
        for e in events:
            if e['kind']!='move':continue
            t=c[e['case']-1]
            if e['source']!=int(t['source']):continue
            motion.append(dict(run=run,case=e['case'],session=t['session'],x=e['x'],y=e['y'],
                               time=e['input'],received=e['at'],ms_to_press=1000*(float(t['event'])-e['input'])))
        for r in c:
            assert int(r['mask_diff'])==0
            small=float(r['screen_w'])/1920
            r['alt_err']=max(abs(v-round(v/small)*small) for v in [float(r[k])+float(r['origin_'+k]) for k in 'xy'])
            if float(r['grid_err'])>=.001:
                exceptions.append(r)
        for name,group in [('dev',c[:540]),('blind',c[540:]),('all',c),('after_285',c[285:540]),('after_307',c[307:540])]:
            off=[t for t in group if float(t['grid_err'])>=.001]
            x=dict(run=run,subset=name,n=len(group),hits=sum(int(t['hit']) for t in group),
                   off=len(off),off_spiral=sum(t['kind']=='spiral' for t in off),
                   alt_matches=sum(t['alt_err']<.001 for t in off),
                   off_hits=sum(int(t['hit']) for t in off),
                   off_latency_ms=st.median(float(t['latency_ms']) for t in off) if off else '')
            summary.append(x)
            print(x)
        for t in c:
            m=Path(t["segment"])/"captures"/("frame-"+t["case"]+".png")
            checks.append(dict(run=run,case=t['case'],mask=t['hash'],path=str(m),
                sha256=hashlib.sha256((p/m).read_bytes()).hexdigest(),mask_diff=t['mask_diff']))
    dump(root/'motion.csv',motion)
    dump(root/'exceptions.csv',exceptions)
    dump(root/'alt_summary.csv',summary)
    dump(root/'capture_checks.csv',checks)
    a=read(root/'scores.csv')
    assert len(set((t['run'],t['case'],t['method']) for t in a))==len(a)==14400
    for t in a:
        assert abs(math.hypot(float(t['dx']),float(t['dy']))-float(t['error']))<1e-8
    for g in ['B','D','F']:
        r=[t for t in a if t['group']==g and t['region']!='']
        print(g,len(r))
    print('motion',len(motion))


if __name__=='__main__':
    main(Path(sys.argv[1]))
