"""The main thread's time by function, from `sample`'s output: sample.py <file> [least percent]"""
import re, collections, sys
t = open(sys.argv[1]).read(); main = t[t.index('Call graph:'):]; least = float(sys.argv[2]) if len(sys.argv) > 2 else 4
c = collections.Counter(); total = 0; cur = []
for l in main.split('\n')[1:]:
    m = re.match(r'^([\s+!:|]*)(\d+) (.*)$', l)
    if not m: continue
    d, n, name = len(m[1]), int(m[2]), re.sub(r'  \(in ([^)]*)\).*', r' [\1]', m[3])[:110]
    if 'Thread_' in name[:8]:
        if total: break
        total = n; cur = []; continue
    while cur and cur[-1][0] >= d: cur.pop()
    if name not in [x[1] for x in cur]: c[name] += n
    cur.append((d, name))
for k, n in c.most_common(500):
    if n > total * least / 100 and not re.search(r'^\?\?\?|<dedup|^start |^main ', k): print(f'{100 * n / total:5.1f}% {k}')
