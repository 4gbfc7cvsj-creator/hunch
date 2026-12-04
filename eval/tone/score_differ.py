import json,random,sys,pathlib
# Used by crunch jobs 113-116: judges see only the moments where the arms differ; identical moments count as 0.
# score0.py <judging-dir> <base> <arm> [ids-filter-file]: paired bootstrap over all moments; identical texts diff 0
d=pathlib.Path(sys.argv[1]); base,arm=sys.argv[2],sys.argv[3]
key=json.load(open(d/'key.json'))
ids=list(key)
if len(sys.argv)>4: ids=[l.strip() for l in open(sys.argv[4]) if l.strip()]
js=[{json.loads(l)['id']:json.loads(l) for l in open(f) if l.strip().startswith('{')} for f in sorted(d.glob('judge-*.jsonl'))]
def m(c,a,dim):
    v=[j[c][f"s{key[c][a]}"][dim] for j in js if c in j]; return sum(v)/len(v)
def boot(x,n=2000):
    r=random.Random(1);k=len(x);ms=sorted(sum(x[r.randrange(k)] for _ in range(k))/k for _ in range(n));return sum(x)/k,ms[50],ms[1949]
for dim in ('quality','tone'):
    diffs=[0.0 if key[c][base]==key[c][arm] else m(c,arm,dim)-m(c,base,dim) for c in ids]
    jud=[c for c in ids if key[c][base]!=key[c][arm]]
    bm=sum(m(c,base,dim) for c in jud)/max(1,len(jud)); am=sum(m(c,arm,dim) for c in jud)/max(1,len(jud))
    mu,lo,hi=boot(diffs)
    print(f"{dim}: {arm}-{base} {mu:+.2f} [{lo:+.2f},{hi:+.2f}] over {len(ids)} (differ {len(jud)}: {base} {bm:.2f} → {arm} {am:.2f})")
