"""Build out/<code>.json from t_<short>.py (dict T: key -> (title, subject, body) | (title, body) | (title, [replies])).
Usage: python build.py <short>...  Also writes <short>.min.json for loading."""
import json, os, sys, importlib.util
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.join(HERE, '..', '..')
P = 'marketing_17.market_intelligence.'
for short in sys.argv[1:]:
    sp = importlib.util.spec_from_file_location('t', os.path.join(HERE, f't_{short}.py')); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m); T = m.T
    src = json.load(open(os.path.join(ROOT, 'in', P + short + '.json'), encoding='utf-8'))
    out, missing = [], []
    for r in src:
        k = r['key']
        if k not in T: missing.append(k); continue
        v = T[k]
        body = {'subject': v[1], 'body': v[2]} if r['kind'] == 'email' else ({'body': v[1]} if r['kind'] == 'sms' else {'replies': v[1]})
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': k, 'title': v[0], 'body': body})
    extra = set(T) - {r['key'] for r in src}
    if missing or extra: print(short, 'missing', missing, 'extra', sorted(extra)); continue
    json.dump(out, open(os.path.join(ROOT, 'out', P + short + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    s = json.dumps(out, ensure_ascii=False)
    assert '$tpl$' not in s
    open(os.path.join(HERE, short + '.min.json'), 'w', encoding='utf-8').write(s)
    print(short, 'wrote', len(out))
