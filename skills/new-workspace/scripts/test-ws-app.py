#!/usr/bin/env python3
"""Exercise the public router with a temporary Git remote and mocked app/core."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROUTER = Path(__file__).resolve().with_name("ws-route.sh")

APP = r'''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
p = Path(os.environ['STATE'])
state = json.loads(p.read_text())
a = sys.argv[1:]
if a == ['ls']:
    print(json.dumps({'spaces': state['spaces']}))
    sys.exit()
assert a[0] == 'do'
args = {k.removeprefix('--'): v for k, v in zip(a[2::2], a[3::2])}
if a[1] == 'space.new':
    assert args['machine'] == ''
    space = {'id': 'sp1234abcd', 'name': args['name'], 'machine': None,
             'tabs': [{'terminals': [{'terminal': 't-new'}]}]}
    state['spaces'].append(space)
    state['cwd']['t-new'] = args['folder']
    result = {'space': 'sp1234abcd', 'tab': 'tb-new', 'terminal': 't-new'}
elif a[1] == 'space.rename':
    next(s for s in state['spaces'] if s['id'] == args['id'])['name'] = args['name']
    result = {}
elif a[1] == 'space.close':
    assert args['confirmed'] == 'true'
    state['spaces'] = [s for s in state['spaces'] if s['id'] != args['id']]
    result = {}
else:
    raise AssertionError(a)
p.write_text(json.dumps(state))
print(json.dumps(result))
'''
CORE = r'''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
assert sys.argv[1] == 'get'
t = sys.argv[2]
s = json.loads(Path(os.environ['STATE']).read_text())
print(json.dumps({'cwd': s['cwd'][t], 'labels': {'herdr.space': 'sp-caller'}}))
'''

class WorkspaceTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        base = Path(self.tmp.name)
        self.repo = base / 'repo'
        self.remote = base / 'remote.git'
        self.state = base / 'state.json'
        bin_dir = base / 'bin'
        bin_dir.mkdir()
        for name, source in [('herdr-app', APP), ('hc', CORE), ('fnm', '#!/bin/sh\nexit 0\n')]:
            p = bin_dir / name
            p.write_text(source)
            p.chmod(0o755)
        self.env = {**os.environ, 'PATH': f"{bin_dir}:{os.environ['PATH']}",
                    'HC_TERMINAL_ID': 't-caller', 'WS_REPO': str(self.repo),
                    'STATE': str(self.state), 'GIT_AUTHOR_NAME': 'Test',
                    'GIT_AUTHOR_EMAIL': 'test@example.test', 'GIT_COMMITTER_NAME': 'Test',
                    'GIT_COMMITTER_EMAIL': 'test@example.test'}
        self.env.pop('HERDR_ENV', None)
        self.git(base, 'init', '--bare', str(self.remote))
        self.git(base, 'init', '-b', 'develop', str(self.repo))
        (self.repo / 'file').write_text('initial\n')
        self.git(self.repo, 'add', 'file')
        self.git(self.repo, 'commit', '-m', 'initial')
        self.git(self.repo, 'remote', 'add', 'origin', str(self.remote))
        self.git(self.repo, 'push', 'origin', 'develop:feature')
        self.state.write_text(json.dumps({'cwd': {'t-caller': str(self.repo)}, 'spaces': [
            {'id': 'sp-caller', 'name': 'repo', 'machine': None,
             'tabs': [{'terminals': [{'terminal': 't-caller'}]}]}]}))

    def git(self, cwd, *args):
        return subprocess.run(['git', *args], cwd=cwd, env=self.env, check=True,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True).stdout.strip()

    def route(self, *args):
        return subprocess.run([str(ROUTER), *args], cwd=self.repo, env=self.env,
                              text=True, capture_output=True)

    def test_create_then_close_with_dirty_confirmation(self):
        created = self.route('create', 'feature', 'feature-tree')
        self.assertEqual(created.returncode, 0, created.stderr)
        tree = self.repo.parent / 'feature-tree'
        self.assertEqual(self.git(tree, 'rev-parse', 'HEAD'), self.git(self.repo, 'rev-parse', 'origin/feature'))
        self.assertIn('workspace=1234\n', created.stdout)
        self.assertEqual(json.loads(self.state.read_text())['spaces'][1]['name'], '1234 · feature-tree')
        (tree / 'file').write_text('changed\n')
        refused = self.route('close', '1234')
        self.assertEqual(refused.returncode, 3, refused.stderr)
        self.assertIn('NEEDS CONFIRMATION', refused.stdout)
        self.assertTrue(tree.exists())
        closed = self.route('close', 'feature-tree', '--confirm')
        self.assertEqual(closed.returncode, 0, closed.stderr)
        self.assertFalse(tree.exists())
        self.assertEqual(len(json.loads(self.state.read_text())['spaces']), 1)
        self.assertTrue(self.git(self.repo, 'ls-remote', '--heads', 'origin', 'feature'))
        branches = self.git(self.repo, 'branch', '--list', 'feature')
        self.assertEqual(branches, '')

    def test_routes_nested_tui_to_original_script(self):
        herdr = Path(self.env['PATH'].split(':')[0]) / 'herdr'
        herdr.write_text('#!/bin/sh\nprintf \'%s\\n\' \'{"result":{"workspaces":[]}}\'\n')
        herdr.chmod(0o755)
        self.env['HERDR_ENV'] = '1'
        result = self.route('close', 'missing')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no workspace matches 'missing'", result.stderr)

    def test_refuses_own_space_and_other_space_using_checkout(self):
        self.assertNotEqual(self.route('close', 'sp-caller').returncode, 0)
        created = self.route('create', 'feature', 'feature-tree')
        self.assertEqual(created.returncode, 0, created.stderr)
        state = json.loads(self.state.read_text())
        state['spaces'].append({'id': 'sp-other', 'name': 'other', 'machine': None,
                                'tabs': [{'terminals': [{'terminal': 't-other'}]}]})
        state['cwd']['t-other'] = str(self.repo.parent / 'feature-tree')
        self.state.write_text(json.dumps(state))
        refused = self.route('close', 'sp1234abcd')
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn('another space uses', refused.stderr)
        self.assertTrue((self.repo.parent / 'feature-tree').exists())

if __name__ == '__main__':
    unittest.main()
