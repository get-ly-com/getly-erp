import json, os, sys, importlib
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
G = 'professional_15.engineering_technical_consulting.'
sys.path.insert(0, HERE)
for t in sys.argv[1:]:
    T = importlib.import_module('t_' + t).T
    src = json.load(open(os.path.join(ROOT, 'in', G + t + '.json'), encoding='utf-8'))
    out = []
    for r in src:
        v = T[r['key']]
        if r['kind'] == 'email': body = {'subject': v[1], 'body': v[2]}
        elif r['kind'] == 'sms': body = {'body': v[1]}
        else: body = {'replies': v[1]}
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': v[0], 'body': body})
    extra = set(T) - {r['key'] for r in src}
    if extra: print(t, 'extra keys', extra)
    json.dump(out, open(os.path.join(ROOT, 'out', G + t + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(t, len(out))
