import json, os, re, select, shutil, sqlite3, subprocess, sys, time
from pathlib import Path
from contextlib import closing
root = Path('/fixture')
binary = '/tmp/auditor'
ledger = root/'private-ledger.sqlite'
snap = root/'snapshot.sqlite'
summary = root/'summary.json'
config = {'ledger':ledger.name,'names':['PrivatePerson'],'emails':['private@example.test'],'coAuthors':True,'sources':[{'id':'PrivateProject','paths':['PrivateRepo'],'default':'independent'}]}
def configure(**changes):
    (root/'auditor.json').write_text(json.dumps(dict(config, **changes)))

configure()

def run(*args, success=True):
    result = subprocess.run(args,capture_output=True,text=True,timeout=30)
    if success:
        assert result.returncode == 0, (args,result.stdout,result.stderr)
    return result

def export():
    run(binary,'export','--config','auditor.json')
    assert snap.is_file() and summary.is_file(), 'Export did not create both offline archive files'

def reject(command, pattern, *args):
    result = run(binary,command,*args,success=False)
    message = result.stderr + result.stdout
    assert result.returncode != 0 and re.search(pattern,message,re.I), (command,message)
    for secret in secrets:
        assert secret.lower() not in message.lower(), 'private data in diagnostics'

def records(path):
    # Read detached copies without creating sidecars. The live WAL needs
    # normal SQLite locking and recovery.
    flags = 'mode=rw' if path == ledger else 'mode=ro&immutable=1'
    with closing(sqlite3.connect(f'{path.as_uri()}?{flags}',uri=True)) as db:
        assert db.execute('pragma integrity_check').fetchall() == [('ok',)]
        assert db.execute('pragma user_version').fetchone() == (5,)
        assert not db.execute('pragma foreign_key_check').fetchall()
        return {t:sorted(db.execute('select * from '+t).fetchall()) for t in ['sources','commits','language_counts','declarations','classification_runs','classifications','co_author_checks','service_credits','finished_sources']}

run('bash','-euc', '''git init -q -b main PrivateRepo
cd PrivateRepo
git config user.name PrivatePerson
git config user.email private@example.test
printf 'print("PrivateSource")\\n' > PrivatePath.py
git add .
GIT_AUTHOR_DATE=2021-01-01T12:00:00Z GIT_COMMITTER_DATE=2021-01-01T12:00:00Z git commit -qm PrivateMessage''')
token = run('git','-C','PrivateRepo','rev-parse','HEAD').stdout.strip()
run(binary,'scan')
assert records(ledger)['commits'], 'real scan must supply committed history'
shutil.rmtree(root/'PrivateRepo')
secrets = ['PrivateProject','PrivatePerson','private@example.test','PrivateRepo','PrivatePath','PrivateSource','PrivateMessage','PrivateOwnerToken','PrivateWalToken','private-ledger.sqlite',token,'/fixture']
export()
helptext = (root/'help').read_text().lower()
assert '--config' in helptext and 'sqlite' in helptext and 'json' in helptext
bad = run(binary,'export','--invalid-export-option',success=False)
assert bad.returncode != 0 and 'usage' in (bad.stderr+bad.stdout).lower()
snap.unlink()
summary.unlink()
owner = subprocess.Popen(['/tmp/acceptance','exportowner'])
try:
    for _ in range(300):
        if (root/'ready').exists(): break
        assert owner.poll() is None
        time.sleep(.05)
    assert (root/'ready').exists()
    for command in ['scan','export']:
        reject(command,r'busy|locked|in use|already running')
        assert owner.poll() is None and not snap.exists() and not summary.exists()
finally:
    (root/'release').touch()
    assert owner.wait(timeout=15) == 0
assert ('PrivateProject','PrivateOwnerToken','independent') in records(ledger)['declarations']
label = 'Zλ雪🚀"\\\n\t\r\x01'
writer = '''import os, sqlite3, sys
c=sqlite3.connect(sys.argv[1])
assert c.execute('pragma journal_mode=wal').fetchone()[0]=='wal'
c.execute('pragma wal_autocheckpoint=0')
c.execute("insert into commits values ('PrivateProject','PrivateWalToken','2024-02-29')")
c.execute("insert into language_counts values ('PrivateProject','PrivateWalToken',?,17,9)",(sys.argv[2],))
c.execute("insert into declarations values ('PrivateProject','PrivateWalToken','ai-assisted')")
c.execute("update sources set status='incomplete' where id='PrivateProject'")
c.commit()
os._exit(0)'''
subprocess.run([sys.executable,'-c',writer,str(ledger),label],check=True)
assert Path(str(ledger)+'-wal').stat().st_size > 32
stale = root/'stale.sqlite'
shutil.copyfile(ledger,stale)
assert not any(r[1]=='PrivateWalToken' for r in records(stale)['commits'])
export()
restore = root/'restore'
restore.mkdir()
restored = restore/'restored.sqlite'
shutil.copyfile(snap,restored)
assert list(restore.iterdir()) == [restored]
expected = records(ledger)
assert records(restored) == expected
assert ('PrivateProject','PrivateWalToken',label,17,9) in expected['language_counts']
assert ('PrivateProject','PrivateWalToken','ai-assisted') in expected['declarations']
raw = summary.read_text(encoding='utf-8')
data = json.loads(raw)
for secret in secrets:
    assert secret.lower() not in json.dumps(data,ensure_ascii=False).lower()
