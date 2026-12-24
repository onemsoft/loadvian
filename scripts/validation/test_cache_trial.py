"""Evidence of a trial is written once, complete and checkable. Synthetic home and invented binaries; nothing real is touched."""
import json, os, pathlib, stat, sys, tempfile, unittest
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import cache_trial as ct

SERVICE = '''#!/usr/bin/env python3 -I
import os, socket, sys, time
d = sys.argv[sys.argv.index('--runtime-dir') + 1]
os.makedirs(d); s = socket.socket(socket.AF_UNIX); s.bind(d + '/loadviand.sock'); time.sleep(60)
'''
# Empties the synthetic cache once; a second time there is nothing to do, like in the lost evidence of M20.
CLIENT = '''#!/usr/bin/env python3 -I
import json, os, shutil, sys
home, cache = HOME, HOME + '/.npm/_cacache'
verb, test = sys.argv[2], sys.argv[sys.argv.index('--test-home') + 1]
records = test + '/Library/Application Support/Loadvian/cleanup'
if verb == 'run':
    os.makedirs(records)
    gone = os.path.isdir(cache)
    if gone: shutil.rmtree(cache)
    if os.path.exists(home + '/break'): os.unlink(home + '/.npm/_logs/old.log')
    json.dump({'id': 'clr_1', 'outcome': 'deleted' if gone else 'refused'}, open(records + '/clr_1.json', 'w'))
    sys.exit(0 if gone else 2)
ops = [json.load(open(records + '/clr_1.json'))] if os.path.isdir(records) else []
print(json.dumps({'data': {'operations': ops, 'toolchain': 'npm 11.21.3'}}))
'''


def load(path):
    return json.loads(pathlib.Path(path).read_text())


