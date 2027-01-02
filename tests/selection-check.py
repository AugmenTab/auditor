"""Count one selected branch per source, from real clones, through the CLI."""
import hashlib
import os
import shutil
import subprocess

import evidence
from evidence import binary, commit, configure, git, init, list_addresses, me, other, query, root, run, unprivileged

evidence.private[:] = ['developer', 'example.test', 'marker', '/fixture', 'secret']
tools = root/'tools'
tools.mkdir()
# Log every Git call the scanner makes, and optionally move a ref mid-scan.
(tools/'git').write_text('''#!/bin/bash
printf '%s\\n' "$*" >> /fixture/calls
if [[ " $* " == *" log "* && -e /fixture/before-log ]]; then
  bash /fixture/before-log > /fixture/hook-output 2>&1 || cat /fixture/hook-output >&2
fi
exec /usr/bin/git "$@"
''')
(tools/'git-remote-watch').write_text('#!/bin/sh\ntouch /fixture/contacted\nexit 1\n')
for tool in tools.iterdir():
    tool.chmod(0o755)
environment = dict(PATH='/fixture/tools:/usr/bin:/bin')
ledgers = iter(range(10 ** 6))


def state(repo):
    """Every byte and link under a repository, including refs, index and worktree."""
    found = []
    for folder, _, names in os.walk(root/repo):
        for name in names:
            path = os.path.join(folder, name)
            body = os.readlink(path).encode() if os.path.islink(path) else open(path, 'rb').read()
            found.append((path, os.lstat(path).st_mtime_ns, hashlib.sha256(body).hexdigest()))
    return sorted(found)


def scan(failure=None):
    (root/'calls').write_text('')
    run(binary, 'scan', failure=failure, env=environment)
    calls = (root/'calls').read_text().splitlines()
    assert not (root/'contacted').exists()
    for call in calls:
        assert not set(call.split()) & {'fetch', 'pull', 'checkout', 'switch', 'update-ref', 'symbolic-ref', 'clone', 'gc'}, call
    return calls


def recorded(ledger):
    return {token for token, in query(ledger, 'select token from commits')}


def expect(paths, tokens, branch=None, failure=None):
    """Scan twice into a fresh ledger. Selection must be exact and read-only."""
    ledger = f'selection-{next(ledgers)}.db'
    configure(ledger, [('secret-source', paths, dict(branch=branch) if branch else {})], emails=[me[1]])
    before = [state(path) for path in paths]
    for attempt in range(2):
        calls = scan(failure)
        assert recorded(ledger) == set(tokens), (paths, branch, recorded(ledger), tokens)
        assert query(ledger, 'select status from sources') == [('incomplete' if failure else 'complete',)]
        if attempt and not failure:
            assert not any('diff-tree' in call for call in calls), 'unchanged commits must not be read again'
    assert [state(path) for path in paths] == before, 'the scanner changed a repository'
    # The documented preflight reads exactly the same commits, or fails too.
    if failure:
        list_addresses(paths[0], branch or 'main', failure='FAILED: discard this listing')
    else:
        lines = [line.split(None, 1) for line in list_addresses(paths[0], branch or 'main').splitlines()]
        assert sum(int(n) for n, *name in lines if name == [f'{me[0]} <{me[1]}>']) == len(tokens)
    return ledger


def clone(source, target, *options):
    run('git', 'clone', '-q', *options, str(root/source), target)
    git(target, 'remote', 'set-url', 'origin', 'watch::fixture')


def branch(repo, name, start, author=me):
    """Commit once on a new branch, then return to the earlier checkout."""
    here = git(repo, 'symbolic-ref', '--short', 'HEAD')
    git(repo, 'checkout', '-q', '-b', name, start)
    token = commit(repo, b'marker', author=author, name=name.replace('/', '-') + '.py')
    git(repo, 'checkout', '-q', here)
    return token


missing, unreadable = 'Selected branch missing', 'branch or remote settings unreadable'

