from pathlib import Path
import re
text = Path('docs/Auditor-PRD.md').read_text()
section = text.split('## 8.', 1)[1].split('### 0.2', 1)[0]
rows = re.findall(r'^(\d+)\.\s+(.+)$', section, re.M)[-14:]
assert [int(n) for n, _ in rows] == list(range(1, 15)), 'Preserve acceptance scenario numbering'
scenarios = dict(rows)
assert re.search(r'defer', scenarios['12'], re.I), 'Mark scenario 12 deferred'
for n, terms in {'1':['added','deleted'], '6':['Fleece','JSON'], '7':['restore'], '11':['Mercury','Objective-C','modeline'], '13':['mode','metric'], '14':['blob','unclassified']}.items():
    for term in terms:
        assert term.lower() in scenarios[n].lower(), (n, term)
for line in text.splitlines():
    if re.search(r'defer|out of scope|non-goal|dormant|excluded from|not supported|no (?:library|framework|technology)|not (?:collect|detect|discover|implement)', line, re.I):
        continue
    assert not re.search(r'\b(?:HTMX|Orville|Warp|WAI)\b|technology (?:evidence|days|rules|observations|churn)|technologies|language[s]? and technolog|library and framework evidence|Cabal[- ](?:only|dependenc)', line, re.I), line
for term in ['SQLite','Fleece','Beam','optparse-applicative','Linguist','privacy','snapshot']:
    assert term.lower() in text.lower(), term
scan = Path('tests/scan-check.sh').read_text()
assert 'reject production' not in scan
for term in ['run interrupt','reject normal','check_calls','busy','compare']:
    assert term in scan, term
cli = Path('tests/config-cli.sh').read_text()
assert 'bad ' in cli and 'cmp reference ledger.db' in cli and 'git-called' in cli
