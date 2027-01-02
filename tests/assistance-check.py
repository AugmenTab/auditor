"""Trace AI co-author evidence from real commits to records and exports."""
import re
import shutil
import sqlite3
import subprocess
from contextlib import closing
from pathlib import Path

from evidence import (absent, assisted, binary, claude, codex, commit, configure, dump, evidence_tables, git, independent,
                      init, list_addresses, listing, me, measured, modes, other, query, report, root, run, scan, scan_twice, trailer)

policy = dict(emails=[me[1]], aiCoAuthorEmails=[claude, codex], fallbackMode=independent)

# Expected evidence for a qualifying commit, or None when it is excluded.
# The pair holds personal co-authorship disabled, then enabled.
ai, codex_ai = ('Claude', claude), ('Codex', codex)
cases = [
    (me, b'marker', 0, 0),
    (me, trailer(ai), 1, 1),
    (me, trailer(codex_ai), 1, 1),
    (me, trailer(ai, ai, codex_ai), 1, 1),
    (me, trailer(me, ai), 1, 1),
    (me, trailer(('Unrelated Name', claude)), 1, 1),
    (me, f'marker {claude} wrote Co-authored-by: Claude <{claude}>\n'.encode(), 0, 0),
    (me, f'Co-authored-by: Claude <{claude}>\n'.encode(), 0, 0),
    (me, trailer(ai) + b'\nmarker closing paragraph\n', 0, 0),
    (me, f'marker\n\nCo-authored-by: {claude}\n'.encode(), 0, 0),
    (me, f'marker\n\nReviewed-by: Claude <{claude}>\n'.encode(), 0, 0),
    (me, trailer(('Claude', 'x' + claude), ('Claude', claude + '.invalid'), ('Claude', 'Claude@example.test')), 0, 0),
    (me, trailer(('Claude', 'unrecognized@example.test')), 0, 0),
    (other, trailer(me, ai), None, 1),
    (other, trailer(codex_ai, me), None, 1),
    (other, trailer(me), None, 0),
    (other, trailer(ai), None, None),
    (other, trailer((me[0], claude)), None, None),
    (ai, b'marker', None, None),
    ((me[0], claude), b'marker', None, None),
    (ai, trailer(me), None, 0),
]
init('matrix')
# An agent committer is not co-authorship evidence.
tokens = [commit('matrix', message, author, committer=ai) for author, message, _, _ in cases]
git('matrix', 'branch', 'duplicate')
git('matrix', 'update-ref', 'refs/remotes/origin/main', 'HEAD~2')
shutil.copytree(root/'matrix', root/'alias')
for enabled, column in [(False, 2), (True, 3)]:
    for identities in [dict(emails=[me[1]]), dict(names=[me[0]])]:
        ledger = f'matrix-{enabled}-{list(identities)[0]}.db'
        configure(ledger, [('one', ['matrix', 'alias'], {})], **{**policy, 'emails': [], **identities}, coAuthors=enabled)
        expected = {t: (case[column], assisted if case[column] else independent)
                    for t, case in zip(tokens, cases) if case[column] is not None}
        assert scan_twice(ledger) == expected, (enabled, identities)
        assert sum(r[3] for r in query(ledger, 'select * from language_counts')) == len(expected)

# The documented address listing must run as written and find both agents.
listed = list_addresses('matrix')
lines = {line.split(None, 1)[1] for line in listed.splitlines() if ' ' in line.strip()}
assert {f'Co-authored-by: Claude <{claude}>', f'Co-authored-by: Codex <{codex}>', f'{me[0]} <{me[1]}>'} <= lines
# A missing parent must fail the listing, even when a remote could supply it.
shutil.copytree(root/'matrix', root/'partial')
git('partial', 'update-ref', 'refs/remotes/origin/main', 'HEAD')
missing = tokens[0]
loose = root/'partial/.git/objects'/missing[:2]/missing[2:]
loose.unlink()
list_addresses('partial', failure='FAILED: discard this listing')
git('matrix', 'config', 'uploadpack.allowAnySHA1InWant', 'true')
for key, value in [('core.repositoryformatversion', '1'), ('extensions.partialClone', 'origin'),
                   ('remote.origin.url', '/fixture/matrix'), ('remote.origin.promisor', 'true')]:
    git('partial', 'config', key, value)
# Whether git log fetches a missing parent varies by version. Reading the object
# directly does fetch, so it shows that the documented guards are what stop it.
guards = "GIT_ALLOW_PROTOCOL='' GIT_NO_LAZY_FETCH=1"
assert guards in listing
read_missing = f'git -C /fixture/partial cat-file -p {missing}'
list_addresses('partial', failure='FAILED: discard this listing')
run('bash', '-c', f'{guards} {read_missing}', failure='fatal')
assert not loose.exists() and not list((root/'partial/.git/objects/pack').iterdir())
run('bash', '-c', read_missing)
assert list_addresses('partial') == listed

