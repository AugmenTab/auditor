from pathlib import Path
import re

text = Path('docs/Archival-Acceptance.md').read_text(encoding='utf-8')
rows = {}
for line in text.splitlines():
    cells = [cell.strip() for cell in line.strip().strip('|').split('|')]
    if len(cells) >= 2 and cells[0].isdigit():
        rows[int(cells[0])] = cells[1:]
for number in [1, 2, 3, 4, 5, 6, 7, 8, 11, 13, 14]:
    cells = rows.get(number, [])
    assert len(cells) >= 3 and all(cells[:3]), f'Scenario {number} needs fixture, assertions and evidence'
    paths = re.findall(r'tests/[a-zA-Z0-9_./-]+-run\.sh', ' '.join(cells[2:]))
    assert paths and all(Path(p).is_file() for p in paths), f'Scenario {number} needs a runnable evidence reference'
for number in (9, 10):
    assert 'WU15' in ' '.join(rows.get(number, [])), f'Scenario {number} must carry into WU15'
assert 'defer' in ' '.join(rows.get(12, [])).lower(), 'Scenario 12 remains deferred'
assert 'tests/archive-run.sh' in text
assert 'integrity_check' in text.lower(), 'Include the SQLite restoration check'
