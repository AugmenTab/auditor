"""Finish a source, lose its clone, and keep scanning the others."""
import re
import shutil
import sqlite3
import subprocess
from contextlib import closing
from pathlib import Path

import evidence
from evidence import (absent, assisted, binary, claude, commit, configure, dump, evidence_tables, git, independent, init,
                      me, modes, other, query, root, run, summary, trailer, unprivileged)

evidence.private[:] = ['developer', 'example.test', 'marker', '/fixture', 'secret']
confirmed, already = 'Final scan complete. Source finished.', 'Source already finished. Its repository was not read.'
unfinished = 'Final scan incomplete. This run did not finish the source.'
tools = root/'tools'
tools.mkdir()
(tools/'git').write_text('''#!/bin/bash
printf '%s\\n' "$*" >> /fixture/calls
if [[ " $* " == *" diff-tree "* && -e /fixture/kill ]]; then
  echo diff >> /fixture/kill
  if [[ $(wc -l < /fixture/kill) == 2 ]]; then kill -KILL $PPID; fi
fi
exec /usr/bin/git "$@"
''')
(tools/'git').chmod(0o755)
environment = dict(PATH='/fixture/tools:/usr/bin:/bin')


def auditor(*args, failure=None):
    (root/'calls').write_text('')
    output = run(binary, *args, failure=failure, env=environment)
    return output, (root/'calls').read_text()


def scan(failure=None):
    return auditor('scan', failure=failure)


def finish(source, failure=None):
    return auditor('scan', '--finish', source, failure=failure)


def finished(ledger):
    return [source for source, in query(ledger, 'select source from finished_sources')]


def statuses(ledger):
    return dict(query(ledger, 'select * from sources'))


def rows(ledger, source):
    return {t: [row for row in dump(ledger)[t] if row[0] == source] for t in evidence_tables}


def sql(ledger, statement):
    with closing(sqlite3.connect(root/ledger)) as db:
        db.executescript(statement)


def setup(ledger, sources, **settings):
    configure(ledger, sources, **{**dict(emails=[me[1]], aiCoAuthorEmails=[claude]), **settings})


# The documented read-only check, exactly as written for a restored backup.
guide = Path('/work/docs/Archival-Acceptance.md').read_text()
check, = [b for b in re.findall(r'```sh\n(.*?)```', guide, re.S) if 'finished_sources' in b]


def documented(ledger, source, failure=None):
    """The one row the user reads: status, finished, commits, latest date, lines."""
    script = check.replace('/path/to/restored/recovered.db', str(root/ledger)).replace('SOURCE_ID', source)
    return run('bash', '-euc', script, failure=failure)


# Three sources. The job ends, one repository stays active and one gets lost.
for repo in ['secret-job', 'active', 'lost']:
    init(repo)
job = [commit('secret-job', b'marker'), commit('secret-job', trailer(('Claude', claude)))]
active = [commit('active', b'marker', name='active.hs')]
commit('lost', b'marker', name='lost.rb')
everything = [('job', ['secret-job'], {}), ('active', ['active'], {}), ('lost', ['lost'], {})]

# Unknown IDs are rejected before any ledger exists or migrates.
setup('live.db', everything)
for unknown in ['jobs', '', 'JOB', 'secret-job']:
    finish(unknown, failure='Unknown source ID')
    assert not (root/'live.db').exists()
run(binary, 'scan', '--finish', failure='finish', env=environment)
run(binary, 'export', '--finish', 'job', failure='finish', env=environment)

scan()
assert statuses('live.db') == dict(job='complete', active='complete', lost='complete') and not finished('live.db')
summary('1')
shutil.copyfile(root/'snapshot.sqlite', root/'before.sqlite')

