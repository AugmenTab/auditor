from pathlib import Path
import re
import json

read = lambda path: Path(path).read_text(encoding='utf-8')
manual = read('README.md')
archive = read('docs/Archival-Acceptance.md')
review = read('docs/Release-Review.md')
example = json.loads(read('examples/auditor.json'))
assert example['ledger'] == 'data/ledger.sqlite'
assert example['sources'][0]['paths'] == ['repos/main', 'repos/copy']
assert 'casey@example.test' in example['emails']
for command in ['cabal build all', 'cabal test all', 'cabal run auditor -- --help', 'cabal run auditor -- scan --help', 'cabal run auditor -- export --help', '--disable-executable-dynamic', 'cabal list-bin', 'examples/auditor.json', 'auditor scan', 'auditor export', '--config', 'docs/Archival-Acceptance.md']:
    assert command in manual, command
for pattern in [r'install\b', r'git init', r'git commit', r'repos/main', r'command (reference|line)', r'troubleshoot', r'shebang', r'modeline', r'Mercury', r'Objective-C', r'unclassified|unresolved', r'merge', r'shallow', r'deduplicat|counts? .*once', r'author', r'ai-assisted', r'private|privacy', r'UTC', r'backup', r'restor', r'Docker', r'SQLite']:
    assert re.search(pattern, manual, re.I), pattern
assert 'Release-Review.md' in manual + archive
for pattern in [r'checklist', r'authori[sz]ed', r'independent', r'--numstat', r'integrity_check', r'foreign_key_check', r'off-device', r'control', r'cmp|sha-?256', r'synthetic', r'private', r'user']:
    assert re.search(pattern, archive, re.I), pattern
rows = {}
for line in archive.splitlines():
    cells = [x.strip() for x in line.strip().strip('|').split('|')]
    if cells[0].isdigit():
        n = int(cells[0])
        assert n not in rows, n
        rows[n] = cells[1:]
for n in [*range(1, 12), 13, 14]:
    cells = rows[n]
    assert len(cells) >= 3 and all(cells[:3]), n
    evidence = ' '.join(cells[2:])
    refs = re.findall(r'tests/verify\.sh', evidence)
    assert refs and all(Path(p).is_file() for p in refs), n
    if n in (9, 10):
        assert 'tests/verify.sh release' in evidence, n
        assert 'pending' not in ' '.join(cells).lower(), n
assert 'defer' in ' '.join(rows[12]).lower()
for pattern in [r'6\.1', r'6\.2', r'6\.3', r'6\.4', r'6\.5', r'6\.6', r'(section|§)\s*8', r'(section|§)\s*9', r'Linux', r'unverified|untested|not tested', r'Fleece', r'optparse-applicative', r'Beam', r'privacy|private', r'independent', r'synthetic', r'off-device', r'acceptance|approval', r'limitation|finding', r'tests/verify.sh release']:
    assert re.search(pattern, review, re.I), pattern
sources = re.findall(r'(?:src|app)/[\w./-]+\.hs', review)
assert sources and all(Path(p).is_file() for p in sources), 'Review must cite actual implementation files'
