"""Resolve pytm threats and export a CSV for the control matrix."""
import csv
from collections import Counter
import tm_medledger as m

m.tm.check()
m.tm.resolve()
findings = m.tm.findings

def target(f):
    t = getattr(f, 'target', None)
    if t:
        return str(t)
    el = getattr(f, 'element', None)
    return getattr(el, 'name', '?')

print(f'Total findings: {len(findings)}')
for sev, n in Counter(getattr(f, 'severity', 'n/a') for f in findings).most_common():
    print(f'  {sev:<10} {n}')

with open('../reports/threats.csv', 'w', newline='') as fh:
    w = csv.writer(fh)
    w.writerow(['threat_id', 'severity', 'target', 'description'])
    for f in findings:
        w.writerow([f.threat_id, getattr(f, 'severity', ''), target(f), f.description])
print('Wrote ../reports/threats.csv')
