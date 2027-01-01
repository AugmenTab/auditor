from pathlib import Path
import re

text = ' '.join(Path('README.md').read_text().lower().split())
for term in ['self-reported', 'independent', 'ai-assisted', 'unassigned', 'review', 'agent']:
    assert term in text, f'Missing authorship explanation: {term}'
assert re.search(r'(without|no|non-use of|did not use).{0,50}\bai\b', text), 'Explain independent work without AI assistance'
assert any(all(re.search(pattern, text[max(0, m.start()-450):m.end()+450]) for pattern in [r'config|declaration', r'edit|chang|correct|relabel|updat', r'retain|previous|existing|already|histor', r'unavailable|missing|deleted|removed|absent']) for m in re.finditer(r'\bscan\b', text)), 'Describe configuration corrections through scan for retained activity with missing sources'
