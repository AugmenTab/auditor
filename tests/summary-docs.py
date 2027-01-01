from pathlib import Path
s = Path('docs/summary-v1.md').read_text()
for key in 'schemaVersion timezone definitions activeDays span average classification ruleVersion catalogRevision coverage incompleteSources limitation languages language overall independent ai-assisted unassigned first last numerator denominator yearly year additions deletions'.split():
    assert key in s, 'undocumented field ' + key
for term in ['UTC','null','1','YYYY-MM-DD','integer','array','string','object','zero','inclusive','current','incomplete','project','path','commit','personal','source','distinct']:
    assert term.lower() in s.lower(), 'missing schema detail ' + term
