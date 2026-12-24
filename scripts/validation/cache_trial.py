#!/usr/bin/env python3
"""One supervised trial cleanup of one real package cache, with evidence that no later run can change (M20-R1, F-3).

  cache_trial.py prepare CANDIDATE_DIR                       build and pin the binaries of the committed source
  cache_trial.py preview CANDIDATE_DIR EVIDENCE_DIR TOOL...  everything but the cleanup; changes nothing in a cache
  cache_trial.py run     CANDIDATE_DIR EVIDENCE_DIR TOOL...  Loadvian shows each cache and asks for a typed code
  cache_trial.py check   RUN_DIR...                          is the evidence complete and unchanged?

Every tool of every start gets a folder of its own. It is called `<id>.incomplete` until everything is in it; then a manifest
with checksums is written, the files become read-only and the folder gets its final name in one step. A run that ended early
keeps the suffix and is never continued.

Kept: kinds, sizes, dates and file numbers. A path is kept as a digest; only paths outside the cache that changed are named.
Contents are never kept; npm's logs are compared by checksum. `run` deletes a real cache: the Product Owner's approval for
exactly that run comes first (CLAUDE.md, Hard limits).
"""
import contextlib, datetime, glob, hashlib, json, os, secrets, shutil, stat, subprocess, sys, tempfile, threading, time

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))
# Cache, and what of the same tool lies next to it.
TOOLS = {
    'composer': ('Library/Caches/composer', ['.composer', '.config/composer']),
    'swiftpm': ('Library/Caches/org.swift.swiftpm', ['Library/org.swift.swiftpm', '.swiftpm']),
    'npm': ('.npm/_cacache', ['.npm']),
}
MANIFESTS = {'package.json', 'package-lock.json', 'yarn.lock', 'pnpm-lock.yaml', 'composer.json', 'composer.lock', 'Package.swift',
             'Package.resolved', 'requirements.txt', 'pyproject.toml', 'uv.lock'}
DEPENDENCIES = {'node_modules', 'vendor', '.venv', 'venv'}
SKIPPED = DEPENDENCIES | {'.git', '.build', 'build', 'DerivedData'}


class Stop(Exception):
    pass


def now():
    return datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.%fZ')


def digest(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        while block := f.read(1 << 20):
            h.update(block)
    return h.hexdigest()


def pressure():
    return int(subprocess.run(['/usr/sbin/sysctl', '-n', 'kern.memorystatus_vm_pressure_level'], capture_output=True, check=True).stdout)


class Evidence:
    """A folder in which every file is written once."""

    def __init__(self, root, tool):
        os.makedirs(root, mode=0o700, exist_ok=True)
        self.id = datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%SZ') + f'-{tool}-{secrets.token_hex(4)}'
        self.final = os.path.join(root, self.id)
        self.dir = self.final + '.incomplete'
        os.mkdir(self.dir, 0o700)

    def write(self, name, value):
        data = value if isinstance(value, bytes) else (json.dumps(value, indent=1, sort_keys=True) + '\n').encode()
        fd = os.open(os.path.join(self.dir, name), os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, 'wb') as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())

    def finish(self):
        names = sorted(os.listdir(self.dir))
        self.write('MANIFEST.json', {'run': self.id, 'finishedAt': now(), 'files': {
            n: {'sha256': digest(os.path.join(self.dir, n)), 'bytes': os.path.getsize(os.path.join(self.dir, n))} for n in names}})
        for n in os.listdir(self.dir):
            os.chmod(os.path.join(self.dir, n), 0o400)
        if os.path.lexists(self.final):
            raise Stop('a run with this id exists')
        os.rename(self.dir, self.final)
        os.chmod(self.final, 0o500)
        return self.final


def check(run):
    """Problems of a run folder; an empty list means complete and unchanged."""
    if run.rstrip('/').endswith('.incomplete'):
        return ['the run did not finish']
    try:
        with open(os.path.join(run, 'MANIFEST.json')) as f:
            manifest = json.load(f)
        files, name = manifest['files'], manifest['run']
    except (OSError, ValueError, KeyError) as e:
        return [f'no usable manifest ({type(e).__name__})']
    out = [] if name == os.path.basename(os.path.realpath(run)) else ['the manifest belongs to another run']
    found = set(os.listdir(run)) - {'MANIFEST.json'}
    out += [f'missing: {n}' for n in sorted(set(files) - found)] + [f'not in the manifest: {n}' for n in sorted(found - set(files))]
    return out + [f'changed: {n}' for n in sorted(found & set(files)) if digest(os.path.join(run, n)) != files[n]['sha256']]


