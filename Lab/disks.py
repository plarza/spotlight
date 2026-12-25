"""What a disk can do to the index: disks.py <files-lab> <folder on a disk of its own> <scratch folder for images>"""
import json, os, shutil, signal, subprocess, sys, time
lab, base, scratch = sys.argv[1], os.path.realpath(sys.argv[2]), sys.argv[3]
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
tree = fresh(base + '/full'); [write(f'{tree}/d{n % 90}/gull {n}.txt', 'gull' * 40) for n in range(6000)]
i = Index(tree, fresh(here + '/index'))
with open(here + '/filler', 'wb') as f:
    try:
        while True: f.write(b'x' * 65536); f.flush()
    except OSError: pass
[write(f'{tree}/late/heron {n}.txt', 'heron') for n in range(5000)]
say('Disk full: new files are still found', i.until('heron 4999.txt', {'heron 4999.txt'}, 30))
i.kill(); i = Index(tree, here + '/index'); say('Killed and started on the full disk', i.until('heron 4999.txt', {'heron 4999.txt'}, 30) and i.ask('count')['count'] >= 11000, i.ask('count'))
os.remove(here + '/filler'); write(tree + '/late/heron last.txt'); i.until('heron last', {'heron last.txt'}); i.stop()
i = Index(tree, here + '/index'); say('Room again: saved', i.ask('count')['count'] == 6000 + 5001 + 90 + 1 + 1, i.ask('count')); i.stop()

# A damaged file.
for name in ('names.idx', 'text.json'):
    p = here + '/index/' + name; b = bytearray(open(p, 'rb').read()); b[len(b) // 2] ^= 0xff; open(p, 'wb').write(b)
    i = Index(tree, here + '/index'); say(f'A byte wrong in {name}: made again', i.ask('count')['count'] == 11093 and i.until('gull 5999.txt', {'gull 5999.txt'}), i.ask('count')); i.stop()
sh('hdiutil', 'detach', '-force', here); os.remove(image)

# Changes in folders left out, and none at all.
write(tree + '/Library/a'); i = Index(tree, fresh(base + '/idle-index'), '1'); i.ask('settle'); time.sleep(4)
a = i.ask('heard')['heard']; [write(f'{tree}/Library/x{n}') for n in range(2000)]; time.sleep(3)
say('2,000 files in a folder left out: nothing heard', i.ask('heard')['heard'] == a, i.ask('heard')['heard'] - a)
u = i.ask('usage'); time.sleep(30); v = i.ask('usage')
print(f"30 s with nothing changing: {(v['cpu'] - u['cpu']) * 1000:.2f} ms of CPU, {v['wakes'] - u['wakes']} wakes, {v['writtenMB'] - u['writtenMB']:.3f} MB written; {v['footprintMB']:.1f} MB")
say('No work while idle (asking costs a wake or two)', v['cpu'] - u['cpu'] < .002 and v['wakes'] - u['wakes'] <= 4)
i.stop(); print('PASS' if not bad else f'FAILED: {bad}')
