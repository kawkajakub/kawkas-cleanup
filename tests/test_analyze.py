"""Tests for analyze.py (userProfile) and make_icon.py (usage). Run: python tests/test_analyze.py"""
import json
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
ANALYZE = os.path.join(ROOT, 'skills', 'windows-disk-cleanup', 'scripts', 'analyze.py')
ICON = os.path.join(ROOT, 'make_icon.py')


def report(user_profile):
    r = {
        'system': {'os': 'Windows 11'},
        'drives': [],
        'dirs': [
            {'p': r'C:\Users\Alice', 'mb': 5000},
            {'p': r'C:\Users\Alice\Videos', 'mb': 400},
            {'p': r'C:\Users\Bob', 'mb': 6000},
            {'p': r'C:\Users\Bob\Downloads', 'mb': 500},
        ],
    }
    if user_profile is not None:
        r['system']['userProfile'] = user_profile
    return r


def run_analyze(rep):
    with tempfile.TemporaryDirectory() as td:
        path = os.path.join(td, 'report.json')
        with open(path, 'w', encoding='utf-8-sig') as f:
            json.dump(rep, f)
        p = subprocess.run([sys.executable, ANALYZE, path], capture_output=True, text=True, encoding='utf-8')
    assert p.returncode == 0, p.stderr
    return p.stdout


# (a) userProfile given: Bob, not Alice
out = run_analyze(report('C:\\Users\\Bob\\'))
assert '## C:\\Users\\Bob\n' in out, out
assert '## C:\\Users\\Alice\n' not in out, out
assert 'Downloads' in out

# (b) no userProfile: old behaviour (first user, Alice)
out = run_analyze(report(None))
assert '## C:\\Users\\Alice\n' in out, out
assert '## C:\\Users\\Bob\n' not in out, out

# (c) make_icon.py without arguments
p = subprocess.run([sys.executable, ICON], capture_output=True, text=True, encoding='utf-8')
assert p.returncode == 1, p.returncode
assert 'Usage' in p.stdout, p.stdout
assert 'Traceback' not in p.stderr + p.stdout, p.stderr

print('OK: all tests passed')
