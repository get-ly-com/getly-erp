import json, os, sys, importlib.util
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
G = 'hospitality_18.entertainment_recreation.'
def S(title, subject, intro, fields, outro, sign='{company}'):
    return (title, subject, "Hello {name},\n\n" + intro + "\n\n" + "\n".join(fields) + "\n\n" + outro + "\n\n" + sign)
for short in sys.argv[1:]:
    code = G + short
    spec = importlib.util.spec_from_file_location('t', os.path.join(HERE, 't_' + short + '.py'))
    m = importlib.util.module_from_spec(spec); m.S = S; spec.loader.exec_module(m)
    T = m.T
    src = json.load(open(os.path.join(ROOT, 'in', code + '.json'), encoding='utf-8'))
    out = []
    for r in src:
        v = T[r['key']]
        if r['kind'] == 'email': body = {'subject': v[1], 'body': v[2]}
        elif r['kind'] == 'canned': body = {'replies': v[1]}
        else: body = {'body': v[1]}
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': v[0], 'body': body})
    extra = set(T) - {r['key'] for r in src}
    if extra: print('unused', extra)
    json.dump(out, open(os.path.join(ROOT, 'out', code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(short, len(out))
