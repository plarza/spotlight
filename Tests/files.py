"""The file index end to end, on invented files on a small disk image: ordinary changes, software being built, killed once, a disk that goes
away and comes back, a full disk, a damaged file, many changes at once, quitting while busy, and idling."""
import json, os, shutil, signal, subprocess, sys, time
lab = sys.argv[1]; scratch = os.path.realpath(sys.argv[2]); base = os.path.realpath('/private/tmp') + f'/spotlight-files-{os.getpid()}/x'; os.makedirs(os.path.dirname(base))
bad = 0
def say(what, good, note=''):
    global bad; bad += not good; print(('ok    ' if good else 'FAIL  ') + what, '' if good else note, flush=True)
def sh(*a): return subprocess.run(a, capture_output=True, text=True)
class Index:
    def __init__(s, scope, data, latency='0.05'): s.p = subprocess.Popen([lab, 'serve', scope, data, latency], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True); s.read()
    def read(s): return json.loads(s.p.stdout.readline())
    def ask(s, c): s.p.stdin.write(c + '\n'); s.p.stdin.flush(); return s.read()
    def kill(s): s.p.send_signal(signal.SIGKILL); s.p.wait()
    def stop(s): s.ask('stop'); s.p.wait()
    def names(s, q): return {os.path.basename(p) for p in s.ask('search ' + q)['hits']}
    def until(s, q, want, wait=15):
        t = time.time()
        while time.time() - t < wait:
            s.ask('settle')
            if s.names(q) == want: return True
            time.sleep(.1)
        return False
def write(p, text=''): os.makedirs(os.path.dirname(p), exist_ok=True); open(p, 'w').write(text)
def fresh(p): shutil.rmtree(p, ignore_errors=True); os.makedirs(p); return p

# Ordinary changes, and killed in the middle of some.
t = fresh(base + '/use'); write(t + '/Library/x'); write(t + '/a/plan one.txt', 'low tide at noon')
i = Index(t, fresh(base + '/use-index')); os.rename(t + '/a', t + '/b'); write(t + '/New/deep/er/plan two.txt', 'high tide')
say('A folder renamed, one made at the top', i.until('plan', {'plan one.txt', 'plan two.txt'}) and all('/a/' not in p for p in i.ask('search plan')['hits']))
os.rename(t + '/New/deep', base + '/gone'); write(t + '/b/Résumé.md', 'x'); os.rename(t + '/b/plan one.txt', t + '/b/PLAN ONE.txt')
say('A folder in a new folder moved out; only the case changed; accents', i.until('plan', {'PLAN ONE.txt'}) and i.names('resume') == {'Résumé.md'}, i.names('plan'))
i.kill(); write(t + '/b/plan three.txt', 'a tide table'); os.remove(t + '/b/PLAN ONE.txt'); i = Index(t, base + '/use-index')
say('Killed, changed meanwhile, started', i.until('plan', {'plan three.txt'}), i.names('plan'))
say('By its text', [os.path.basename(p) for p in i.ask('lines tide table')['lines']] == ['plan three.txt'])
write(t + '/b/plan three.txt', 'a tide chart'); time.sleep(.3); i.ask('settle')
say('Changed again: by what it says now', i.ask('lines tide table')['lines'] == [] and len(i.ask('lines tide chart')['lines']) == 1)
u = i.ask('usage')['cpu']; [write(f'{t}/many/heap {n}.txt') for n in range(4000)]; ok = i.until('heap 3999', {'heap 3999.txt'}); shutil.rmtree(t + '/many'); ok = ok and i.until('heap 3999', set()); u = i.ask('usage')['cpu'] - u
say(f'4,000 files made and removed: {u:.2f} s of CPU', ok and u < 2.5)
ms = i.ask('busy')['ms']; say(f'Quit while reading everything: {ms:.0f} ms', ms < 1000)

# Folders of made things: shown, not looked into, also when it turns out later. One's own scripts in build/ are found.
t = fresh(base + '/made'); write(t + '/anchor/.git/HEAD'); write(t + '/anchor/.gitignore', '# made\n/build/\n'); write(t + '/anchor/build/reef one.txt')
write(t + '/beacon/.git/HEAD'); write(t + '/beacon/build/reef two.sh'); write(t + '/beacon/any/CACHEDIR.TAG'); write(t + '/beacon/any/deep/reef three.txt'); write(t + '/beacon/later/reef four.txt')
write(t + '/beacon/node_modules/reef five.txt'); write(t + '/out/ModuleCache.noindex/x'); write(t + '/out/reef six.txt')
i = Index(t, fresh(base + '/made-index')); say('Made things are left out, one\'s own build scripts are not', i.until('reef', {'reef two.sh', 'reef four.txt'}), i.names('reef'))
say('The folder itself is still found', i.names('any') == {'any'}, i.names('any'))
write(t + '/beacon/later/CACHEDIR.TAG'); say('A folder that turns out to be made', i.until('reef', {'reef two.sh'}), i.names('reef'))
r = i.ask('heard')['read']; [(write(t + f'/beacon/any/new{n}.part/x.o'), os.rename(t + f'/beacon/any/new{n}.part', t + f'/beacon/any/new{n}')) for n in range(300)]; time.sleep(1); i.ask('settle')
say('Building in it reads nothing', i.ask('heard')['read'] == r, i.ask('heard')['read'] - r)
os.rename(t + '/beacon/any', t + '/gone'); shutil.rmtree(t + '/gone'); write(t + '/beacon/any/reef seven.txt'); say('Gone, and one of that name by hand', i.until('reef', {'reef two.sh', 'reef seven.txt'}), i.names('reef')); i.stop()

