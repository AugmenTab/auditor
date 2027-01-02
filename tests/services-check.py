"""Trace AI services, models and versions, and malformed author addresses, from commits to reports."""
import json
import shutil
import sqlite3
import subprocess
from contextlib import closing
from datetime import date
from fractions import Fraction
from pathlib import Path

import evidence
from evidence import (absent, assisted, binary, commit, configure, dump, evidence_tables, git, independent, init,
                      list_addresses, listing, me, modes, other, query, root, run, scan, scan_twice, summary)

# Service labels are public. Addresses, private names and unrecognized text are not.
evidence.private[:] = ['developer', 'example.test', 'exa=mple', 'co-authored', 'assisted-by', 'marker',
                       'claude code', 'unfamiliar', '/fixture']
one, two, three, legacy = [f'{n}@example.test' for n in ['one', 'two', 'three', 'legacy']]
typo, invalid = 'dev.example.test', 'dev@exa=mple.test'
services = [dict(service='Claude', emails=[one, two], names=['Claude Code'], models=['Opus', 'Sonnet']),
            dict(service='Codex', emails=[three], models=['GPT', 'GPT-5']),
            dict(service='Copilot', names=['Copilot'])]
policy = dict(emails=[me[1]], authorAddressAliases=[typo, invalid], aiServices=services,
              aiCoAuthorEmails=[legacy, one], fallbackMode=independent)


def message(*lines):
    return '\n'.join(['marker subject', '', 'marker body', '', *lines, '']).encode()


def co(name, email):
    return f'Co-authored-by: {name} <{email}>'


def observed(ledger):
    """Each token's check and its service, model and version credits."""
    found = {token: (matched, set()) for token, (matched, _) in modes(ledger).items()}
    for _, token, *credit in query(ledger, 'select * from service_credits'):
        found[token][1].add(tuple(credit))
    return found


def expect(ledger, tokens, wanted):
    scan_twice(ledger)
    actual = observed(ledger)
    for token, want in zip(tokens, wanted):
        assert actual.pop(token, None) == want, (ledger, git('matrix', 'show', '-s', '--format=raw', token), want)
    assert not actual


