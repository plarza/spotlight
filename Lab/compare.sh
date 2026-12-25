#!/bin/bash
# Today's index against the new one on the invented trees, turn about: Lab/compare.sh <new files-lab> <old repo> <disk> <out> [times]
cd "$(dirname "$0")/.."; L=$1 OLD=$2 M=$3 O=$4 T=${5:-3}; mkdir -p "$O" "$M/old"; echo > "$O/none.txt"
o() { SPOTLIGHT_LAB=$O/olddata Lab/quiet.sh "$OLD" --lab "$@" 2>/dev/null; }
load() { uptime | sed 's/.*averages*: //'; }
for n in ${SIZES:-65536 262144 1048576}; do
  for i in $(seq $T); do
    rm -f "$M/old/$n".*; echo "build old $n load $(load) $(o text $M/t$n $M/old/$n.idx $M/old/$n.text | tail -1)"
    rm -rf "$M/new$n";   echo "build new $n load $(load) $($L text $M/t$n $M/new$n $O/none.txt 0 | head -1)"
  done
  echo "disk old $n $(du -sk $M/old/$n.idx $M/old/$n.text | awk '{s+=$1} END {print s}') KB, new $(du -sk $M/new$n | cut -f1) KB"
  echo "launch new $n load $(load) $($L names $M/t$n $M/new$n | tail -1)"
  o search $M/old/$n.idx Lab/queries.txt 7 > $O/old$n.jsonl; $L search $M/t$n $M/new$n Lab/queries.txt 7 > $O/new$n.jsonl
  echo "search $n load $(load)"; python3 Lab/same.py $O/old$n.jsonl $O/new$n.jsonl
  o textsearch $M/old/$n.text $O/tq.txt 7 | grep '^{"hits"' > $O/oldt$n.jsonl; $L text $M/t$n $M/new$n $O/tq.txt 7 | grep '^{"hits"' > $O/newt$n.jsonl
  python3 - $O/oldt$n.jsonl $O/newt$n.jsonl <<'PY'
import json,sys
a,b=[[json.loads(l) for l in open(p)] for p in sys.argv[1:3]]
same=sum({h[0] for h in x['hits']}=={h[0] for h in y['hits']} for x,y in zip(a,b)); line=sum(dict(map(tuple,x['hits']))==dict(map(tuple,y['hits'])) for x,y in zip(a,b))
def q(r,f): v=sorted(m for x in r for m in x['ms']); return v[int((len(v)-1)*f)]
print(f"text: {len(a)} searches, {same} find the same files, {line} with the same lines; old median {q(a,.5):.2f} p95 {q(a,.95):.2f} ms, new {q(b,.5):.2f} / {q(b,.95):.2f}")
for x,y in zip(a,b):
    s,t={h[0] for h in x['hits']},{h[0] for h in y['hits']}
    if s!=t: print('  ',x['q'],len(s),len(t),sorted(s-t)[:1],sorted(t-s)[:1])
PY
done
