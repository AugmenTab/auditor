"""Reports count a commit once when several sources contain it."""
import json
import shutil
import sqlite3
from contextlib import closing
from evidence import (assisted, binary, claude, commit, configure, dump, git, independent, init, me, measured,
                      query, root, run, scan, scan_twice, summary, trailer)

settings = dict(emails=[me[1]], fallbackMode=independent, aiServices=[dict(service='Helper', emails=[claude])])


def reports():
    return [summary(v) for v in '123']


def totals(data):
    row, = data['languages']
    return {mode: measured(row[mode]) for mode in ['overall', independent, assisted]}


def restored(name, expected):
    """The same report from the snapshot alone, with no record changed."""
    before = dump(name)
    shutil.copyfile(root/'snapshot.sqlite', root/f'restored-{name}')
    configure(f'restored-{name}', [], **settings)
    assert reports() == expected and dump(f'restored-{name}') == before


# The fork holds the three original commits and one of its own.
init('base')
commit('base', b'marker one', day='2024-01-01')
commit('base', trailer(('Claude Opus 5.6', claude)), day='2024-01-02')
commit('base', b'marker three', day='2024-01-03', name='other.py')
shutil.copytree(root/'base', root/'fork')
commit('fork', b'marker four', day='2024-02-01')

configure('alone.db', [('only', ['fork'], {})], **settings)
scan_twice('alone.db')
alone = reports()
assert totals(alone[0]) == {'overall': (4, 4, 0), independent: (3, 3, 0), assisted: (1, 1, 0)}

for name, sources in [('first.db', [('a', ['base'], {}), ('b', ['fork'], {})]), ('last.db', [('a', ['fork'], {}), ('b', ['base'], {})])]:
    configure(name, sources, **settings)
    scan_twice(name)
    assert reports() == alone
    # The ledger itself still has every copy.
    assert sorted(n for _, n in query(name, 'select source, count(*) from commits group by source')) == [3, 4]
    restored(name, alone)

# One copy speaks for the commit, so its modes are never mixed or added up.
for name, base, fork, expected, services in [
    ('conflict-a.db', 'a', 'b', {independent: (3, 3, 0), assisted: (1, 1, 0)}, [None]),
    ('conflict-b.db', 'b', 'a', {independent: (0, 0, 0), assisted: (4, 4, 0)}, ['Helper', None]),
]:
    configure(name, [(base, ['base'], dict(default=independent)), (fork, ['fork'], dict(default=assisted))], **settings)
    scan_twice(name)
    data = reports()
    assert totals(data[0]) == dict(expected, overall=(4, 4, 0))
    assert [s['service'] for s in data[2]['assistance']['services']] == services
    assert data[1]['provenance'] == alone[1]['provenance']

# An older rule set may have left one copy unresolved. The copy with activity
# must supply everything, whichever ID sorts first.
shutil.copytree(root/'base', root/'twin')
configure('newer.db', [('only', ['twin'], {})], **settings)
scan_twice('newer.db')
newer = reports()
assert totals(newer[0]) == {'overall': (3, 3, 0), independent: (2, 2, 0), assisted: (1, 1, 0)}
for name, old, new in [('mixed-a.db', 'a', 'z'), ('mixed-z.db', 'z', 'a')]:
    configure(name, [(old, ['base'], {}), (new, ['twin'], {})], **settings)
    scan()
    with closing(sqlite3.connect(root/name)) as db, db:
        db.execute('delete from language_counts where source=?', [old])
        db.execute("update classifications set language='', method='unclassified' where source=?", [old])
        db.execute("update classification_runs set rule='earlier-fixture' where source=?", [old])
    scan_twice(name)
    assert reports() == newer
    restored(name, newer)

# With activity in both copies, a service comes only from the chosen one.
for name, first, second, service in [('service-a.db', 'a', 'z', 'Helper'), ('service-z.db', 'z', 'a', 'Partner')]:
    partner = dict(settings, aiServices=[dict(service='Partner', emails=[claude])])
    configure(name, [(first, ['base'], {})], **settings)
    scan()
    configure(name, [(first, ['base'], {}), (second, ['twin'], {})], **partner)
    scan_twice(name)
    assert query(name, 'select source, service from service_credits') == sorted([(first, 'Helper'), (second, 'Partner')])
    data = reports()
    assert totals(data[0]) == totals(newer[0])
    assert [s['service'] for s in data[2]['assistance']['services']] == [service]
    restored(name, data)

# A rewritten commit has a new ID. Auditor does not guess that it is the same work.
shutil.copytree(root/'base', root/'rewritten')
git('rewritten', '-c', 'user.name=Other', '-c', 'user.email=other@example.test', 'commit', '-q', '--amend', '--cleanup=verbatim', '-m', 'marker rewritten')
configure('rewritten.db', [('a', ['base'], {}), ('b', ['rewritten'], {})], **settings)
scan_twice('rewritten.db')
assert totals(reports()[0])['overall'] == (3, 4, 0)
print('Shared commit checks passed')
