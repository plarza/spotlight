#!/bin/bash
# Where the main thread's time goes in a test run: Lab/profile.sh <out> <seconds> <arguments of the test copy>
cd "$(dirname "$0")/.."; out=$1 secs=$2; shift 2
Lab/quiet.sh . "$@" >/dev/null 2>&1 & 
for i in $(seq 100); do p=$(pgrep -f "aza/spotlight/.build/SpotlightLab.app/Contents/MacOS/Spotlight" | head -1); [ -n "$p" ] && break; sleep .1; done
sample "$p" "$secs" 4 -file "$out" >/dev/null; kill "$p" 2>/dev/null
python3 - "$out" <<'PY'
import re,collections,sys
t=open(sys.argv[1]).read(); t=t[t.index('Call graph:'):t.index('Total number in stack')]
c=collections.Counter(); cur=[]; first=True; total=0
for l in t.split('\n')[1:]:
    m=re.match(r'^([\s+!:|]*)(\d+) (.*)$',l)
    if not m: continue
    d,n,name=len(m[1]),int(m[2]),re.sub(r'  \(in ([^)]*)\).*',r' [\1]',m[3])[:130]
    if 'Thread_' in name[:8]:
        main='main-thread' in name; cur=[]; total=total or n; continue
    while cur and cur[-1][0]>=d: cur.pop()
    if '[Spotlight]' in name and name not in [x[1] for x in cur]: c[('main ' if main else 'other')+' '+name]+=n
    cur.append((d,name))
print('samples',total)
for k,n in c.most_common(60): print(n,k)
PY
