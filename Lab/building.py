"""What the index costs while software is built in a folder it covers, on invented files.
Usage: building.py <files-lab> <scratch> [seconds]"""
import json, os, shutil, subprocess, sys, threading, time
lab, scratch, long = sys.argv[1], os.path.realpath(sys.argv[2]), int(sys.argv[3]) if len(sys.argv) > 3 else 128
tree, data = scratch + '/tree', scratch + '/index'
for p in (tree, data): shutil.rmtree(p, ignore_errors=True); os.makedirs(p)
def write(p, text='x'): os.makedirs(os.path.dirname(p), exist_ok=True); open(p, 'w').write(text)
# Three projects and some documents. One builds into `target`, one into `build/`, one into a folder of any name.
for p in 'anchor', 'beacon', 'compass':
    write(f'{tree}/{p}/.git/HEAD'); write(f'{tree}/{p}/.gitignore', 'build/\n*.log\n')
    for n in range(2000): write(f'{tree}/{p}/src/part{n % 40}/file {n}.swift', f'let tide{n} = {n}')
for n in range(20000): write(f'{tree}/Documents/{n % 200}/note {n}.md', 'low tide')
write(f'{tree}/anchor/target/CACHEDIR.TAG'); write(f'{tree}/compass/made/ModuleCache.noindex/x')
outs = [f'{tree}/anchor/target', f'{tree}/beacon/build', f'{tree}/compass/made', f'{tree}/compass/products']
for o in outs:
    for n in range(20000): write(f'{o}/deps/{n % 100}/object {n}.o')
p = subprocess.Popen([lab, 'serve', tree, data, '8'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
def ask(c): p.stdin.write(c + '\n'); p.stdin.flush(); return json.loads(p.stdout.readline())
start = json.loads(p.stdout.readline())
time.sleep(12); ask('settle')
stop = threading.Event(); made = [0]
def has(name): return any(h.endswith('/' + name + '.txt') for h in ask('search ' + name)['hits'])
def build(o, n=0):
    # As compilers do: written beside, renamed into place; whole folders too.
    while not stop.is_set():
        d = f'{o}/incremental/unit-{n % 50}'
        for k in range(20): write(f'{d}.part/{k}.o')
        shutil.rmtree(d, ignore_errors=True); os.rename(d + '.part', d)
        for k in range(20): write(f'{o}/deps/{n % 100}/object {k}.tmp'); os.replace(f'{o}/deps/{n % 100}/object {k}.tmp', f'{o}/deps/{n % 100}/object {k}.o')
        if n % 10 == 0: os.rename(f'{o}/deps', f'{o}/deps-old'); os.rename(f'{o}/deps-old', f'{o}/deps')
        made[0] += 1; n += 1; time.sleep(.1)
u, h, t = ask('usage'), ask('heard'), time.time()
ts = [threading.Thread(target=build, args=(o,)) for o in outs]; [x.start() for x in ts]
found = []
for n in range(3):
    # What he makes himself meanwhile: how long until it is found, without opening the launcher.
    time.sleep(long / 4); name = f'mine {n}'; write(f'{tree}/Documents/{n}/{name}.txt'); at = time.time()
    while not has(name) and time.time() - at < 30: time.sleep(.25)
    found.append(round(time.time() - at, 1))
time.sleep(max(0, long - (time.time() - t))); wall = time.time() - t
v, g = ask('usage'), ask('heard')
# In the folder that is being built in: opening the launcher asks for it.
write(f'{tree}/compass/products/mine too.txt'); ask('refresh'); at = time.time()
while not has('mine too') and time.time() - at < 30: time.sleep(.05)
opened = round(time.time() - at, 2)
stop.set(); [x.join() for x in ts]
time.sleep(20); w = ask('usage'); time.sleep(10); x = ask('usage')
print(json.dumps({'names': start['count'], 'seconds': round(wall), 'builds': made[0], 'events a second': round((g['heard'] - h['heard']) / wall), 'folders read': g['read'] - h['read'],
      'processor s': round(v['cpu'] - u['cpu'], 2), '% of a core': round(100 * (v['cpu'] - u['cpu']) / wall, 2), 'own file found after s': found, 'in the busy folder, launcher opened, s': opened,
      'idle after, processor s in 10': round(x['cpu'] - w['cpu'], 3)}))
ask('stop')