# A folder that keeps changing is read ever more seldom; the others at once; all of it when the launcher asks.
t = fresh(base + '/busy'); [write(f'{t}/works/part{n}/x.o') for n in range(200)]; write(t + '/quiet/shoal one.txt')
i = Index(t, fresh(base + '/busy-index'), '0.25'); time.sleep(1); r = i.ask('heard')['read']
for n in range(80): os.rename(t + '/works', t + '/moved'); os.rename(t + '/moved', t + '/works'); write(f'{t}/works/shoal {n}.txt'); time.sleep(.1)
r = i.ask('heard')['read'] - r; say(f'Renamed 160 times, with 200 folders in it: {r} folders read, 32,000 if each time', r < 3200)
write(t + '/quiet/shoal two.txt'); at = time.time()
while 'shoal two.txt' not in i.names('shoal two') and time.time() - at < 8: time.sleep(.05)
say(f'Another folder meanwhile: {time.time() - at:.1f} s', time.time() - at < 2)
write(t + '/works/shoal last.txt'); i.ask('refresh'); at = time.time()
while 'shoal last.txt' not in i.names('shoal last') and time.time() - at < 8: time.sleep(.05)
say(f'The busy one, as the launcher opens: {time.time() - at:.2f} s', time.time() - at < 1)
u = i.ask('usage')['cpu']; [write(f'{t}/works/drift {n}.o') for n in range(10000)]; time.sleep(2); u = i.ask('usage')['cpu'] - u; say(f'10,000 files in the busy folder: {u:.2f} s of CPU', u < 1.5)
i.ask('settle'); time.sleep(.3); i.ask('settle'); want = {f'shoal {n}.txt' for n in range(80)} | {'shoal one.txt', 'shoal two.txt', 'shoal last.txt'}
say('Nothing is missed', i.until('shoal', want), len(i.names('shoal') ^ want)); i.stop()

# What comes first: what was opened, its kind and project before others; words in any order; one slip. Nix's store isn't looked into.
t = fresh(base + '/first'); NS = 'com.apple.lastuseddate#PS'
def opened(p, days): sh('xattr', '-wx', NS, int(time.time() - days * 86400).to_bytes(8, 'little').hex() + '00' * 8, p)
for n in range(40): write(f'{t}/works/engine/src/deep/harbour {n}.c')
write(t + '/Papers/harbour lease.pdf'); write(t + '/Papers/harbour map.pdf'); write(t + '/works/engine/build/harbour.o'); write(t + '/nix/store/abc-harbour/harbour.nix'); write(t + '/Trips/lisbon/ticket.pdf')
opened(t + '/Papers/harbour map.pdf', 2)
i = Index(t, fresh(base + '/first-index')); i.ask('settle'); now = lambda q: [os.path.basename(p) for p in i.ask('now ' + q)['hits']]
say('The file opened before comes first, the next of its kind second', now('harbour')[:2] == ['harbour map.pdf', 'harbour lease.pdf'], now('harbour'))
say('Nix\'s store is not looked into', i.names('harbour.nix') == set(), i.names('harbour.nix'))
opened(t + '/Papers/harbour lease.pdf', 0); at = time.time()
while now('harbour')[0] != 'harbour lease.pdf' and time.time() - at < 8: i.ask('settle'); time.sleep(.05)
say('Opened just now: first from then on', now('harbour')[0] == 'harbour lease.pdf', now('harbour'))
i.stop(); i = Index(t, base + '/first-index'); say('And after starting again', now('harbour')[:2] == ['harbour lease.pdf', 'harbour map.pdf'], now('harbour'))
say('The folder before or after the name', now('lisbon ticket')[:1] == now('ticket lisbon')[:1] == ['ticket.pdf'], now('ticket lisbon'))
slips = ['habrour', 'harbuor', 'harbor lease', 'harrbour lease', 'harvour lease']
say('One slip', all(now(q)[:1] in (['harbour lease.pdf'], ['harbour map.pdf']) for q in slips), [now(q)[:1] for q in slips])
say('The very letters come before a slip', now('tick') == ['ticket.pdf'], now('tick')); i.stop()

