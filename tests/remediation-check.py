"""Decode both contracts without sharing implementation code with Auditor."""
import json
from pathlib import Path
import sys

root = Path(sys.argv[1])
def read(name):
    return json.loads((root / (name + '.json')).read_text())

assert read('legacy')['provenance']['unknownCommits'] == 1
assert read('legacy')['provenance']['history'] == []
report = read('summary')
assert report == read('restored')
assert report['schemaVersion'] == 2
prior = read('v1')
assert prior['schemaVersion'] == 1 and 'provenance' not in prior
assert dict(prior, schemaVersion=2, provenance=report['provenance']) == report
languages = {row['language']: row for row in report['languages']}
assert set(languages) == {'Black', 'Python'}
black = languages['Black']['overall']
assert black == languages['Black']['unassigned']
assert black == dict(activeDays=5, additions=12, deletions=13,
    average=dict(numerator=5, denominator=1),
    span=dict(first='2024-01-02', last='2024-01-07'),
    yearly=[dict(year=2024, activeDays=5)])
assert languages['Python']['independent']['additions'] == 3
provenance = report['provenance']
assert provenance['unknownCommits'] == 1
assert provenance['localLanguages'] == [dict(language='Black', extension='.blk', color='#000000')]
old = 'earlier-fixture'
current = report['classification']['ruleVersion']
assert current != old
rows = [(r['ruleVersion'], r['method'], r['language'], r['additions'], r['deletions'])
        for r in provenance['history']]
assert len(rows) == 6 and set(rows) == {
    (old, 'override', 'Python', 1, 0), (old, 'extension', 'Black', 10, 0),
    (old, 'unclassified', None, 2, 0), (current, 'unclassified', None, 0, 2),
    (current, 'extension', 'Black', 2, 13), (current, 'extension', 'Python', 1, 0)
}, rows

rust = read('rust-re')
assert rust == read('rust-ot')
assert rust['coverage']['incompleteSources'] == 0
assert {(r['language'], r['method'], r['additions'], r['deletions'])
        for r in rust['provenance']['history']} == {
    ('Python', 'extension', 2, 0), ('Rust', 'syntax', 1, 0),
    (None, 'unclassified', 1, 0)
}