assert set(data)=={'schemaVersion','timezone','definitions','classification','coverage','languages'}
assert data['schemaVersion']==1 and data['timezone']=='UTC'
assert set(data['definitions'])=={'activeDays','span','average'} and all(data['definitions'].values())
assert set(data['classification'])=={'ruleVersion','catalogRevision'} and all(data['classification'].values())
assert data['coverage']=={'incompleteSources':1,'limitation':'Observed Git activity only. Missing observations do not establish inactivity.'}
rows = {row['language']:row for row in data['languages']}
assert len(rows)==len(data['languages']) and set(rows)=={label,'Owner','Python'}
empty = dict(activeDays=0,span=None,average=None,yearly=[],additions=0,deletions=0)
for name,day,added,deleted,mode in [(label,'2024-02-29',17,9,'ai-assisted'),('Owner','2023-01-02',2,1,'independent'),('Python','2021-01-01',1,0,'independent')]:
    metrics = dict(activeDays=1,span={'first':day,'last':day},average={'numerator':1,'denominator':1},yearly=[{'year':int(day[:4]),'activeDays':1}],additions=added,deletions=deleted)
    wanted = {'language':name,'overall':metrics,'independent':empty,'ai-assisted':empty,'unassigned':empty}
    wanted[mode]=metrics
    assert rows[name]==wanted, rows[name]
for obstacle in [snap,summary]:
    for output in [snap,summary]:
        if output.exists(): output.unlink()
    obstacle.mkdir()
    reject('export',r'export|snapshot|summary|backup|output|write|destination')
    assert records(ledger)==expected
    obstacle.rmdir()
    for output in [snap,summary]:
        if output.exists(): output.unlink()
    export()
    assert records(snap)==expected and json.loads(summary.read_text())==data
# Every rejected input must leave the last successful archive byte-identical.
previous = snap.read_bytes(), summary.read_bytes()
with subprocess.Popen(['stdbuf','-oL','sqlite3',ledger.name],
                      stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as writer_lock:
    writer_lock.stdin.write("BEGIN IMMEDIATE;\n.print ready\n")
    writer_lock.stdin.flush()
    try:
        assert select.select([writer_lock.stdout], [], [], 10)[0], "WAL writer did not start"
        assert writer_lock.stdout.readline().strip() == 'ready'
        reject('export', 'busy')
        assert (snap.read_bytes(), summary.read_bytes()) == previous
    finally:
        writer_lock.communicate('ROLLBACK;\n', timeout=10)

# A wrong marker must not turn recorded evidence into unknowns. Any one
# table from a later schema contradicts an older marker.
later = ['classifications', 'classification_runs', 'co_author_checks', 'service_credits', 'finished_sources']
for marker, kept in [(1, later), *[(1, [t]) for t in later], (2, later), (2, later[:3]), (3, later), (3, later[:2]), (3, later[2:3]),
                     (4, later), (4, later[:3]), (4, later[3:4]), (4, later[4:]), (5, later[:4]), (5, later[4:])]:
    path = root / f'marked-{marker}-{"-".join(kept)}'
    shutil.copyfile(snap, path)
    with closing(sqlite3.connect(path)) as db:
        assert db.execute('select count(*) from classifications').fetchone()[0] > 0
        db.execute('pragma foreign_keys=off')
        for omitted in set(later) - set(kept):
            db.execute('drop table ' + omitted)
        db.execute(f'pragma user_version={marker}')
        db.commit()
    original = path.read_bytes()
    configure(ledger=path.name)
    reject('scan', 'ledger|failed')
    assert path.read_bytes() == original
    for version in ['1', '2', '3']:
        reject('export', 'export|ledger', '--summary-version', version)
        assert path.read_bytes() == original
        assert (snap.read_bytes(), summary.read_bytes()) == previous

for name in ['missing', 'wrong/ledger', 'empty', 'corrupt', 'unrelated', 'spoof', 'future', 'orphan']:
    path = root/name
    if name == 'wrong/ledger':
        path.parent.mkdir()
    if name == 'empty':
        path.touch()
    if name == 'corrupt':
        path.write_bytes(b'not sqlite')
    if name == 'orphan':
        shutil.copyfile(snap, path)
        with closing(sqlite3.connect(path)) as db:
            db.execute('pragma foreign_keys=off')
            db.execute("insert into commits values ('bad','orphan','2000-01-01')")
            db.commit()
    if name in ['unrelated', 'spoof', 'future']:
        if name == 'future':
            shutil.copyfile(snap, path)
        with sqlite3.connect(path) as db:
            db.execute('create table unrelated (x)')
            db.execute('pragma user_version=' + str(dict(unrelated=0, spoof=1, future=999)[name]))
    original = path.read_bytes() if path.exists() else None
    configure(ledger=name)
    reject('export', 'export|ledger')
    assert (path.read_bytes() if path.exists() else None) == original
    assert (snap.read_bytes(), summary.read_bytes()) == previous

configure(ledger='empty %?#.db', sources=[])
run(binary, 'scan')
export()
assert not records(snap)['commits']
assert json.loads(summary.read_text())['languages'] == []