# A disk that is taken away, changed elsewhere, and brought back.
image, here, away = scratch + '/small.sparseimage', base + '-small', base + '-away'
for m in (here, away): sh('hdiutil', 'detach', '-force', m)
if os.path.exists(image): os.remove(image)
sh('hdiutil', 'create', '-size', '64m', '-type', 'SPARSE', '-fs', 'APFS', '-volname', 'LabSmall', image)
attach = lambda at: sh('hdiutil', 'attach', '-nobrowse', '-mountpoint', at, image)
attach(here); write(here + '/docs/ferry one.txt', 'the ferry leaves'); write(here + '/docs/ferry two.txt', 'x')
write(fresh(base + '/home') + '/ferry home.txt', 'the ferry waits')
i = Index(base + '/home:' + here, fresh(base + '/disk-index'))
say('Found on both disks', i.until('ferry', {'ferry one.txt', 'ferry two.txt', 'ferry home.txt'}), i.names('ferry'))
sh('hdiutil', 'detach', here)
say('Disk gone: its files are not shown, the others are', i.until('ferry', {'ferry home.txt'}), i.names('ferry'))
attach(away); os.remove(away + '/docs/ferry two.txt'); write(away + '/docs/new/ferry three.txt', 'a new ferry'); sh('hdiutil', 'detach', away)
attach(here)
say('Disk back, changed on another Mac: right again', i.until('ferry', {'ferry one.txt', 'ferry three.txt', 'ferry home.txt'}), i.names('ferry'))
write(here + '/docs/ferry four.txt'); say('And still watched', i.until('ferry', {'ferry one.txt', 'ferry three.txt', 'ferry four.txt', 'ferry home.txt'}), i.names('ferry'))
i.stop(); sh('hdiutil', 'detach', here)
i = Index(base + '/home:' + here, base + '/disk-index'); say('Started without the disk', i.until('ferry', {'ferry home.txt'}), i.names('ferry'))
attach(here); say('Plugged in later', i.until('ferry', {'ferry one.txt', 'ferry three.txt', 'ferry four.txt', 'ferry home.txt'}), i.names('ferry')); i.stop()

# A full disk.
tree = fresh(base + '/full'); [write(f'{tree}/d{n % 90}/gull {n}.txt', 'gull' * 40) for n in range(1500)]
i = Index(tree, fresh(here + '/index'))
with open(here + '/filler', 'wb') as f:
    try:
        while True: f.write(b'x' * 65536); f.flush()
    except OSError: pass
[write(f'{tree}/late/heron {n}.txt', 'heron') for n in range(1200)]
say('Disk full: new files are still found', i.until('heron 1199.txt', {'heron 1199.txt'}, 30))
i.kill(); i = Index(tree, here + '/index'); say('Killed and started on the full disk', i.until('heron 1199.txt', {'heron 1199.txt'}, 30) and i.ask('count')['count'] >= 2700, i.ask('count'))
os.remove(here + '/filler'); write(tree + '/late/heron last.txt'); i.until('heron last', {'heron last.txt'}); i.stop()
i = Index(tree, here + '/index'); say('Room again: saved', i.ask('count')['count'] == 1500 + 1201 + 90 + 1 + 1, i.ask('count')); i.stop()

# A damaged file.
for name in ('names.idx', 'text.json'):
    p = here + '/index/' + name; b = bytearray(open(p, 'rb').read()); b[len(b) // 2] ^= 0xff; open(p, 'wb').write(b)
    i = Index(tree, here + '/index'); say(f'A byte wrong in {name}: made again', i.ask('count')['count'] == 2793 and i.until('gull 1499.txt', {'gull 1499.txt'}), i.ask('count')); i.stop()
sh('hdiutil', 'detach', '-force', here); os.remove(image)

# Changes in folders left out, and none at all.
write(tree + '/Library/a'); i = Index(tree, fresh(base + '/idle-index'), '1'); i.ask('settle'); time.sleep(4)
a = i.ask('heard')['heard']; [write(f'{tree}/Library/x{n}') for n in range(2000)]; time.sleep(3)
say('2,000 files in a folder left out: nothing heard', i.ask('heard')['heard'] == a, i.ask('heard')['heard'] - a)
u = i.ask('usage'); time.sleep(8); v = i.ask('usage')
print(f"8 s with nothing changing: {(v['cpu'] - u['cpu']) * 1000:.2f} ms of CPU, {v['wakes'] - u['wakes']} wakes, {v['writtenMB'] - u['writtenMB']:.3f} MB written; {v['footprintMB']:.1f} MB")
say('No work while idle (asking costs a wake or two)', v['cpu'] - u['cpu'] < .002 and v['wakes'] - u['wakes'] <= 4)
i.stop(); shutil.rmtree(os.path.dirname(base), ignore_errors=True); print('PASS' if not bad else f'FAILED: {bad}')
sys.exit(bool(bad))
