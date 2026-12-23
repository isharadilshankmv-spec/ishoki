"""Adds, for every catalogue key that names the app, an entry under the new spelling with the same
translations. Swift literals keep the old keys; messages made at run time by the launcher and the engine
now say the new name, and are looked up by their text. Run again safely: existing entries are left."""
import json, re, sys, copy
KEEP = r'(?!\s+(?:Setup|MCP|Agent|CLI|Runner|Loopback|Keyboard|Device|Module|Plugin|Local Connection|Studio)\b)'
pat = re.compile(r'(?<![A-Za-z0-9_./:@\-\\])Poki(?![A-Za-z0-9_\-])' + KEEP)
def rename(t):
    t = pat.sub('Ishoki', t)
    return re.sub(r'\b([Aa]) Ishoki\b', lambda m: m.group(1) + 'n Ishoki', t)
total = 0
for f in sys.argv[1:]:
    raw = open(f, encoding='utf-8').read()
    d = json.loads(raw)['strings']
    add = []
    for k, v in d.items():
        n = rename(k)
        if n == k or n in d: continue
        e = copy.deepcopy(v); e['extractionState'] = 'manual'
        add.append((n, e))
    if not add: print(f, 'nothing to add'); continue
    tail = '\n    }\n  },\n  "version"'
    assert raw.count(tail) == 1, f
    parts = []
    # Each file keeps its own style: Xcode writes "key" : value, the larger catalogue has "key": value.
    sep = ' : ' if raw.count('" : ') > raw.count('": ') else ': '
    for n, e in add:
        body = json.dumps(e, ensure_ascii=False, indent=2, separators=(',', sep)).replace('\n', '\n    ')
        parts.append('    ' + json.dumps(n, ensure_ascii=False) + sep + body)
    new = raw.replace(tail, '\n    },\n' + ',\n'.join(parts) + '\n  },\n  "version"')
    back = json.loads(new)['strings']
    assert len(back) == len(d) + len(add)
    for n, e in add: assert back[n] == e
    for k in d: assert back[k] == d[k]
    open(f, 'w', encoding='utf-8').write(new)
    total += len(add); print(f, 'added', len(add), '-> keys', len(back))
print('total', total)
