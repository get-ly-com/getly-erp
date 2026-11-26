import json, os, sys, importlib
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '..', '..'))
sys.path.insert(0, HERE)
P = 'professional_15.architecture_design.'

def build(t):
    W = importlib.import_module('texts_' + t).W
    src = json.load(open(os.path.join(ROOT, 'in', P + t + '.json'), encoding='utf-8'))
    out, missing = [], []
    for r in src:
        k = r['key'] if r['key'] in W else (r['module_key'] + ':' + r['key'])
        if k not in W: missing.append(r['key']); continue
        v = W[k]
        if r['kind'] == 'email': body = {'subject': v[1], 'body': v[2]}
        elif r['kind'] == 'sms': body = {'body': v[1]}
        else: body = {'replies': v[1]}
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': v[0], 'body': body})
    if missing: print(t, 'MISSING', missing); return
    json.dump(out, open(os.path.join(ROOT, 'out', P + t + '.json'), 'w', encoding='utf-8'), ensure_ascii=False)
    print(t, len(out))

for t in sys.argv[1:]: build(t)
