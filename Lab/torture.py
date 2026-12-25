"""Changes an invented tree in every way a disk changes and checks after each round that the index holds exactly what
the disk does: torture.py <files-lab> <folder on a disk of its own> [rounds]. Kills the index at random moments."""
import json, os, random, shutil, signal, subprocess, sys, time
lab, base, rounds = sys.argv[1], os.path.realpath(sys.argv[2]), int(sys.argv[3]) if len(sys.argv) > 3 else 64
tree, data, dump = base + '/torture', base + '/torture-index', base + '/dump'
for p in (tree, data): shutil.rmtree(p, ignore_errors=True)
os.makedirs(tree + '/Library'); rng = random.Random(int(os.environ.get('SEED', 1)))
PACK = {'app', 'key', 'pages', 'bundle'}
def truth():
    found = {tree}
    for at, dirs, files in os.walk(tree):
        links = [d for d in dirs if os.path.islink(at + '/' + d)]
        keep = [d for d in dirs if d not in links and not d.startswith('.') and not d.endswith('.noindex') and d not in ('node_modules', 'Library')]
        found |= {at + '/' + x for x in files + keep + links}
        dirs[:] = [d for d in keep if '.' not in d or d.rsplit('.', 1)[1].lower() not in PACK]
    return found
class Index:
    def __init__(s): s.p = subprocess.Popen([lab, 'serve', tree, data, '0.05'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True); s.read()
    def read(s): return json.loads(s.p.stdout.readline())
    def ask(s, c): s.p.stdin.write(c + '\n'); s.p.stdin.flush(); return s.read()
    def kill(s): s.p.send_signal(signal.SIGKILL); s.p.wait()
    def check(s, what):
        want = truth(); start = time.time()
        while True:
            s.ask('settle'); s.ask('dump ' + dump); got = set(open(dump, encoding='utf8').read().split('\0'))
            if got == want: return time.time() - start
            if time.time() - start > 20: break
            time.sleep(0.1)
        print('FAIL after', what, '| missing', sorted(want - got)[:5], len(want - got), '| extra', sorted(got - want)[:5], len(got - want)); print('log', [l for l in log[-60:]]); print({ascii(d): os.listdir(d) for d in {os.path.dirname(x) for x in got ^ want} if os.path.isdir(d)}); s.kill(); sys.exit(1)
def folders(): return [d for d, _, _ in os.walk(tree)]
def name(): return rng.choice(['a', 'b', 'Notes', 'notes', 'é', 'e\u0301', '東京', 'x.app', 'deck.key', '.hidden', 'node_modules', 'q.noindex']) + (str(rng.randrange(40)) if rng.random() < .7 else '')
log = []
def pick(entries): e = rng.choice(entries); log.append(ascii(e[len(tree):])); return e
def step():
    k = rng.randrange(12); d = rng.choice(folders()); p = d + '/' + name()
    log.append((k, ascii(p[len(tree):])))
    entries = [d + '/' + e for e in os.listdir(d) if d != tree or e != 'Library']
    try:
        if k < 3: open(p, 'w').write('x' * rng.randrange(99)); return 'write'
        if k < 5: os.makedirs(p + '/deep/er', exist_ok=True); open(p + '/deep/er/file', 'w').close(); return 'folders'
        if k == 5 and entries: os.rename(pick(entries), p); return 'rename'
        if k == 6 and entries:
            e = pick(entries); shutil.rmtree(e) if os.path.isdir(e) and not os.path.islink(e) else os.remove(e); return 'remove'
        if k == 7 and entries: subprocess.run(['cp', '-Rc', pick(entries), p], capture_output=True); return 'clone'
        if k == 8 and entries: os.rename(pick(entries), base + '/away'); shutil.rmtree(base + '/away', True) if os.path.isdir(base + '/away') else os.remove(base + '/away'); return 'move out'
        if k == 9: os.makedirs(base + '/in/sub', exist_ok=True); open(base + '/in/sub/f', 'w').close(); os.rename(base + '/in', p); return 'move in'
        if k == 10: [open(f'{d}/burst{i}', 'w').close() for i in range(200)]; return 'burst'
        if k == 11 and entries: e = pick(entries); os.rename(e, d + '/' + os.path.basename(e).swapcase()); return 'case'
    except OSError: pass
    return 'nothing'
index = Index(); index.check('start'); times = []; kills = stops = away = 0
for r in range(rounds):
    did = [step() for _ in range(rng.randrange(1, 24))]
    roll = rng.random()
    if roll < .25: index.kill(); kills += 1; did += ['KILL'] + [step() for _ in range(9)]; index = Index()
    elif roll < .4: index.ask('stop'); index.p.wait(); stops += 1; did += ['STOP'] + [step() for _ in range(9)]; index = Index()
    times.append(index.check(did))
print(f"PASS: {rounds} rounds, {kills} kills, {stops} stops, {len(truth())} entries at the end; caught up in {sorted(times)[len(times)//2]*1000:.0f} ms, worst {max(times)*1000:.0f}")
index.ask('stop')
