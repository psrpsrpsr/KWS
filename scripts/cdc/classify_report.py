"""Inventory every SpyGlass error row without treating categories as waivers."""
import argparse
from collections import Counter
import json
from pathlib import Path
import re

p = argparse.ArgumentParser()
p.add_argument('report', type=Path)
p.add_argument('--out', type=Path, required=True)
a = p.parse_args()
rows = []
for line in a.report.read_text(encoding='utf-8', errors='replace').splitlines():
    if not re.match(r'^\[[0-9A-F]+\]\s', line):
        continue
    # Alias may be absent. File/line/message remain verbatim for review.
    m = re.search(r'\s(Error|ElaborationError|Fatal)\s+', line)
    if m:
        fields = line[:m.start()].split()
        rows.append({'id': fields[0].strip('[]'), 'rule': fields[1],
                     'severity': m.group(1), 'detail': line[m.end():].strip()})
result = {'report': str(a.report.resolve()), 'signoff': False,
          'count': len(rows), 'by_rule': dict(sorted(Counter(x['rule'] for x in rows).items())),
          'errors': rows}
a.out.write_text(json.dumps(result, ensure_ascii=False, indent=2)+'\n', encoding='utf-8')
print(json.dumps({'count': result['count'], 'by_rule': result['by_rule']}))