class Snapshot:
    def __init__(self, home):
        self.home, self.entries, self.names = home, {}, {}

    def add(self, path, contents=False):
        try:
            s = os.lstat(path)
        except OSError:
            return
        key = hashlib.sha256(os.path.relpath(path, self.home).encode('utf-8', 'surrogateescape')).hexdigest()[:32]
        folder = stat.S_ISDIR(s.st_mode)
        # A folder's own date changes when the cache below it goes; its entries are compared one by one.
        self.entries[key] = [stat.S_IFMT(s.st_mode), s.st_ino, 0 if folder else s.st_size, 0 if folder else s.st_mtime_ns]
        if contents and stat.S_ISREG(s.st_mode):
            self.entries[key].append(digest(path))
        self.names[key] = os.path.relpath(path, self.home)

    def tree(self, root, skip=None):
        for d, folders, files in os.walk(root):
            folders[:] = [x for x in folders if os.path.join(d, x) != skip]
            self.add(d)
            for n in files + [x for x in folders if os.path.islink(os.path.join(d, x))]:
                self.add(os.path.join(d, n), contents=d == os.path.join(self.home, '.npm/_logs'))
        return self

    @classmethod
    def outside(cls, home, tool):
        cache, beside = TOOLS[tool]
        s = cls(home)
        for r in beside:
            s.tree(os.path.join(home, r), skip=os.path.join(home, cache))
        for d, folders, files in os.walk(os.path.join(home, 'Sites')):
            for x in folders:
                if x in DEPENDENCIES:
                    s.add(os.path.join(d, x))
            folders[:] = [x for x in folders if x not in SKIPPED]
            for f in files:
                if f in MANIFESTS:
                    s.add(os.path.join(d, f))
        return s


def difference(a, b):
    def names(keys):
        return sorted((a.names | b.names)[k] for k in keys)
    return {'before': len(a.entries), 'after': len(b.entries), 'gone': names(a.entries.keys() - b.entries.keys()),
            'new': names(b.entries.keys() - a.entries.keys()), 'changed': names(k for k in a.entries.keys() & b.entries.keys() if a.entries[k] != b.entries[k])}


def target(path):
    """Identity of the cache folder; None when it is not there."""
    try:
        s = os.lstat(path)
    except FileNotFoundError:
        return None
    if not stat.S_ISDIR(s.st_mode) or os.path.realpath(path) != path:
        raise Stop('the cache is not an ordinary folder')
    return {'device': s.st_dev, 'inode': s.st_ino, 'owner': s.st_uid, 'mode': oct(s.st_mode & 0o7777)}


@contextlib.contextmanager
def service(binary, home, log):
    p = subprocess.Popen([binary, 'run', '--test-namespace', '--state-dir', home + '/state', '--runtime-dir', home + '/run'], stdout=log, stderr=log, stdin=subprocess.DEVNULL)
    try:
        for _ in range(100):
            if os.path.exists(home + '/run/loadviand.sock'):
                break
            if p.poll() is not None:
                raise Stop('the isolated service did not start')
            time.sleep(0.1)
        else:
            raise Stop('the isolated service did not answer')
        yield
    finally:
        p.terminate()
        try:
            p.wait(10)
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait()


def watch(seen, end):
    """Names of the npm logs that appear in Loadvian's private folders."""
    pattern = glob.escape(os.path.realpath(tempfile.gettempdir())) + '/loadvian-tool.*/logs/*'
    while not end.wait(0.01):
        for p in glob.glob(pattern):
            seen.setdefault(os.path.relpath(p, os.path.realpath(tempfile.gettempdir())), now())


def load_candidate(folder):
    with open(os.path.join(folder, 'candidate.json')) as f:
        c = json.load(f)
    for n, sha in c['binaries'].items():
        if digest(os.path.join(folder, n)) != sha:
            raise Stop(f'{n} is not the binary of the candidate')
    return c


