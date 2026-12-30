"""Exercise a real scan owner and recover from a single exported file."""
import json
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
from contextlib import closing
from pathlib import Path

container, directory = sys.argv[1:]
root = Path(directory)
base = ['docker', 'exec', '-w', '/fixture', container]
binary = '/tmp/auditor'
alpha, beta = 'PrivateAlpha', 'PrivateBeta'
independent, assisted = 'independent', 'ai-assisted'
days = [f'2021-01-{i:02}' for i in range(1, 6)] + [f'2026-02-{i:02}' for i in range(1, 26)]
config = dict(ledger='/fixture/live.db', emails=['sentinel@mail.invalid'], sources=[
    dict(id=alpha, paths=['HiddenA'], default=assisted),
    dict(id=beta, paths=['HiddenB'], default=assisted)])
private = ['SentinelAuthor', 'sentinel@mail.invalid', 'SentinelMessage', 'SentinelSource',
           'SentinelPath', 'HiddenA', 'HiddenB', '/fixture']


def configure():
    (root/'auditor.json').write_text(json.dumps(config))


def run(*args, failure=None, cwd='/fixture'):
    result = subprocess.run(['docker', 'exec', '-w', cwd, container, *args], capture_output=True, text=True, timeout=60)
    log = result.stdout + result.stderr
    if failure:
        assert result.returncode and re.search(failure, log, re.I), (args, log)
    else:
        assert result.returncode == 0, (args, log)
    return result.stdout


def history(repo, dates):
    tokens = run('bash', '/work/tests/archive/history.sh', repo, *dates).splitlines()
    assert len(tokens) == len(set(tokens)) == len(dates)
    return tokens


def contested_scan():
    # Pause before the second diff, while the first transaction is durable.
    tools = root/'tools'
    tools.mkdir()
    wrapper = tools/'git'
    wrapper.write_text('''#!/bin/bash
for arg in "$@"; do
  if [[ $arg == diff-tree ]]; then
    echo diff >> /fixture/diffs
    if [[ $(wc -l </fixture/diffs) == 2 ]]; then
      touch /fixture/paused
      while [[ ! -e /fixture/release ]]; do sleep .05; done
    fi
  fi
done
exec /usr/bin/git "$@"
''')
    wrapper.chmod(0o755)
    with subprocess.Popen(base + ['bash', '-c', 'PATH=/fixture/tools:$PATH exec /tmp/auditor scan']) as owner:
        try:
            for _ in range(400):
                if (root/'paused').exists():
                    break
                assert owner.poll() is None
                time.sleep(.05)
            assert (root/'paused').exists()
            for command in ['scan', 'export']:
                run(binary, command, failure='busy|locked|in use|already running')
                assert owner.poll() is None
                assert not (root/'snapshot.sqlite').exists() and not (root/'summary.json').exists()
        finally:
            (root/'release').touch()
            assert owner.wait(timeout=60) == 0


def check_database(path, rows, missing=False):
    for secret in private:
        assert secret.lower().encode() not in path.read_bytes().lower(), secret
    with closing(sqlite3.connect(f'file:{path}?mode=ro', uri=True)) as db:
        assert list(db.execute('pragma integrity_check')) == [('ok',)]
        assert not list(db.execute('pragma foreign_key_check'))

        def compare(table, expected):
            actual = sorted(db.execute('select * from ' + table))
            assert actual == sorted(expected), (table, actual)

        compare('sources', [(alpha, 'incomplete' if missing else 'complete'), (beta, 'complete')])
        compare('commits', [row[:3] for row in rows])
        compare('language_counts', [(s, t, 'Python', a, d) for s, t, _, a, d, _ in rows])
        compare('declarations', [(s, t, mode) for s, t, _, _, _, mode in rows])