# An earlier success is not enough. The final scan reads the branch again.
job.append(commit('secret-job', b'marker', day='2024-03-03'))
late = commit('active', b'marker', day='2024-03-04', name='active.hs')
output, calls = finish('job')
assert confirmed in output and 'Upstream was not checked' in output and 'cannot restore code' in output
assert 'safe to delete' not in output
assert '/secret-job/' in calls and '/active/' not in calls and '/lost/' not in calls
assert finished('live.db') == ['job']
assert {t for s, t, _ in query('live.db', 'select * from commits') if s == 'job'} == set(job)
assert late not in {t for _, t, _ in query('live.db', 'select * from commits')}
final = rows('live.db', 'job')
before = summary('3')
shutil.copyfile(root/'snapshot.sqlite', root/'after.sqlite')

# Only the later backup proves the final state and the final activity.
for name in ['before', 'after']:
    (root/f'restored-{name}').mkdir()
    shutil.copyfile(root/f'{name}.sqlite', root/f'restored-{name}/recovered.db')
untouched = (root/'restored-after/recovered.db').read_bytes()
assert documented('restored-after/recovered.db', 'job') == documented('live.db', 'job') == 'complete|1|3|2024-03-03|3|0'
assert documented('restored-before/recovered.db', 'job') == 'complete|0|2|2024-01-01|2|0'
assert documented('restored-after/recovered.db', 'lost') == 'complete|0|1|2024-01-01|1|0'
assert (root/'restored-after/recovered.db').read_bytes() == untouched
assert list((root/'restored-after').iterdir()) == [root/'restored-after/recovered.db']
with closing(sqlite3.connect(root/'plain.db')) as db:
    for n in range(1, 5):
        db.executescript(Path(f'/work/tests/ledger-v{n}.sql').read_text())
documented('plain.db', 'job', failure='no such table')

# Lose the job and one other clone. The active source still advances.
restored = 'restored-after/recovered.db'
shutil.rmtree(root/'secret-job')
(root/'lost').rename(root/'parked')
setup(restored, everything)
for attempt in range(2):
    _, calls = scan('Source unavailable')
    assert 'secret-job' not in calls and '/active/' in calls
    assert statuses(restored) == dict(job='complete', active='complete', lost='incomplete')
    assert finished(restored) == ['job'] and rows(restored, 'job') == final
    assert {t for s, t, _ in query(restored, 'select * from commits') if s == 'active'} == {*active, late}
report = summary('3')
assert report['coverage']['incompleteSources'] == 1
assert [r for r in report['languages'] if r['language'] == 'Python'] == [r for r in before['languages'] if r['language'] == 'Python']
assert report['assistance'] == before['assistance']
assert 'finish' not in (root/'summary.json').read_text().lower()
(root/'parked').rename(root/'lost')
output, _ = scan()
assert 'Finished sources kept without reading repositories: 1' in output
assert summary('1')['coverage']['incompleteSources'] == 0

# The policy still applies to a finished source, through either command.
effective = {token: mode for token, (_, mode) in modes(restored).items() if token in job}
assert effective == {job[0]: None, job[1]: assisted, job[2]: None}
setup(restored, [('job', ['secret-job'], dict(default=assisted)), *everything[1:]])
_, calls = scan()
assert 'secret-job' not in calls
assert {mode for token, (_, mode) in modes(restored).items() if token in job} == {assisted}
setup(restored, [('job', ['secret-job'], dict(default=independent)), *everything[1:]])
output, calls = finish('job')
assert already in output and not calls
assert {mode for token, (_, mode) in modes(restored).items() if token in job} == {independent}
setup(restored, everything)
scan()
assert rows(restored, 'job') == final

# A repository that reappears with new work stays out. So does a changed branch.
init('secret-job')
commit('secret-job', b'marker', day='2025-05-05')
setup(restored, [('job', ['secret-job'], dict(branch='other')), *everything[1:]])
for command in [scan, lambda: finish('job')]:
    _, calls = command()
    assert 'secret-job' not in calls and rows(restored, 'job') == final and finished(restored) == ['job']
# An omitted source keeps its records and state, active or finished.
setup(restored, everything[1:2])
scan()
assert rows(restored, 'job') == final and finished(restored) == ['job']
assert statuses(restored) == dict(job='complete', active='complete', lost='complete')
finish('job', failure='Unknown source ID')
# Without a finish, a vanished clone is a failure, never a retirement.
(root/'lost').rename(root/'parked')
setup(restored, everything)
scan('Source unavailable')
finish('lost', failure=unfinished)
assert finished(restored) == ['job'] and statuses(restored)['lost'] == 'incomplete'
(root/'parked').rename(root/'lost')
finish('lost')
assert finished(restored) == ['job', 'lost']

