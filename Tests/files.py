"""The file index end to end, on invented files on a small disk image: ordinary changes, killed once, a disk that goes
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