class CacheTrialTests(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.base = os.path.realpath(t.name)
        self.home, self.candidate, self.root = (self.base + '/' + n for n in ('home', 'candidate', 'evidence'))
        self.fill()
        self.put('.npm/_logs/old.log', 'secret text')
        self.put('Sites/app/package.json', '{}')
        os.mkdir(self.candidate)
        for n, s in (('loadviand', SERVICE), ('loadvian', CLIENT.replace('HOME', repr(self.home)))):
            with open(f'{self.candidate}/{n}', 'w') as f:
                f.write(s.replace('/usr/bin/env python3 -I', sys.executable + ' -I'))
            os.chmod(f'{self.candidate}/{n}', 0o755)
        with open(self.candidate + '/candidate.json', 'w') as f:
            json.dump({'commit': 'c' * 40, 'binaries': {n: ct.digest(f'{self.candidate}/{n}') for n in ('loadvian', 'loadviand')}}, f)
        self.addCleanup(self.unlock)

    def unlock(self):
        for d, _, _ in os.walk(self.root):
            os.chmod(d, 0o700)

    def put(self, path, text):
        p = os.path.join(self.home, path)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, 'w') as f:
            f.write(text)

    def fill(self):
        for i in range(3):
            self.put(f'.npm/_cacache/private-package-{i}', 'x' * 100)

    def trial(self, clean=True, pressure=lambda: 1):
        return ct.trial(self.candidate, self.root, 'npm', clean, home=self.home, pressure=pressure)

    def contents(self, folder):
        return {n: (pathlib.Path(folder, n).read_bytes(), os.stat(os.path.join(folder, n)).st_mtime_ns) for n in os.listdir(folder)}

    def test_a_second_run_leaves_the_first_evidence_alone(self):
        first, r = self.trial()
        self.assertEqual((r['operation']['outcome'], r['cache']['before'], r['cache']['after'], r['outsideUnchanged']), ('deleted', 4, 0, True))
        kept = self.contents(first)
        second, r = self.trial()
        self.assertEqual(r['operation']['outcome'], 'refused')
        self.assertNotEqual(first, second)
        self.assertEqual(self.contents(first), kept)
        self.assertEqual((ct.check(first), ct.check(second)), ([], []))
        self.assertEqual(len(load(first + '/cache.before.json')), 4)
        self.assertEqual(load(second + '/cache.before.json'), {})

    def test_the_evidence_is_complete_private_and_read_only(self):
        folder, _ = self.trial()
        need = {'run.json', 'outside.before.json', 'outside.after.json', 'cache.before.json', 'cache.after.json', 'preview.json', 'history.json',
                'verify.json', 'recover.json', 'record-0.json', 'result.json', 'service.log', 'npm-logs.json', 'MANIFEST.json'}
        self.assertEqual(set(os.listdir(folder)), need)
        run = load(folder + '/run.json')
        self.assertEqual((run['candidate']['commit'], run['tool'], run['run']), ('c' * 40, 'npm', os.path.basename(folder)))
        self.assertTrue(run['target']['inode'] and run['startedAt'])
        self.assertEqual(stat.S_IMODE(os.stat(folder).st_mode), 0o500)
        for n, (data, _) in self.contents(folder).items():
            self.assertEqual(stat.S_IMODE(os.stat(f'{folder}/{n}').st_mode), 0o400, n)
            for private in (b'private-package', b'secret text', self.home.encode()):
                self.assertNotIn(private, data, n)

    def test_changes_and_unfinished_runs_are_noticed(self):
        folder, _ = self.trial()
        os.chmod(folder, 0o700)
        os.chmod(folder + '/result.json', 0o600)
        with open(folder + '/result.json', 'a') as f:
            f.write(' ')
        with open(folder + '/more', 'w'):
            pass
        os.unlink(folder + '/verify.json')
        self.assertEqual(ct.check(folder), ['missing: verify.json', 'not in the manifest: more', 'changed: result.json'])
        # The service cannot start: the folder keeps its suffix and says why.
        with open(self.candidate + '/loadviand', 'w') as f:
            f.write('#!/usr/bin/false\n')
        c = load(self.candidate + '/candidate.json')
        with self.assertRaises(ct.Stop):
            self.trial()
        self.assertEqual(len(os.listdir(self.root)), 1, 'another binary than the pinned one: not even a folder')
        c['binaries']['loadviand'] = ct.digest(self.candidate + '/loadviand')
        pathlib.Path(self.candidate, 'candidate.json').write_text(json.dumps(c))
        with self.assertRaises(ct.Stop):
            self.trial()
        left = [n for n in os.listdir(self.root) if n.endswith('.incomplete')]
        self.assertEqual(len(left), 1)
        self.assertEqual(ct.check(f'{self.root}/{left[0]}'), ['the run did not finish'])
        self.assertIn('service', load(f'{self.root}/{left[0]}/aborted.json')['why'])

    def test_a_file_is_written_once_and_an_id_used_once(self):
        a, b = ct.Evidence(self.root, 'npm'), ct.Evidence(self.root, 'npm')
        self.assertNotEqual(a.id, b.id)
        a.write('x', b'1')
        with self.assertRaises(FileExistsError):
            a.write('x', b'2')
        os.mkdir(a.final)
        with self.assertRaises(ct.Stop):
            a.finish()

    def test_a_change_outside_is_named_and_a_preview_changes_nothing(self):
        folder, r = self.trial(clean=False)
        self.assertEqual((r['cache']['before'], r['cache']['after']), (4, 4))
        self.assertNotIn('history.json', os.listdir(folder))
        self.put('break', '')
        _, r = self.trial()
        self.assertEqual((r['outsideUnchanged'], r['outside']['gone']), (False, ['.npm/_logs/old.log']))

    def test_pressure_and_a_linked_cache_stop_it(self):
        with self.assertRaises(ct.Stop):
            self.trial(pressure=lambda: 2)
        self.assertFalse(os.path.exists(self.root))
        os.rename(self.home + '/.npm/_cacache', self.home + '/moved')
        os.symlink(self.home + '/moved', self.home + '/.npm/_cacache')
        with self.assertRaises(ct.Stop):
            self.trial()
        self.assertEqual(len(os.listdir(self.home + '/moved')), 3)


if __name__ == '__main__':
    unittest.main()
