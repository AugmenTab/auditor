"""Synthetic repositories, CLI calls and ledger readers for the AI evidence checks."""
import json
import re
import sqlite3
import subprocess
from contextlib import closing
from pathlib import Path

root = Path('/fixture')
binary = '/tmp/auditor'
me = ('Developer Example', 'developer@example.test')
other = ('Other Person', 'other@example.test')
claude, codex = 'claude@example.test', 'codex@example.test'
independent, assisted = 'independent', 'ai-assisted'
# Identities and message text must never reach a ledger, report or diagnostic.
private = ['developer', 'claude', 'codex', 'example.test', 'co-authored', 'marker', '/fixture']
evidence_tables = ['commits', 'language_counts', 'classification_runs', 'classifications',
                   'co_author_checks', 'service_credits', 'declarations']


def configure(ledger, sources, **settings):
    sources = [dict(id=s, paths=p, **extra) for s, p, extra in sources]
    (root/'auditor.json').write_text(json.dumps(dict(settings, ledger=ledger, sources=sources)))


def run(*args, failure=None, cwd=root, **options):
    result = subprocess.run(args, cwd=cwd, capture_output=True, timeout=60, **options)
    log = (result.stdout + result.stderr).decode()
    if failure:
        assert result.returncode and re.search(failure, log, re.I), (args, log)
    else:
        assert result.returncode == 0, (args, log)
    if args[0] == binary:
        assert not [s for s in private if s in log.lower()], log
    return result.stdout.decode().strip()


def scan(failure=None):
    run(binary, 'scan', failure=failure)


def git(repo, *args, **options):
    return run('git', '-C', str(root/repo), *args, **options)


def init(repo):
    run('git', 'init', '-q', '-b', 'main', repo)


def commit(repo, message, author=me, day='2024-01-01', committer=other, name='code.py'):
    path = root/repo/name
    path.write_text((path.read_text() if path.exists() else '') + 'marker = 1\n')
    git(repo, 'add', '.')
    environment = dict(PATH='/usr/bin:/bin', HOME='/fixture',
                       GIT_AUTHOR_NAME=author[0], GIT_AUTHOR_EMAIL=author[1],
                       GIT_COMMITTER_NAME=committer[0], GIT_COMMITTER_EMAIL=committer[1],
                       GIT_AUTHOR_DATE=day + 'T12:00:00Z', GIT_COMMITTER_DATE=day + 'T12:00:00Z')
    git(repo, 'commit', '-q', '--cleanup=verbatim', '-F', '-', input=message, env=environment)
    return git(repo, 'rev-parse', 'HEAD')


def trailer(*people):
    lines = ''.join(f'Co-authored-by: {name} <{email}>\n' for name, email in people)
    return f'marker subject\n\nmarker body\n\n{lines}'.encode()


def query(ledger, statement):
    with closing(sqlite3.connect(root/ledger)) as db:
        return sorted(db.execute(statement), key=repr)


def dump(ledger):
    return {t: query(ledger, 'select * from ' + t) for t in ['sources', *evidence_tables]}


def modes(ledger):
    """Each token's retained evidence (None when unchecked) and effective mode."""
    return {t: (matched, mode) for t, matched, mode in query(ledger, '''
        select token, matched, mode from commits
        left join co_author_checks using(source,token) left join declarations using(source,token)''')}


def scan_twice(ledger):
    scan()
    first = dump(ledger)
    scan()
    assert dump(ledger) == first
    return modes(ledger)


def summary(version):
    run(binary, 'export', '--summary-version', version)
    for path in [root/'snapshot.sqlite', root/'summary.json']:
        found = [s for s in private if s.encode() in path.read_bytes().lower()]
        assert not found, (path, found)
    data = json.loads((root/'summary.json').read_text())
    assert data['schemaVersion'] == int(version)
    return data


def report(version='1'):
    return {row['language']: row for row in summary(version)['languages']}


def measured(metrics):
    return metrics['activeDays'], metrics['additions'], metrics['deletions']


def absent(ledger, token):
    for table in evidence_tables:
        assert not query(ledger, f"select * from {table} where token='{token}'"), table


# The address preflight, exactly as documented.
listing, = [b for b in re.findall(r'```bash\n(.*?)```', Path('/work/README.md').read_text(), re.S) if 'trailers:key' in b]


# Root ignores file permissions unless it gives up these capabilities.
unprivileged = ['setpriv', *[f'--{kind}=-dac_override,-dac_read_search' for kind in ['ambient-caps', 'inh-caps', 'bounding-set']]]


def list_addresses(repo, branch='main', prefix=(), **options):
    script = listing.replace('/path/to/clone', f'/fixture/{repo}').replace('branch=main', f'branch={branch}')
    return run(*prefix, 'bash', '-c', script, **options)