# Two commits share a UTC day and language, with one mode each.
init('personal')
init('course')
plain = commit('personal', b'marker')
matched = commit('personal', trailer(ai))
course = commit('course', b'marker', name='other.hs')
declared = ('assisted-course', ['course'], dict(default=assisted))


def personal(**declarations):
    return [declared, ('personal', ['personal'], declarations)]


whole = [{'from': '2024-01-01', 'to': '2024-01-01', 'mode': independent}]
configure('live.db', personal(ranges=whole), **policy)
assert scan_twice('live.db') == {plain: (0, independent), matched: (1, independent), course: (0, assisted)}
counts = query('live.db', 'select * from language_counts')
assert measured(report()['Python'][independent]) == (1, 2, 0)
run('mv', 'personal', 'course', '/tmp')


def check_modes(ledger, plain_mode, matched_mode):
    scan('source unavailable')
    assert modes(ledger) == {plain: (0, plain_mode), matched: (1, matched_mode), course: (0, assisted)}
    assert query(ledger, 'select * from language_counts') == counts


# Offline edits reveal the signal and never overwrite it.
configure('live.db', personal(), **policy)
check_modes('live.db', independent, assisted)
for version in ['1', '2']:
    python = report(version)['Python']
    assert measured(python['overall']) == (1, 2, 0)
    assert measured(python[independent]) == measured(python[assisted]) == (1, 1, 0)
    assert measured(python['unassigned']) == (0, 0, 0)
configure('live.db', personal(default=independent), **policy)
check_modes('live.db', independent, independent)
configure('live.db', personal(), **{**policy, 'fallbackMode': assisted})
check_modes('live.db', assisted, assisted)
configure('live.db', personal(), emails=[me[1]])
check_modes('live.db', None, assisted)
assert measured(report()['Python']['unassigned']) == (1, 1, 0)

# The snapshot alone carries the signal to a fresh location.
(root/'fresh').mkdir()
shutil.copyfile(root/'snapshot.sqlite', root/'fresh/recovered.db')
configure('fresh/recovered.db', personal(ranges=whole), **policy)
check_modes('fresh/recovered.db', independent, independent)
configure('fresh/recovered.db', personal(), **policy)
check_modes('fresh/recovered.db', independent, assisted)
run('mv', '/tmp/personal', '/tmp/course', '.')
restored = dump('fresh/recovered.db')
scan_twice('fresh/recovered.db')
after = dump('fresh/recovered.db')
assert {t: after[t] for t in evidence_tables} == {t: restored[t] for t in evidence_tables}
assert after['sources'] == [('assisted-course', 'complete'), ('personal', 'complete')]


# Required content goes missing, then returns.
blob = git('personal', 'rev-parse', 'HEAD:code.py')
source = [('personal', ['personal'], {})]
complete = {plain: (0, independent), matched: (1, assisted)}
for label, oid in [('blob', blob), ('commit', matched)]:
    ledger = label + '.db'
    configure(ledger, source, **policy)
    path = root/'personal/.git/objects'/oid[:2]/oid[2:]
    path.rename(root/'saved')
    scan('incomplete')
    absent(ledger, matched)
    assert query(ledger, 'select status from sources') == [('incomplete',)]
    (root/'saved').rename(path)
    assert scan_twice(ledger) == complete

# A rejected evidence write rolls back the whole commit.
configure('rejected.db', [('personal', ['absent'], {})], **policy)
scan('incomplete')
with closing(sqlite3.connect(root/'rejected.db')) as db:
    db.execute("create trigger reject before insert on co_author_checks when NEW.matched begin select raise(abort,'marker'); end")
configure('rejected.db', source, **policy)
scan('incomplete')
absent('rejected.db', matched)
assert modes('rejected.db') == {plain: (0, independent)}
with closing(sqlite3.connect(root/'rejected.db')) as db:
    db.execute('drop trigger reject')
assert scan_twice('rejected.db') == complete

# Kill the scanner at its second diff. The first commit is already whole.
(root/'tools').mkdir()
wrapper = root/'tools/git'
wrapper.write_text('''#!/bin/bash
if [[ " $* " == *" diff-tree "* ]]; then
  echo diff >>/fixture/diffs
  if [[ $(wc -l </fixture/diffs) == 2 ]]; then kill -KILL $PPID; fi
fi
exec /usr/bin/git "$@"
''')
wrapper.chmod(0o755)
configure('killed.db', source, **policy)
killed = subprocess.run([binary, 'scan'], cwd=root, env=dict(PATH='/fixture/tools:/usr/bin:/bin'), capture_output=True)
assert killed.returncode == -9
partial = modes('killed.db')
assert len(partial) == 1 and partial.items() <= complete.items()
assert scan_twice('killed.db') == complete

