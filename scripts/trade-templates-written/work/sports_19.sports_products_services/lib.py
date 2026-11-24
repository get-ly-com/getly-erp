import json, os, sys
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..')
P = 'sports_19.sports_products_services.'
def E(t, s, b): return t, {'body': b, 'subject': s}
def S(t, b): return t, {'body': b}
def C(t, r): return t, {'replies': r}
def write(code, T):
    src = json.load(open(os.path.join(ROOT, 'in', P + code + '.json'), encoding='utf-8'))
    out = []
    for r in src:
        k = r['module_key'] + '/' + r['key']
        t, b = T.pop(k)
        out.append({'key': r['key'], 'body': b, 'kind': r['kind'], 'title': t, 'module_key': r['module_key']})
    assert not T, T.keys()
    json.dump(out, open(os.path.join(ROOT, 'out', P + code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(code, len(out))
