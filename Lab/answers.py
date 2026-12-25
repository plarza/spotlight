import json,sys
a,b=[[json.loads(l) for l in open(p) if l.startswith('{')] for p in sys.argv[1:3]]; diff=[]
key='s' if 's' in a[0] else 'r'
for x,y in zip(a,b):
    assert x['q']==y['q']
    if x[key]!=y[key]: diff.append((x['q'],x[key],y[key]))
print(f'{len(a)} searches, {len(a)-len(diff)} the same, {len(diff)} differ; {sum(bool(x[key]) for x in a)} answered before, {sum(bool(x[key]) for x in b)} now')
for q,x,y in diff[:int(sys.argv[3]) if len(sys.argv)>3 else 40]:
    if key=='r' and x and isinstance(x[0],list): x,y=[i for i in x if i not in y][:3],[i for i in y if i not in x][:3]
    print('  ',repr(q),str(x)[:230],'→',str(y)[:230])
def ms(r): v=sorted(m for x in r for m in x.get('ms',[])); return (v[len(v)//2],v[int(len(v)*.95)]) if v else None
print('ms, median and p95:',ms(a),ms(b))