def invalidate(repo):
    """Put an invalid byte in the tip's message. Git commit would re-encode it."""
    def raw(*args, **options):
        return subprocess.run(['git', '-C', str(root/repo), *args], check=True, capture_output=True, **options).stdout
    headers, message = raw('cat-file', 'commit', 'HEAD').split(b'\n\n', 1)
    oid = raw('hash-object', '-w', '-t', 'commit', '--stdin', input=headers + b'\n\n\xff' + message)
    git(repo, 'update-ref', 'HEAD', oid.decode().strip())
    return git(repo, 'rev-parse', 'HEAD')


# Invalid bytes are neither a match nor a negative result.
init('unreadable')
first = commit('unreadable', b'marker')
commit('unreadable', trailer(ai))
bad = invalidate('unreadable')
commit('unreadable', b'marker', author=other)
foreign = invalidate('unreadable')
good = commit('unreadable', trailer(ai))
source = [('personal', ['unreadable'], {})]
configure('unreadable.db', source, **policy)
for _ in range(2):
    scan('history incomplete')
    assert modes('unreadable.db') == {first: (0, independent), good: (1, assisted)}
    assert query('unreadable.db', 'select status from sources') == [('incomplete',)]
# A declaration settles the mode without settling the evidence.
configure('unreadable.db', [('personal', ['unreadable'], dict(default=assisted))], **policy)
scan('history incomplete')
absent('unreadable.db', bad)
absent('unreadable.db', foreign)
# Repairing the message locally creates the commit that is recorded once.
git('unreadable', 'reset', '-q', '--hard', bad)
git('unreadable', 'commit', '-q', '--amend', '--cleanup=verbatim', '-F', '-', input=trailer(ai),
    env=dict(PATH='/usr/bin:/bin', HOME='/fixture', GIT_COMMITTER_NAME=other[0], GIT_COMMITTER_EMAIL=other[1]))
repaired = git('unreadable', 'rev-parse', 'HEAD')
configure('unreadable.db', source, **policy)
assert scan_twice('unreadable.db') == {first: (0, independent), good: (1, assisted), repaired: (1, assisted)}

# Without addresses nothing is inspected, and a later list is not retroactive.
git('unreadable', 'reset', '-q', '--hard', good)
configure('unchecked.db', source, emails=[me[1]])
unchecked = {first: (None, None), bad: (None, None), good: (None, None)}
assert scan_twice('unchecked.db') == unchecked
configure('unchecked.db', source, **policy)
assert scan_twice('unchecked.db') == {t: (None, independent) for t in unchecked}

# Supported older ledgers export in place and migrate without new evidence.
for version in [1, 2, 3, 4]:
    for populated in [False, True]:
        ledger = f'legacy-{version}-{populated}.db'
        with closing(sqlite3.connect(root/ledger)) as db:
            for n in range(1, version + 1):
                db.executescript(Path(f'/work/tests/ledger-v{n}.sql').read_text())
            if populated:
                db.execute("insert into sources values ('personal','complete'), ('removed','complete')")
                for source_id, token, mode in [('personal', plain, None), ('personal', matched, assisted), ('removed', 'old', assisted)]:
                    db.execute("insert into commits values (?,?,'2024-01-01')", (source_id, token))
                    db.execute("insert into language_counts values (?,?,'Python',1,0)", (source_id, token))
                    if mode:
                        db.execute('insert into declarations values (?,?,?)', (source_id, token, mode))
                    if version >= 2:
                        db.execute("insert into classification_runs values (?,?,'earlier')", (source_id, token))
                        db.execute("insert into classifications values (?,?,'Python','extension',1,0)", (source_id, token))
                if version >= 3:
                    db.execute("insert into co_author_checks values ('personal',?,0), ('personal',?,1)", (plain, matched))
                db.commit()
        before = (root/ledger).read_bytes()
        tables = ['commits', 'language_counts'] + ['classification_runs', 'classifications'] * (version >= 2) + ['co_author_checks'] * (version >= 3)
        records = {t: query(ledger, 'select * from ' + t) for t in tables}
        configure(ledger, [('personal', ['personal'], {})] if populated else [], **policy)
        baseline = report()
        assert report('2') == report('3') == baseline
        assert (root/ledger).read_bytes() == before
        assert query('snapshot.sqlite', 'pragma user_version') == [(version,)]
        assert set(baseline) == ({'Python'} if populated else set())
        scan()
        assert query(ledger, 'pragma user_version') == [(5,)]
        assert query(ledger, 'select * from service_credits') == query(ledger, 'select * from finished_sources') == []
        if version < 3:
            assert query(ledger, 'select * from co_author_checks') == []
        assert {t: query(ledger, 'select * from ' + t) for t in tables} == records
        # Only policy and stored evidence apply. No trailer is read again.
        checks = {plain: (0, independent), matched: (1, assisted)} if version >= 3 else {plain: (None, independent), matched: (None, independent)}
        assert modes(ledger) == ({**checks, 'old': (None, assisted)} if populated else {})
        assert set(report()) == set(baseline)
