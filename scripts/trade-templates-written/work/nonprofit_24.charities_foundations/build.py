"""python build.py <short>: texts_<short>.py -> out/<code>.json, then load_<short>.sql"""
import json, os, sys, importlib.util
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(os.path.dirname(HERE))
short = sys.argv[1]; code = 'nonprofit_24.charities_foundations.' + short
spec = importlib.util.spec_from_file_location('t', os.path.join(HERE, f'texts_{short}.py'))
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m); T = m.T
src = json.load(open(os.path.join(ROOT, 'in', code + '.json'), encoding='utf-8'))
out, missing = [], []
for r in src:
    k = r['key']
    if k not in T: missing.append(k); continue
    v = T[k]
    body = {'subject': v[1], 'body': v[2]} if r['kind'] == 'email' else ({'body': v[1]} if r['kind'] == 'sms' else {'replies': v[1]})
    out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': k, 'title': v[0], 'body': body})
extra = set(T) - {r['key'] for r in src}
if missing or extra: sys.exit(f'missing {missing} extra {sorted(extra)}')
t = json.dumps(out, ensure_ascii=False, indent=1)
open(os.path.join(ROOT, 'out', code + '.json'), 'w', encoding='utf-8').write(t)
open(os.path.join(HERE, f'load_{short}.sql'), 'w', encoding='utf-8').write("select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb)" % (code, json.dumps(out, ensure_ascii=False)))
print('wrote', len(out))
