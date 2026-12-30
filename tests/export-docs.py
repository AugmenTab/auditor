from pathlib import Path
import re
text = Path('README.md').read_text().lower()
for pattern in [r'auditor export',r'snapshot\.sqlite',r'summary\.json',r'private',r'sanitized|sanitised',r'offline|without (?:a )?network',r'restor',r'backup|vacuum into',r'busy|exclusive',r'failure|nonzero|non-zero',r'language',r'json']:
    assert re.search(pattern,text), pattern
assert 'export is not implemented' not in text
assert 'neither reads repositories nor writes archives' not in text