none, unknown, plain_claude = (0, set()), (1, set()), (1, {('Claude', '', '')})
opus = (1, {('Claude', 'Opus', '5.6')})
# Trailers on my own commits, with the exact evidence each leaves.
credited = [
    ([co('Claude Opus 5.6', one)], opus),
    (['co-AUTHORED-by: Claude Opus 5.6 <two@example.test>'], opus),
    ([co('Opus 5.6', two)], opus),
    ([co('Claude Opus', one)], (1, {('Claude', 'Opus', '')})),
    (['Assisted-by: Opus 5.10 <one@example.test>'], (1, {('Claude', 'Opus', '5.10')})),
    ([co('Claude 3.5 Sonnet', one)], (1, {('Claude', 'Sonnet', '3.5')})),
    ([co('Claude Code Sonnet 4 (1M unfamiliar)', two)], (1, {('Claude', 'Sonnet', '4')})),
    ([co('GPT-5.1', three)], (1, {('Codex', 'GPT', '5.1')})),
    ([co('Codex GPT-5', three)], (1, {('Codex', 'GPT-5', '')})),
    (['Assisted-by: Claude Code'], plain_claude),
    (['ASSISTED-BY:   Copilot  '], (1, {('Copilot', '', '')})),
    (['Assisted-by: one@example.test'], plain_claude),
    (['Assisted-by: <one@example.test>'], plain_claude),
    (['assisted-by:<two@example.test>  '], plain_claude),
    (['Assisted-by: <legacy@example.test>'], unknown),
    # An address decides alone, whatever name accompanies it.
    ([co('Claude Opus 5.6', three)], (1, {('Codex', '', '')})),
    ([co(me[0], one)], plain_claude),
    # Unfamiliar or malformed detail never becomes a model or version.
    *[([co(name, one)], plain_claude) for name in [
        'Claude Opus 5.6 Unfamiliar', 'Claude Unfamiliar 5.6', 'Claude Opus Unfamiliar 5.6', 'Claude opus 5.6',
        'Claude 5.6', 'Claude Opus 5.6-unfamiliar', 'Claude Opus 20260101', 'Claude Opus 2026-01-01', 'Claude Opus 5..6', 'Claude Opus 10.0.0.1',
        'Claude Opus 5.6 (note) Unfamiliar', 'Claude Opus Sonnet 5']],
    # Repeats collapse. Distinct combinations all remain.
    ([co('Claude Opus 5.6', one), co('Claude Opus 5.6', two), 'Assisted-by: Claude Opus 5.6 <one@example.test>'], opus),
    ([co('Claude Opus 5.6', one), co('Claude Opus 4.1', one), co('Claude Sonnet', two), co('Codex', three),
      'Assisted-by: Claude Code', 'Assisted-by: Copilot', co('Old', legacy)],
     (1, {('Claude', 'Opus', '5.6'), ('Claude', 'Opus', '4.1'), ('Claude', 'Sonnet', ''), ('Claude', '', ''),
          ('Codex', '', ''), ('Copilot', '', '')})),
    ([co('Claude Opus 5.6', legacy)], unknown),
    (['Assisted-by: Old <legacy@example.test>'], unknown),
    # Neither a familiar name nor a near miss is enough.
    *[([line], none) for line in [
        'Assisted-by: Claude Opus 5.6', 'Assisted-by: claude code', 'Assisted-by: Claude Code <absent@example.test>',
        'Assisted-by: Copilot <One@example.test>', 'Assisted-by: One@example.test', 'Assisted-by:', 'Assisted-by: Claude',
        'Assisted-by: <absent@example.test>', 'Assisted-by: <one@example.test', 'Assisted-by: one@example.test>',
        'Assisted-by: <<one@example.test>>', 'Assisted-by: <one@example.test> <two@example.test>', 'Assisted-by: <>',
        'Assisted-by: <one@example.test> Claude', 'Assisted-by: < one@example.test >', 'Assisted-by: Claude<one@example.test>',
        'Assisted-by: <Claude Code>', 'Co-authored-by: <one@example.test>',
        'Assisted-by: Claude Code:unfamiliar', 'Co-authored-by: Claude Code', 'Co-authored-by: one@example.test',
        co('Copilot', 'absent@example.test'), co('Claude Code', typo), 'Reviewed-by: Claude Code']],
    (['Assisted-by: Claude Code', '', 'marker closing paragraph'], none),
    (['Assisted-by: Claude Code', 'marker prose'], none),
]
# Author, trailers, then evidence with coAuthors off and on. None is excluded.
eligibility = [
    (('Developer Example', typo), [], none, none),
    (('Somebody', invalid), [co('Claude Opus 5.6', one)], opus, opus),
    (('Developer Example', 'Dev.example.test'), [], None, None),
    (('Developer Example', 'dev.example.tes'), [], None, None),
    (('Developer Example', ''), [], None, None),
    (other, [f'Co-authored-by: Somebody <{typo}>'], None, none),
    (other, [f'Co-authored-by: Somebody <{invalid}>', 'Assisted-by: Copilot'], None, (1, {('Copilot', '', '')})),
    (other, ['Co-authored-by: Developer Example <dev@exa=mple.tes>'], None, None),
    (other, [f'Assisted-by: Developer Example <{typo}>'], None, None),
    (other, [f'Assisted-by: {me[1]}'], None, None),
    (other, [f'Assisted-by: <{me[1]}>'], None, None),
    (other, [f'Co-authored-by: <{me[1]}>'], None, None),
    (other, [co('Claude Opus 5.6', one), 'Assisted-by: Claude Code'], None, None),
    (other, [co('Claude Opus 5.6', one), co(*me)], None, opus),
    (('Claude', one), [], None, None),
    ((me[0], one), ['Assisted-by: Copilot'], None, None),
    (('Claude', one), [co(*me)], None, none),
    (other, [co(me[0], two)], None, None),
]
cases = [(me, lines, want, want) for lines, want in credited] + eligibility
init('matrix')
tokens = [commit('matrix', message(*lines), author) for author, lines, _, _ in cases]
# Git must really have stored the malformed addresses that the cases rely on.
for (author, lines, _, _), token in zip(cases, tokens):
    raw = git('matrix', 'cat-file', 'commit', token)
    assert f'\nauthor {author[0]} <{author[1]}> ' in raw and all(line.strip() in raw for line in lines), raw
# The documented preflight shows every form that needs configuring.
listed = list_addresses('matrix')
for line in [f'Developer Example <{typo}>', f'Somebody <{invalid}>', f'Co-authored-by: Somebody <{invalid}>',
             co('Claude Opus 5.6', one), 'Assisted-by: Claude Code', 'Assisted-by: one@example.test']:
    assert any(found.split(None, 1)[1:] == [line] for found in listed.splitlines()), (line, listed)