def trial(candidate_dir, root, tool, clean, home=None, pressure=pressure):
    """Returns the evidence folder and the result."""
    home = os.path.realpath(home or os.path.expanduser('~'))
    candidate = load_candidate(candidate_dir)
    if pressure() != 1:
        raise Stop('memory pressure is not normal')
    cache = os.path.join(home, TOOLS[tool][0])
    e = Evidence(root, tool)
    temporary = tempfile.mkdtemp(prefix='loadvian-trial.', dir='/private/tmp')
    try:
        e.write('run.json', {'run': e.id, 'startedAt': now(), 'mode': 'run' if clean else 'preview', 'tool': tool, 'candidate': candidate,
                             'cache': '~/' + TOOLS[tool][0], 'target': target(cache), 'macOS': os.uname().version})
        open(temporary + '/.loadvian-cleanup-test-home', 'x').close()

        def loadvian(*words, inherit=False):
            a = [os.path.join(candidate_dir, 'loadvian'), 'cleanup', *words, '--pilot-cache', tool, '--test-home', temporary]
            if inherit:
                return subprocess.run(a).returncode
            r = subprocess.run(a + ['--json'], capture_output=True, stdin=subprocess.DEVNULL)
            try:
                return {'exit': r.returncode, 'answer': json.loads(r.stdout or r.stderr)}
            except ValueError:
                return {'exit': r.returncode, 'answer': None, 'text': (r.stdout + r.stderr).decode(errors='replace')[:4000]}

        with open(temporary + '/service.log', 'xb') as log, service(os.path.join(candidate_dir, 'loadviand'), temporary, log):
            before = Snapshot.outside(home, tool), Snapshot(home).tree(cache)
            e.write('outside.before.json', before[0].entries)
            e.write('cache.before.json', before[1].entries)
            preview = loadvian('preview', tool)
            e.write('preview.json', preview)
            result = {'mode': 'run' if clean else 'preview', 'startedAt': now()}
            if clean:
                logs, end = {}, threading.Event()
                w = threading.Thread(target=watch, args=(logs, end), daemon=True)
                w.start()
                try:
                    result['exit'] = loadvian('run', tool, inherit=True)
                finally:
                    end.set()
                    w.join()
                result['endedAt'] = now()
                e.write('npm-logs.json', logs)
                history = loadvian('history')
                e.write('history.json', history)
                operations = ((history['answer'] or {}).get('data') or {}).get('operations') or []
                result['operation'] = operations[0] if operations else None
                e.write('verify.json', loadvian('verify', operations[0]['id']) if operations else {})
                e.write('recover.json', loadvian('recover'))
            after = Snapshot.outside(home, tool), Snapshot(home).tree(cache)
            e.write('outside.after.json', after[0].entries)
            e.write('cache.after.json', after[1].entries)
        for i, p in enumerate(sorted(glob.glob(temporary + '/Library/Application Support/Loadvian/cleanup/*.json'))):
            with open(p, 'rb') as f:
                e.write(f'record-{i}.json', f.read())
        with open(temporary + '/service.log', 'rb') as f:
            e.write('service.log', f.read())
        result['outside'] = difference(before[0], after[0])
        d = difference(before[1], after[1])
        # Names inside the cache say what was installed: numbers are enough.
        result['cache'] = {k: v if isinstance(v, int) else len(v) for k, v in d.items()}
        result['targetAfter'] = target(cache)
        touched = result['outside']
        result['outsideUnchanged'] = not (touched['gone'] or touched['new'] or touched['changed'])
        e.write('result.json', result)
        return e.finish(), result
    except BaseException as x:
        with contextlib.suppress(OSError):
            e.write('aborted.json', {'at': now(), 'why': f'{type(x).__name__}: {x}'})
        raise
    finally:
        shutil.rmtree(temporary, ignore_errors=True)


def prepare(folder):
    def git(*a):
        return subprocess.run(['git', '-C', REPO, *a], capture_output=True, check=True, text=True).stdout.strip()
    if git('status', '--porcelain'):
        raise Stop('commit first: the binaries must belong to one commit')
    sha = git('rev-parse', 'HEAD')
    subprocess.run(['swift', 'build', '-j', '2', '--package-path', REPO], check=True)
    if git('rev-parse', 'HEAD') != sha or git('status', '--porcelain'):
        raise Stop('the source changed during the build')
    os.makedirs(os.path.dirname(os.path.abspath(folder)), exist_ok=True)
    os.mkdir(folder, 0o700)
    binaries = {}
    for n in ('loadvian', 'loadviand'):
        shutil.copy2(os.path.join(REPO, '.build/debug', n), os.path.join(folder, n))
        binaries[n] = digest(os.path.join(folder, n))
    with open(os.path.join(folder, 'candidate.json'), 'x') as f:
        json.dump({'commit': sha, 'binaries': binaries, 'builtAt': now()}, f, indent=1)
    print(sha)


def main(a):
    if len(a) == 2 and a[0] == 'prepare':
        return prepare(a[1])
    if len(a) >= 2 and a[0] == 'check':
        bad = 0
        for run in a[1:]:
            problems = check(run)
            bad |= bool(problems)
            print(f'{os.path.basename(run.rstrip("/"))}: ' + ('; '.join(problems) if problems else 'complete and unchanged'))
        return bad
    if len(a) >= 4 and a[0] in ('preview', 'run') and all(t in TOOLS for t in a[3:]) and len(set(a[3:])) == len(a[3:]):
        for tool in a[3:]:
            folder, r = trial(a[1], a[2], tool, clean=a[0] == 'run')
            done = (r.get('operation') or {}).get('outcome', '-')
            print(f'{tool}: outcome {done}, outside the cache {"unchanged" if r["outsideUnchanged"] else "CHANGED"}\n  evidence: {folder}')
            if not r['outsideUnchanged'] and a[0] == 'run':
                print('Stopped: something outside the cache changed. Look at result.json before anything else.')
                return 3
            if a[0] == 'run' and done != 'deleted':
                print('Stopped: the cache was not completely cleaned.')
                return 4
        return 0
    print(__doc__)
    return 64


if __name__ == '__main__':
    try:
        sys.exit(main(sys.argv[1:]))
    except Stop as x:
        sys.exit(f'Stopped: {x}')
