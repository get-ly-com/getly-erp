import json, sys, os
here = os.path.dirname(os.path.abspath(__file__)); lang = sys.argv[1]
src = {}; out = {}; problems = []
for n in range(1, 5):
    for r in json.load(open(os.path.join(here, 'trades-src', f'part{n}.json'), encoding='utf8')): src[r['code']] = r['name']
    p = os.path.join(here, 'trades', f'{lang}.part{n}.json')
    if not os.path.exists(p): problems.append(f'missing file {lang}.part{n}.json'); continue
    try: out.update(json.load(open(p, encoding='utf8')))
    except Exception as e: problems.append(f'part{n} is not valid JSON: {e}')
missing = [c for c in src if c not in out]; extra = [c for c in out if c not in src]
empty = [c for c, v in out.items() if not isinstance(v, str) or not v.strip()]
longv = [c for c, v in out.items() if isinstance(v, str) and len(v) > 70]
bad = [c for c, v in out.items() if isinstance(v, str) and (v.strip().endswith('.') or '\n' in v or '!' in v)]
if missing: problems.append(f'{len(missing)} codes missing, e.g. {missing[:5]}')
if extra: problems.append(f'{len(extra)} unknown codes, e.g. {extra[:5]}')
if empty: problems.append(f'{len(empty)} empty values, e.g. {empty[:5]}')
if longv: problems.append(f'{len(longv)} values over 70 characters, e.g. {longv[:5]}')
if bad: problems.append(f'{len(bad)} values end with a full stop or contain a line break or exclamation mark, e.g. {bad[:5]}')
if problems: print('\n'.join(problems)); print(f'FAIL {lang}'); sys.exit(1)
json.dump({c: out[c].strip() for c in src}, open(os.path.join(here, 'trades', f'{lang}.json'), 'w', encoding='utf8'), ensure_ascii=False, indent=0)
for n in range(1, 5): os.remove(os.path.join(here, 'trades', f'{lang}.part{n}.json'))
print(f'OK {lang}: {len(src)} names merged into trades/{lang}.json')
