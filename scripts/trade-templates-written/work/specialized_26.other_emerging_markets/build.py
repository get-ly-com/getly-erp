"""Build out/<code>.json for one other_emerging_markets trade from texts_<short>.py. Usage: python build.py <short>"""
import json, os, sys, importlib.util

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
short = sys.argv[1]
code = 'specialized_26.other_emerging_markets.' + short
spec = importlib.util.spec_from_file_location('t', os.path.join(HERE, f'texts_{short}.py'))
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
T = m.T
src = json.load(open(os.path.join(ROOT, 'in', code + '.json'), encoding='utf-8'))
out, missing = [], []
for r in src:
    k = r['key']
    if k not in T:
        missing.append(k); continue
    v = T[k]
    if r['kind'] == 'email':
        body = {'subject': v[1], 'body': v[2]}
    elif r['kind'] == 'sms':
        body = {'body': v[1]}
    else:
        body = {'replies': v[1]}
    out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': k, 'title': v[0], 'body': body})
extra = set(T) - {r['key'] for r in src}
if missing or extra:
    sys.exit(f'missing {missing} extra {sorted(extra)}')
json.dump(out, open(os.path.join(ROOT, 'out', code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
print('wrote', len(out))
