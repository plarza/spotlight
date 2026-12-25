"""Compares what two runs of `search` found, query by query: same.py <old.jsonl> <new.jsonl>"""
import json, sys, statistics as st
old, new = ([json.loads(l) for l in open(p) if l.startswith('{"hits"')] for p in sys.argv[1:3])
same = tie = 0; other = []
for a, b in zip(old, new):
    assert (a['q'], a['strong']) == (b['q'], b['strong'])
    x, y = [[(round(float(s), 4), p) for p, s in r['hits']] for r in (a, b)]
    if [p for _, p in x] == [p for _, p in y]: same += 1
    elif [s for s, _ in x] == [s for s, _ in y] and {p for s, p in x if s > x[-1][0]} == {p for s, p in y if s > y[-1][0]}: tie += 1
    else: other.append((a['q'], a['strong'], len(x), len(y), sorted(set(y) - set(x), reverse=True)[:2], sorted(set(x) - set(y), reverse=True)[:2]))
print(f"{len(old)} searches: {same} the same, {tie} differ only in the order of equal scores, {len(other)} differ")
for o in other[:12]: print("  ", o)
def p(r, q): v = sorted(m for x in r for m in x['ms']); return v[min(len(v) - 1, int(len(v) * q))]
for name, r in (('old', old), ('new', new)): print(f"{name}: median {p(r,.5):.2f} ms, p95 {p(r,.95):.2f}, p99 {p(r,.99):.2f}, worst {p(r,1):.2f}  ({len(r)} searches x {len(r[0]['ms'])})")