# A finish may be the first scan, and may find nothing of yours.
init('foreign')
commit('foreign', b'marker', author=other)
setup('first.db', [('work', ['foreign'], {}), ('rest', ['active'], {})])
output, calls = finish('work')
assert confirmed in output and '/foreign/' in calls and '/active/' not in calls
assert statuses('first.db') == dict(work='complete') and finished('first.db') == ['work']
assert not query('first.db', 'select * from commits')
assert summary('1')['languages'] == []
assert documented('first.db', 'work') == 'complete|1|0||0|0'

# Every failure leaves the source unfinished with its progress. A repaired
# retry matches an uninterrupted reference.
init('repair')
plain, matched = commit('repair', b'marker'), commit('repair', trailer(('Claude', claude)))
repair = [('work', ['repair'], {})]
setup('reference.db', repair)
finish('work')
reference = rows('reference.db', 'work')
blob = git('repair', 'rev-parse', 'HEAD:code.py')


def loose(oid):
    return root/'repair/.git/objects'/oid[:2]/oid[2:]


def refused(ledger, failure, progress):
    finish('work', failure=failure)
    assert statuses(ledger) == dict(work='incomplete') and not finished(ledger)
    assert set(modes(ledger)) == set(progress)
    assert summary('1')['coverage']['incompleteSources'] == 1


def repaired(ledger):
    output, _ = finish('work')
    assert confirmed in output
    assert rows(ledger, 'work') == reference and finished(ledger) == ['work']
    output, calls = finish('work')
    assert already in output and not calls and rows(ledger, 'work') == reference


for label, oid in [('blob', blob), ('commit', plain)]:
    setup(f'{label}.db', repair)
    loose(oid).rename(root/'saved')
    # Without its parent, the later commit has no diff to record either.
    refused(f'{label}.db', unfinished, {plain} if label == 'blob' else set())
    if label == 'blob':
        absent('blob.db', matched)
    (root/'saved').rename(loose(oid))
    repaired(f'{label}.db')

setup('branch.db', [('work', ['repair'], dict(branch='absent'))])
refused('branch.db', 'Selected branch missing', [])
setup('branch.db', repair)
repaired('branch.db')

run('git', 'clone', '-q', '--depth=1', f'file://{root}/repair', 'shallow')
setup('shallow.db', [('work', ['shallow'], {})])
finish('work', failure='Shallow history')
assert statuses('shallow.db') == dict(work='incomplete') and not finished('shallow.db')
git('shallow', 'fetch', '-q', '--unshallow')
finish('work')
assert finished('shallow.db') == ['work'] and set(modes('shallow.db')) == {plain, matched}

# Git silently shows an older packed value when it cannot read the newer ref.
# Finishing there would skip the newer commit for good.
run('git', 'clone', '-q', str(root/'repair'), 'hidden')
git('hidden', 'update-ref', 'refs/remotes/origin/main', plain)
git('hidden', 'pack-refs', '--all')
git('hidden', 'update-ref', 'refs/remotes/origin/main', matched)
setup('hidden.db', [('work', ['hidden'], {})])
folder = root/'hidden/.git/refs/remotes/origin'
folder.chmod(0)
listed = run(*unprivileged, 'git', '-C', 'hidden', 'for-each-ref', '--format=%(objectname)', 'refs/remotes/origin/main')
assert listed == plain
run(*unprivileged, binary, 'scan', '--finish', 'work', failure='unreadable')
assert statuses('hidden.db') == dict(work='incomplete') and not finished('hidden.db') and not modes('hidden.db')
folder.chmod(0o755)
repaired('hidden.db')

