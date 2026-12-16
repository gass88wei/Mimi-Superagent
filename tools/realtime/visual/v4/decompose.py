"""Additional descriptive diagnostics. Run after reveal."""
from collections import defaultdict,Counter
from pathlib import Path
import math,sys,statistics
from analyze import read,dump,side,METHODS


def analyze(root):
    c=read(root/'clicks.csv')
    rows=read(root/'scores.csv')
    join={(r['run'],r['case']):r for r in c}
    q=[]; ceilings=[]
    for run in ('native','scaled'):
        group=[t for t in c if t['run']==run]
        for tag in ['ALL',*list('ABCDEF')]:
            g=[t for t in group if tag=='ALL' or t['group']==tag]
            def err(row,scale):
                step=float(row['step'])/scale
                return max(abs(round(v/step)*step-v) for v in
                           [float(row[k])+float(row['origin_'+k]) for k in 'xy'])
            q.append(dict(run=run,group=tag,n=len(g),real_hits=sum(int(t['hit']) for t in g),
                          matches=sum(err(r,1)<.001 for r in g),fifth_grid=sum(err(r,5)<.001 for r in g),
                          maxerr=max(err(r,1) for r in g),maxerr_fifth=max(err(r,5) for r in g)))
        for tag,g in [('E',[t for t in group if t['group']=='E']),('D',[t for t in group if t['kind']=='approach']),
                      ('dev',[t for t in group if t['group']!='F' and t['kind']!='anchor'])]:
            same=defaultdict(list)
            for t in g:
                same[t['hash']].append((float(t['x']),float(t['y'])))
            maxn=sum(max(sum(math.dist(p,q)<.002 for p in pts) for q in pts) for pts in same.values())
            ceilings.append(dict(run=run,block=tag,n=len(g),unique=len(same),upper=maxn))
    dump(root/'lattice.csv',q)
    dump(root/'mask_ceiling.csv',ceilings)
    result=[]
    for group in ['B','D','F']:
        for m in METHODS:
            a=[r for r in rows if r['group']==group and r['method']==m and r['region']!='']
            for r in a:
                t=join[r['run'],r['case']]
                r['same']=side(t,float(r['px']),float(r['py']))==t['region']
            total=sum(float(r['error']) for r in a)
            same=[float(r['error']) for r in a if r['same']]
            result.append(dict(group=group,method=m,n=len(a),different=len(a)-len(same),
                           error_sum=total,other_side_error=total-sum(same),
                           other_side_share=(total-sum(same))/total if total else 0,
                           same_side_mean=statistics.mean(same) if same else ''))
    dump(root/'decomposition.csv',result)
    opposite=[]
    lobes=read(root/'lobes.csv')
    d={(r['run'],r['key'],int(r['level']),r['rep']):r for r in lobes if r['group']=='D'}
    for (run,key,angle,rep),first in d.items():
        if angle>=4:continue
        other=d[run,key,angle+4,rep]
        opposite.append(dict(run=run,key=key,direction=angle,rep=rep,case1=first['case'],case2=other['case'],
            switch=int(first['chosen']!=other['chosen']),both_nearer=int(all(t['chosen']==t['nearer'] for t in [first,other])),
            both_farther=int(all(t['chosen']!=t['nearer'] for t in [first,other]))))
    dump(root/'opposites.csv',opposite)
    flips=[]
    for run in ['native','scaled']:
        for j in range(12):
            subset=sorted([t for t in lobes if t['group']=='B' and t['key']=='B'+str(j) and t['run']==run],
                          key=lambda r:int(r['level']))
            assert len(subset)==7
            chosen=''.join(t['chosen'] for t in subset)
            flips.append(dict(run=run,key='B'+str(j),hole=subset[0]['hole'],choice=chosen,
                forward=chosen.count('AB'),reverse=chosen.count('BA'),
                unit_changes=sum(a['chosen']!=b['chosen'] and int(b['level'])-int(a['level'])==1
                                for a,b in zip(subset,subset[1:]))))
    dump(root/'radius_switches.csv',flips)


if __name__=='__main__':
    analyze(Path(sys.argv[1]))