def check_export(rows, resumed=False, missing=False):
    output = Path(tempfile.mkdtemp(dir=root))
    run(binary, 'export', '--config', '/fixture/auditor.json', cwd=f'/fixture/{output.name}')
    snapshot = output/'snapshot.sqlite'
    summary = output/'summary.json'
    assert snapshot.is_file() and summary.is_file()
    check_database(snapshot, rows, missing)
    data = json.loads(summary.read_text(encoding='utf-8'))
    decoded = json.dumps(data, ensure_ascii=False).lower()
    for secret in private + [alpha, beta, Path(config['ledger']).name] + [r[1] for r in rows]:
        assert secret.lower() not in decoded, secret
    assert data['coverage']['incompleteSources'] == int(missing)
    # Literal expectations independent of database contents and report calculations.
    yearly = [dict(year=y, activeDays=n) for y, n in enumerate([5, 0, 0, 0, 0, 25], 2021)]
    span = dict(first='2021-01-01', last='2026-02-25')
    full = dict(activeDays=30, span=span, average=dict(numerator=5, denominator=1),
                yearly=yearly, additions=29, deletions=4)
    overall = dict(full, additions=30)
    if resumed:
        overall.update(activeDays=31, additions=31, average=dict(numerator=31, denominator=6),
                       yearly=yearly[:-1] + [dict(year=2026, activeDays=26)],
                       span=dict(first='2021-01-01', last='2026-02-26'))
        full = dict(overall, additions=30)
    single = dict(activeDays=1, span=dict(first='2021-01-05', last='2021-01-05'),
                  yearly=[dict(year=2021, activeDays=1)], average=dict(numerator=1, denominator=1),
                  additions=1, deletions=0)
    empty = dict(activeDays=0, span=None, average=None, yearly=[], additions=0, deletions=0)
    expected = {'language': 'Python', 'overall': overall, independent: full,
                assisted: single, 'unassigned': empty}
    assert data['languages'] == [expected], data
    return snapshot


configure()
tokens = history('HiddenA', days)
history('HiddenB', [])
initial = [(alpha, token, day, 0 if i == 4 else 1, 4 if i == 4 else 0, assisted)
           for i, (token, day) in enumerate(zip(tokens, days))]
contested_scan()
check_database(root/'live.db', initial)
shutil.rmtree(root/'HiddenA')
other = history('HiddenB', ['2021-01-05'])
config['sources'][0]['ranges'] = [{'from': days[0], 'to': '2026-02-26', 'mode': independent}]
configure()
run(binary, 'scan', failure='source unavailable|missing source|source.*missing')
rows = [(*row[:-1], independent) for row in initial]
rows.append((beta, other[0], '2021-01-05', 1, 0, assisted))
check_database(root/'live.db', rows, missing=True)
shutil.rmtree(root/'HiddenB')
check_export(rows, missing=True)

# Resume the incomplete scan and repeat unchanged before taking the backup.
assert history('HiddenA', days) == tokens
assert history('HiddenB', ['2021-01-05']) == other
for _ in range(2):
    run(binary, 'scan')
    check_database(root/'live.db', rows)
backup = check_export(rows)
shutil.rmtree(root/'HiddenA')
shutil.rmtree(root/'HiddenB')

# Simulate loss of the live installation, including every SQLite sidecar.
for path in root.glob('live.db*'):
    path.unlink()
fresh = root/'fresh'
fresh.mkdir()
restored = fresh/'recovered.db'
shutil.copyfile(backup, restored)
assert list(fresh.iterdir()) == [restored]
assert restored.read_bytes() == backup.read_bytes()
check_database(restored, rows)
config['ledger'] = '/fixture/fresh/recovered.db'
configure()
check_export(rows)
assert history('HiddenA', days) == tokens
assert history('HiddenB', ['2021-01-05']) == other
run(binary, 'scan')
check_database(restored, rows)
check_export(rows)
new, = history('HiddenA', ['2026-02-26'])
rows.append((alpha, new, '2026-02-26', 1, 0, independent))
for _ in range(2):
    run(binary, 'scan')
    check_database(restored, rows)
    check_export(rows, resumed=True)