# A write fails for a commit, for its final mode, or for the finished marker.
for label, table, condition, progress in [
        ('write', 'language_counts', f"when NEW.token='{matched}'", {plain}),
        ('final', 'finished_sources', '', {plain, matched})]:
    ledger = f'{label}.db'
    setup(ledger, [('work', ['gone'], {})])
    scan('Source unavailable')
    sql(ledger, f"create trigger reject before insert on {table} {condition} begin select raise(abort,'rejected'); end")
    setup(ledger, repair)
    refused(ledger, unfinished, progress)
    sql(ledger, 'drop trigger reject')
    repaired(ledger)
# An ordinary scan before the finish leaves a mode that the policy must clear.
setup('policy.db', [('work', ['repair'], dict(default=independent))])
scan()
sql('policy.db', "create trigger reject before delete on declarations begin select raise(abort,'rejected'); end")
setup('policy.db', repair)
refused('policy.db', unfinished, {plain, matched})
sql('policy.db', 'drop trigger reject')
repaired('policy.db')

# Kill the final scan at its second diff. An ordinary scan may resume it.
setup('killed.db', repair)
(root/'kill').write_text('')
killed = subprocess.run([binary, 'scan', '--finish', 'work'], cwd=root, env=environment, capture_output=True)
(root/'kill').unlink()
assert killed.returncode == -9
assert statuses('killed.db') == dict(work='incomplete') and not finished('killed.db') and len(modes('killed.db')) == 1
scan()
assert rows('killed.db', 'work') == reference and not finished('killed.db')
repaired('killed.db')

# An unreadable message is missing evidence, so it blocks the finish.
shutil.copytree(root/'repair', root/'undecodable')
raw = subprocess.run(['git', '-C', str(root/'undecodable'), 'cat-file', 'commit', 'HEAD'], check=True, capture_output=True).stdout
bad = git('undecodable', 'hash-object', '-w', '-t', 'commit', '--stdin', input=raw.replace(b'marker body', b'\xff'))
git('undecodable', 'update-ref', 'refs/heads/main', bad)
setup('undecodable.db', [('work', ['undecodable'], {})])
refused('undecodable.db', unfinished, {plain})
git('undecodable', 'update-ref', 'refs/heads/main', matched)
repaired('undecodable.db')

# Older ledgers stay active, whatever their status, and export in place.
for version in range(1, 5):
    for populated in [False, True]:
        ledger = f'legacy-{version}-{populated}.db'
        with closing(sqlite3.connect(root/ledger)) as db:
            for n in range(1, version + 1):
                db.executescript(Path(f'/work/tests/ledger-v{n}.sql').read_text())
            if populated:
                db.execute("insert into sources values ('work','complete'), ('removed','complete')")
                db.execute("insert into commits values ('work',?,'2024-01-01'), ('removed','old','2020-01-01')", (plain,))
                db.execute("insert into language_counts values ('work',?,'Python',1,0), ('removed','old','Python',5,5)", (plain,))
                if version == 4:
                    db.execute("insert into co_author_checks values ('removed','old',1)")
                    db.execute("insert into service_credits values ('removed','old','Codex','','')")
            # This name collides only once the newest table is created.
            db.execute('create index finished_sources on commits(day)')
            db.commit()
        original = (root/ledger).read_bytes()
        setup(ledger, repair)
        report = summary('3')
        finish('typo', failure='Unknown source ID')
        scan('failed')
        finish('work', failure='failed')
        assert (root/ledger).read_bytes() == original, 'a failed migration must roll back every step'
        sql(ledger, 'drop index finished_sources')
        old = {t: query(ledger, 'select * from ' + t) for t in ['commits', 'language_counts']}
        scan()
        assert query(ledger, 'pragma user_version') == [(5,)] and not finished(ledger)
        assert query(ledger, 'select count(*) from commits') == [(3 if populated else 2,)]
        for table in old:
            assert set(old[table]) <= set(query(ledger, 'select * from ' + table))
        assert query(ledger, 'select count(*) from service_credits') == [(1 if populated and version == 4 else 0,)]
        finish('work')
        assert finished(ledger) == ['work']
        assert report['coverage'] == summary('3')['coverage']
print('Finish checks passed')