# Git settings, replacements and grafts cannot hide an identity from the preflight.
init('conflict')
named = ('Développeur', me[1])
old = commit('conflict', message('Assisted-by: Claude Code', f'Co-authored-by: Person <{typo}>'), named)
tip = commit('conflict', message('Assisted-by: Copilot'))
wanted = list_addresses('conflict')
entries = [line.split(None, 1)[1] for line in wanted.splitlines() if line.split()[1:]]
assert sorted(entries) == sorted([f'{named[0]} <{me[1]}>', f'{me[0]} <{me[1]}>', 'Assisted-by: Claude Code',
                                  f'Co-authored-by: Person <{typo}>', 'Assisted-by: Copilot']), wanted
conflicts = [
    (' -c trailer.separators=:', lambda repo: git(repo, 'config', 'trailer.separators', '=')),
    (' --encoding=UTF-8', lambda repo: git(repo, 'config', 'i18n.logOutputEncoding', 'ISO-8859-1')),
    (' --no-replace-objects', lambda repo: git(repo, 'replace', old, git(repo, 'commit-tree', '-m', 'marker', old + '^{tree}', env=identity))),
    (' GIT_GRAFT_FILE=/dev/null', lambda repo: (root/repo/'.git/info/grafts').write_text(tip + '\n')),
]
identity = dict(PATH='/usr/bin:/bin', GIT_AUTHOR_NAME=other[0], GIT_AUTHOR_EMAIL=other[1],
                GIT_COMMITTER_NAME=other[0], GIT_COMMITTER_EMAIL=other[1])
for n, (guard, interfere) in enumerate(conflicts):
    repo = f'conflict-{n}'
    shutil.copytree(root/'conflict', root/repo)
    interfere(repo)
    interfere('conflict')
    assert list_addresses(repo) == wanted, guard
    # Without its guard, each conflict changes the listing and still succeeds.
    assert listing.count(guard) == 1, guard
    unguarded = subprocess.run(['bash', '-c', listing.replace(guard, '').replace('/path/to/clone', f'/fixture/{repo}')],
                               capture_output=True)
    assert unguarded.returncode == 0 and unguarded.stdout.strip() != wanted.encode(), (guard, unguarded)
assert list_addresses('conflict') == wanted
# The scanner sees the same history under all four conflicts.
configure('conflict.db', [('work', ['conflict'], {})], **policy)
expect('conflict.db', [old, tip], [plain_claude, (1, {('Copilot', '', '')})])
git('matrix', 'branch', 'duplicate')
shutil.copytree(root/'matrix', root/'alias')
matrix = [('one', ['matrix', 'alias'], {})]
for enabled, column in [(False, 2), (True, 3)]:
    configure(f'matrix-{enabled}.db', matrix, **policy, coAuthors=enabled)
    expect(f'matrix-{enabled}.db', tokens, [case[column] for case in cases])
# Aliases alone configure an identity, and still outrank a configured name.
for names in [[], [me[0]]]:
    configure(f'aliases-{len(names)}.db', matrix, authorAddressAliases=[typo, invalid], names=names, coAuthors=True)
    scan_twice(f'aliases-{len(names)}.db')
    wanted = {token for (author, lines, _, _), token in zip(cases, tokens)
              if author[1] in [typo, invalid] or any(f'<{a}>' in line and line.startswith('Co-') for a in [typo, invalid] for line in lines)
              or names and author == (me[0], '')}
    assert observed(f'aliases-{len(names)}.db') == {token: (None, set()) for token in wanted}
# Matching people by name still needs a valid trailer address.
configure('people.db', matrix, names=[me[0]], coAuthors=True)
scan_twice('people.db')
assert set(observed('people.db')) == {token for (author, lines, _, _), token in zip(cases, tokens)
                                      if author[0] == me[0] or any(co(me[0], a) in lines for a in [one, two, me[1]])}
# Names alone also require the message to be read.
configure('names.db', matrix, emails=[me[1]], aiServices=services[2:])
scan_twice('names.db')
named = {token for (author, lines, _, _), token in zip(cases, tokens) if author == me and any('copilot' in l.lower() and '<' not in l for l in lines)}
assert observed('names.db') == {t: (1, {('Copilot', '', '')}) if t in named else none for t, case in zip(tokens, cases) if case[0] == me}
assert len(named) == 2

# Activity on shared days, across two sources and languages.
init('work')
init('course')