# Upstream holds three unrelated lines beside main. None is merged.
init('upstream')
first = commit('upstream', b'marker')
second = commit('upstream', b'marker')
master = branch('upstream', 'master', first)
stable = branch('upstream', 'release/stable', first)
branch('upstream', 'release/stable-old', first)
unmerged = branch('upstream', 'unmerged', first)
expect(['upstream'], [first, second])
expect(['upstream'], [first, master], branch='master')
expect(['upstream'], [first, stable], branch='release/stable')
expect(['upstream'], [], branch='absent', failure=missing)
# A folder of branches is not a branch.
expect(['upstream'], [], branch='release', failure=missing)

# An ordinary clone follows origin/main, whatever else the clone holds.
clone('upstream', 'ordinary')
ahead = commit('ordinary', b'marker')
expect(['ordinary'], [first, second])
git('ordinary', 'reset', '-q', '--hard', first)
expect(['ordinary'], [first, second])
local = branch('ordinary', 'local-only', first)
git('ordinary', 'symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/unmerged')
git('ordinary', 'checkout', '-q', 'local-only')
git('ordinary', 'tag', 'main', ahead)
git('ordinary', 'tag', 'origin/main', ahead)
expect(['ordinary'], [first, second])
git('ordinary', 'checkout', '-q', '--detach', ahead)
expect(['ordinary'], [first, second])
# An unpushed branch never stands in for a missing remote-tracking one.
expect(['ordinary'], [], branch='local-only', failure=missing)
expect(['ordinary'], [first, stable], branch='release/stable')
shutil.copytree(root/'ordinary', root/'renamed')
git('renamed', 'remote', 'rename', 'origin', 'elsewhere')
expect(['renamed'], [], failure=missing)

# The selected ref advances between scans of the same ledger.
ledger = expect(['ordinary'], [first, second])
git('ordinary', 'update-ref', 'refs/remotes/origin/main', ahead)
scan()
assert recorded(ledger) == {first, second, ahead}

# Bare clones use the tracking ref when they have one.
clone('upstream', 'plain.git', '--bare')
expect(['plain.git'], [first, second])
expect(['plain.git'], [first, stable], branch='release/stable')
shutil.copytree(root/'plain.git', root/'renamed.git')
git('renamed.git', 'config', '--rename-section', 'remote.origin', 'remote.elsewhere')
expect(['renamed.git'], [first, second])
shutil.copytree(root/'plain.git', root/'tracking.git')
git('tracking.git', 'update-ref', 'refs/remotes/origin/main', unmerged)
expect(['tracking.git'], [first, unmerged])
expect(['plain.git'], [], branch='absent', failure=missing)
# A broken tracking ref is a failure, not an absence, so nothing else is used.
for n, body in enumerate(['not a commit\n', 'ref: refs/remotes/origin/gone\n', 'ref: refs/heads/main\n', 'a' * 40 + '\n']):
    repo = f'broken-{n}.git'
    shutil.copytree(root/'tracking.git', root/repo)
    (root/repo/'refs/remotes/origin/main').write_text(body)
    expect([repo], [], failure=unreadable if n < 3 else 'History incomplete')
# Git lists a ref that it may not read as absent, or shows the older value that
# was packed before it. Neither may be used, and access alone repairs both.
packed = ['ordinary', 'tracking.git']
for repo in packed:
    shutil.copytree(root/repo, root/f'packed-{repo}')
    folder = root/f'packed-{repo}'/('' if repo.endswith('.git') else '.git')
    git(f'packed-{repo}', 'update-ref', 'refs/remotes/origin/main', first)
    git(f'packed-{repo}', 'pack-refs', '--all')
    git(f'packed-{repo}', 'update-ref', 'refs/remotes/origin/main', second)
    assert f'{first} refs/remotes/origin/main\n' in (folder/'packed-refs').read_text()
