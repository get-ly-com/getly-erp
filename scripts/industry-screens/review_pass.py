"""Form review pass for industry screens (ui-ux-pro-max form rules).
Order fields identity > what > when > amounts > checks > notes (list shows first 3),
fix types/labels/required/options. Usage: python review_pass.py NN [--dry]"""
import json, re, sys, collections
NN = sys.argv[1]; DRY = '--dry' in sys.argv
P = f'scripts/industry-screens/out/{NN}.json'
d = json.load(open(P, encoding='utf-8'))
C = collections.Counter()
DATE_L = re.compile(r'(^|\s)(date|expiry|due|week ending|issued on|completed on|valid until|next due|renewal)$|\bdate\b', re.I)
ID_K = re.compile(r'(_no|_number|_ref|_id|_code|^ref|name|_tag|plate|reg|serial|batch|lot)$')
UNIT = re.compile(r'^(.*\S)\s+(sqm|sq ft|m2|m3|kg|tonnes|litres|ml|km|mm|cm|seconds|pct|percent|kwh|kw|psi|degc|ppm|mg|ha|acres|usd|aed)$', re.I)
OPEN_SEL = re.compile(r'\b(incident type|work type|failure type|defect type|method|reason|source|cause|channel|species|material)\b', re.I)
FIX = {'Expiry': 'Expiry date', 'Date': None, 'Day': 'Date'}
def bucket(f, i):
    t, k, req = f['type'], f['key'], f.get('required')
    if t == 'longtext': return 6
    if t == 'check': return 5
    if t in ('date', 'datetime'): return 3
    if t == 'number': return 4
    if t == 'text' and (ID_K.search(k) or (req and i == 0)): return 1
    return 2  # what: select / descriptive text
for code, ss in d.items():
    for s in ss:
        fs = s['fields']
        # labels
        for f in fs:
            L = re.sub(r'\s+', ' ', f['label']).strip().rstrip('.:')
            L = L if L[1:2].isupper() or L.startswith('pH') else L[0].upper() + L[1:]
            m = UNIT.match(L)
            if m and '(' not in L and not re.search(r'(per|\d)$', m.group(1)):
                u = m.group(2); u = {'pct': '%', 'percent': '%', 'hrs': 'hours', 'degc': '°C', 'c': '°C', 'm2': 'sqm'}.get(u.lower(), u)
                L = f'{m.group(1)} ({u})'
            if L in FIX and FIX[L]: L = FIX[L]
            if L != f['label']: C['labels'] += 1; f['label'] = L
            # types
            if f['type'] == 'text' and DATE_L.search(L) and not re.search(r'\b(by|who|reason|ref|number|method)\b', L, re.I):
                f['type'] = 'date'; C['types'] += 1
            if f['type'] == 'select':
                o, seen = [], set()
                for x in f['options']:
                    if x.lower().strip() not in seen: seen.add(x.lower().strip()); o.append(x.strip())
                if len(o) != len(f['options']): C['options'] += 1
                if OPEN_SEL.search(L) and len(o) < 12 and not any(x.lower() in ('other', 'others') or x.lower().startswith('other') for x in o) and len(o) >= 3:
                    o.append('Other'); C['options'] += 1
                f['options'] = o
        # required: never on a checkbox (forces a tick); identity field required
        for f in fs:
            if f['type'] == 'check' and f.get('required'): f.pop('required'); C['required'] += 1
            if f['type'] == 'longtext' and f.get('required'): f.pop('required'); C['required'] += 1
        new = [f for _, _, f in sorted((bucket(f, i), i, f) for i, f in enumerate(fs))]
        if [f['key'] for f in new] != [f['key'] for f in fs]: C['reordered'] += 1
        s['fields'] = fs = new
        if not any(f.get('required') for f in fs):
            fs[0]['required'] = True; C['required'] += 1
        C['screens'] += 1
print(NN, dict(C))
if not DRY:
    json.dump(d, open(P, 'w', encoding='utf-8'), ensure_ascii=False)