def on(repo, day, *lines, **options):
    return commit(repo, message(*lines), day=day, **options)


first = on('work', '2019-12-31', co('Claude Opus 5.6', one), co('Codex', three))
plain = on('work', '2019-12-31')
declared = on('course', '2019-12-31', name='other.hs')
on('work', '2022-03-01', co('Claude Opus 4.1', one))
(root/'work/code.py').write_text('')
deletion = on('work', '2022-03-02', co('Claude Opus 5.6', two))
(root/'work/other.hs').write_text('marker = 2\n')
on('work', '2022-03-03', 'Assisted-by: Claude Code', co('Claude Sonnet', one))
unserved = on('work', '2022-03-04', co('Old', legacy))
# A binary change has no language churn, so its service has no activity.
(root/'work/data.bin').write_bytes(b'\0\1')
git('work', 'add', '.')
git('work', '-c', 'user.name=Developer Example', '-c', 'user.email=' + me[1], 'commit', '-qm', message('Assisted-by: Copilot').decode(),
    '--date=2024-01-01T12:00:00Z')


def activity(*days):
    days = sorted(date.fromisoformat(d) for d in set(days))
    if not days:
        return dict(activeDays=0, span=None, average=None, yearly=[])
    years = range(days[0].year, days[-1].year + 1)
    average = Fraction(len(days), len(years))
    return dict(activeDays=len(days), span=dict(first=str(days[0]), last=str(days[-1])),
                average=dict(numerator=average.numerator, denominator=average.denominator),
                yearly=[dict(year=y, activeDays=sum(d.year == y for d in days)) for y in years])


def tree(rows):
    """Expected report from (day, service, model, version), with None for unknown."""
    def group(rows, names):
        labels = sorted({row[1] for row in rows}, key=lambda label: (label is None, label or ''))
        result = []
        for label in labels:
            below = [row for row in rows if row[1] == label]
            entry = {names[0]: label, 'overall': activity(*[row[0] for row in below])}
            if names[1:]:
                entry[names[1] + 's'] = group([(r[0], *r[2:]) for r in below], names[1:]) if label else []
            result.append(entry)
        return result
    return dict(overall=activity(*[row[0] for row in rows]), services=group(rows, ['service', 'model', 'version']))


course = [('2019-12-31', None, None, None)]
known = [('2019-12-31', 'Claude', 'Opus', '5.6'), ('2019-12-31', 'Codex', None, None), ('2022-03-01', 'Claude', 'Opus', '4.1'),
         ('2022-03-02', 'Claude', 'Opus', '5.6'), ('2022-03-03', 'Claude', None, None), ('2022-03-03', 'Claude', 'Sonnet', None)]
both = course + known + [('2022-03-04', None, None, None)]


def sources(**work):
    return [('course', ['course'], dict(default=assisted)), ('work', ['work'], work)]


def check(rows):
    """Version 3 extends version 2, which extends version 1, without changing either."""
    v1, v2, v3 = [summary(version) for version in '123']
    assert v3.pop('assistance') == tree(rows), json.dumps(json.loads((root/'summary.json').read_text())['assistance'], indent=1)
    assert dict(v3, schemaVersion=2) == v2
    assert dict(v1, schemaVersion=2, provenance=v2['provenance']) == v2
    return v1


configure('live.db', sources(), **policy)
scan_twice('live.db')
before = check(both)
totals = {row['language']: row for row in before['languages']}
# One commit with two services counts its lines once. Opus appears on two of its days.
assert [totals['Python'][m]['additions'] for m in ['overall', independent, assisted]] == [5, 1, 4]
assert totals['Python']['overall']['deletions'] == 2
assert totals['Haskell'][assisted]['activeDays'] == 2
example = json.loads(Path('/work/examples/summary-v3.json').read_text())
current = summary('3')
assert dict(example, classification=0, provenance=0) == dict(current, classification=0, provenance=0), json.dumps(current, indent=2)
assert {k: type(v) for k, v in example.items()} == {k: type(v) for k, v in current.items()}

run('mv', 'work', 'course', '/tmp')
credits = dump('live.db')


def offline(rows, failure='source unavailable', ledger='live.db', **work):
    settings = {**policy, **work.pop('settings', {})}
    configure(ledger, sources(**work), **settings)
    scan(failure)
    after = dump(ledger)
    assert {t: after[t] for t in evidence_tables if t != 'declarations'} == {t: credits[t] for t in evidence_tables if t != 'declarations'}
    return check(rows)