stale = 0
for repo, tokens in [('tracking.git', {first, unmerged}), *[(f'packed-{repo}', {first, second}) for repo in packed]]:
    folder = root/repo/('' if repo.endswith('.git') else '.git')
    for n, (denied, mode) in enumerate([('refs/remotes/origin/main', 0), ('refs/remotes/origin', 0), ('refs/remotes/origin', 0o300),
                                        ('refs/remotes/origin', 0o400), ('refs/remotes', 0)]):
        ledger = f'denied-{repo}-{n}.db'
        configure(ledger, [('secret-source', [repo], {})], emails=[me[1]])
        allowed = (folder/denied).stat().st_mode
        (folder/denied).chmod(mode)
        listed = subprocess.run([*unprivileged, 'git', f'--git-dir={folder}', 'for-each-ref', '--format=%(objectname)', 'refs/remotes/origin/main'],
                                capture_output=True, text=True)
        stale += listed.returncode == 0 and listed.stdout == first + '\n' and not listed.stderr
        run(*unprivileged, binary, 'scan', failure=unreadable)
        list_addresses(repo, prefix=unprivileged, failure='FAILED: discard this listing')
        assert not recorded(ledger) and query(ledger, 'select status from sources') == [('incomplete',)]
        (folder/denied).chmod(allowed)
        run(*unprivileged, binary, 'scan')
        list_addresses(repo, prefix=unprivileged)
        assert recorded(ledger) == tokens
# The fixture must really reproduce Git's silent older answer.
assert stale >= 4, stale
# A ref must name a commit, and remote settings must be readable.
shutil.copytree(root/'tracking.git', root/'blob.git')
(root/'blob.git/refs/remotes/origin/main').write_text(git('blob.git', 'rev-parse', 'main:code.py') + '\n')
expect(['blob.git'], [], failure='History incomplete')

# Without a remote, only the local branch counts.
init('solo')
alone = commit('solo', b'marker')
git('solo', 'update-ref', 'refs/remotes/origin/main', branch('solo', 'decoy', alone))
expect(['solo'], [alone])
init('unborn')
expect(['unborn'], [], failure=missing)

# Linked worktrees follow the clone that owns them, not their checkout.
git('ordinary', 'update-ref', 'refs/remotes/origin/main', second)
git('ordinary', 'worktree', 'add', '-q', str(root/'linked'), 'local-only')
expect(['linked'], [first, second])
expect(['linked'], [], branch='local-only', failure=missing)
git('solo', 'worktree', 'add', '-q', str(root/'solo-linked'), 'decoy')
expect(['solo-linked'], [alone])
# A worktree of a bare clone is a worktree, so it needs the tracking ref.
git('plain.git', 'worktree', 'add', '-q', str(root/'bare-linked'), 'unmerged')
expect(['bare-linked'], [], failure=missing)
git('tracking.git', 'worktree', 'add', '-q', str(root/'tracking-linked'), 'main')
expect(['tracking-linked'], [first, unmerged])

# A branch that moves during the scan cannot change what is counted.
init('moving')
start = commit('moving', b'marker')
git('moving', 'update-ref', 'refs/heads/next', branch('moving', 'later', start))
configure('moving.db', [('secret-source', ['moving'], {})], emails=[me[1]])
(root/'before-log').write_text('/usr/bin/git -C /fixture/moving -c user.name=Mover -c user.email=mover@example.test update-ref refs/heads/main next\nrm /fixture/before-log\n')
scan()
assert recorded('moving.db') == {start}
scan()
assert len(recorded('moving.db')) == 2

# A merge brings in its side commits once. Its own diff is never counted.
init('merging')
base = commit('merging', b'marker')
side = branch('merging', 'side', base)
squashed = branch('merging', 'squashed', base)
ledger = expect(['merging'], [base])
git('merging', 'config', 'user.name', me[0])
git('merging', 'config', 'user.email', me[1])
git('merging', 'merge', '-q', '--no-ff', '-m', 'marker', 'side')
configure(ledger, [('secret-source', ['merging'], {})], emails=[me[1]])
for _ in range(2):
    scan()
    assert recorded(ledger) == {base, side}