# An override hides the services and keeps the evidence, without clones.
offline(course, default=independent)
offline(course + [r for r in both if r[0] > '2020'], ranges=[{'from': '2019-12-31', 'to': '2019-12-31', 'mode': independent}])
assert offline(both)['languages'] == before['languages']
# Assistance without a trailer has no known service.
offline(both + [('2019-12-31', None, None, None)], settings=dict(fallbackMode=assisted))
# New mappings never rewrite recorded credits, and neither does removing them.
offline(both, settings=dict(aiServices=[dict(service='Renamed', emails=[one, two, three])]))
offline(both, settings=dict(aiServices=[], aiCoAuthorEmails=[]))
# The snapshot alone restores every group, with overrides still reversible.
offline(both)
(root/'fresh').mkdir()
shutil.copyfile(root/'snapshot.sqlite', root/'fresh/recovered.db')
offline(course, ledger='fresh/recovered.db', default=independent)
offline(both, ledger='fresh/recovered.db')
run('mv', '/tmp/work', '/tmp/course', '.')
offline(both, failure=None, ledger='fresh/recovered.db')

# A rejected credit rolls back its whole commit.
configure('rejected.db', [('work', ['absent'], {})], **policy)
scan('incomplete')
with closing(sqlite3.connect(root/'rejected.db')) as db:
    db.execute("create trigger reject before insert on service_credits when NEW.version='5.6' begin select raise(abort,'marker'); end")
configure('rejected.db', [('work', ['work'], {})], **policy)
scan('incomplete')
absent('rejected.db', first)
absent('rejected.db', deletion)
assert observed('rejected.db')[unserved] == unknown
with closing(sqlite3.connect(root/'rejected.db')) as db:
    db.execute('drop trigger reject')
scan_twice('rejected.db')
complete = {t: [row for row in credits[t] if row[0] == 'work'] for t in evidence_tables}
assert {t: dump('rejected.db')[t] for t in evidence_tables} == complete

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
configure('killed.db', [('work', ['work'], {})], **policy)
killed = subprocess.run([binary, 'scan'], cwd=root, env=dict(PATH='/fixture/tools:/usr/bin:/bin'), capture_output=True)
assert killed.returncode == -9
(token, partial), = observed('killed.db').items()
scan_twice('killed.db')
assert observed('killed.db')[token] == partial
assert {t: dump('killed.db')[t] for t in evidence_tables} == complete

# An unreadable message stays pending even when only names are configured.
init('unreadable')
on('unreadable', '2024-01-01')
body = subprocess.run(['git', '-C', str(root/'unreadable'), 'cat-file', 'commit', 'HEAD'], check=True, capture_output=True).stdout
bad = git('unreadable', 'hash-object', '-w', '-t', 'commit', '--stdin', input=body.replace(b'marker body', b'\xff'))
git('unreadable', 'update-ref', 'HEAD', bad)
configure('unreadable.db', [('work', ['unreadable'], {})], emails=[me[1]], aiServices=services[2:])
scan('history incomplete')
absent('unreadable.db', bad)

# Older positive results have no service, before and after migration.
for version in [1, 2, 3, 4]:
    ledger = f'legacy-{version}.db'
    with closing(sqlite3.connect(root/ledger)) as db:
        for n in range(1, version + 1):
            db.executescript(Path(f'/work/tests/ledger-v{n}.sql').read_text())
        db.execute("insert into sources values ('work','complete')")
        for token, day, mode in [(first, '2019-12-31', assisted), (plain, '2019-12-31', independent), (deletion, '2022-03-02', None)]:
            db.execute("insert into commits values ('work',?,?)", (token, day))
            db.execute("insert into language_counts values ('work',?,'Python',1,0)", (token,))
            if mode:
                db.execute("insert into declarations values ('work',?,?)", (token, mode))
        if version >= 3:
            db.execute("insert into co_author_checks values ('work',?,1), ('work',?,0)", (first, plain))
        db.commit()
    original = (root/ledger).read_bytes()
    configure(ledger, [('work', ['absent'], {})], **{k: v for k, v in policy.items() if k != 'fallbackMode'})
    check(course)
    assert (root/ledger).read_bytes() == original
    scan('source unavailable')
    assert query(ledger, 'pragma user_version') == [(5,)] and not query(ledger, 'select * from service_credits')
    # Only schemas 3 and 4 kept a positive check. Earlier modes came from policy, now unset.
    check(course if version >= 3 else [])
    assert observed(ledger)[deletion] == (None, set())