# A squash is a new commit. The original stays out of a fresh ledger.
git('merging', 'merge', '-q', '--squash', 'squashed')
squash = commit('merging', b'marker', name='squashed.py')
expect(['merging'], [base, side, squash])

# A rewrite keeps recorded commits and adds each newly reachable one once.
scan_ledger = expect(['merging'], [base, side, squash])
git('merging', 'reset', '-q', '--hard', base)
rewritten = commit('merging', b'marker', day='2024-02-02')
configure(scan_ledger, [('secret-source', ['merging'], {})], emails=[me[1]])
for _ in range(2):
    scan()
    assert recorded(scan_ledger) == {base, side, squash, rewritten}
    assert query(scan_ledger, 'select count(*) from language_counts') == [(4,)]
expect(['merging'], [base, rewritten])
# Selecting another branch also only adds.
configure(scan_ledger, [('secret-source', ['merging'], dict(branch='squashed'))], emails=[me[1]])
scan()
assert recorded(scan_ledger) == {base, side, squash, rewritten, squashed}

# A second clone never adds its own history, and never replaces the first.
shutil.copytree(root/'merging', root/'divergent')
git('divergent', 'update-ref', 'refs/heads/main', side)
expect(['merging', 'divergent'], [base, rewritten])
expect(['divergent', 'merging'], [base, side])
configure('absent.db', [('secret-source', ['gone', 'merging'], {})], emails=[me[1]])
scan('Source unavailable')
assert not recorded('absent.db')
configure('absent.db', [('secret-source', ['merging', 'gone'], {})], emails=[me[1]])
scan('Source unavailable')
assert recorded('absent.db') == {base, rewritten}
# Removing the obsolete path is the documented repair.
configure('absent.db', [('secret-source', ['merging'], {})], emails=[me[1]])
scan()
assert query('absent.db', 'select status from sources') == [('complete',)]


def loose(repo, oid):
    return root/repo/'.git/objects'/oid[:2]/oid[2:]


# Another clone supplies lost or damaged objects, including whole commits.
tree = git('merging', 'rev-parse', rewritten + ':code.py')
for oid in [base, rewritten, tree]:
    for damage in ['lost', 'damaged']:
        repo = f'{damage}-{oid[:8]}'
        shutil.copytree(root/'merging', root/repo)
        if damage == 'lost':
            loose(repo, oid).unlink()
        else:
            loose(repo, oid).chmod(0o644)
            loose(repo, oid).write_bytes(b'damaged')
        ledger = f'{repo}.db'
        configure(ledger, [('secret-source', [repo], {})], emails=[me[1]])
        scan('incomplete')
        assert rewritten not in recorded(ledger)
        assert query(ledger, 'select status from sources') == [('incomplete',)]
        configure(ledger, [('secret-source', [repo, 'divergent'], {})], emails=[me[1]])
        for _ in range(2):
            scan()
            assert recorded(ledger) == {base, rewritten}, repo
        assert query(ledger, 'select status from sources') == [('complete',)]

# One bad source leaves the others' work and status alone.
configure('mixed.db', [('good', ['merging'], {}), ('bad', ['ordinary'], dict(branch='local-only'))], emails=[me[1]])
scan(missing)
assert query('mixed.db', 'select * from sources') == [('bad', 'incomplete'), ('good', 'complete')]
assert recorded('mixed.db') == {base, rewritten}

# A corrupt repository configuration is never read as having no remote.
shutil.copytree(root/'solo', root/'misconfigured')
with open(root/'misconfigured/.git/config', 'a') as settings:
    settings.write('[remote "origin"\n')
expect(['misconfigured'], [], failure='incomplete')
print('Selection checks passed')
