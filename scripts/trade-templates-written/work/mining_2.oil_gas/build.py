import json, os, sys, importlib.util, hashlib
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
G = 'mining_2.oil_gas.'
for short in sys.argv[1:]:
    code = G + short
    spec = importlib.util.spec_from_file_location('t', os.path.join(HERE, 't_' + short + '.py'))
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    T = m.T
    src = json.load(open(os.path.join(ROOT, 'in', code + '.json'), encoding='utf-8'))
    out = []
    for r in src:
        v = T[r['key']]
        if r['kind'] == 'email':
            if r['key'].startswith('send_'):
                fields = '\n'.join(l for l in r['body']['body'].split('\n') if '{f:' in l).replace('³', '3')
                body = {'subject': v[1], 'body': v[2] + '\n\n' + fields + '\n\n' + v[3]}
            else:
                body = {'subject': v[1], 'body': v[2]}
        elif r['kind'] == 'canned':
            body = {'replies': v[1]}
        else:
            body = {'body': v[1]}
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': v[0], 'body': body})
    extra = set(T) - {r['key'] for r in src}
    if extra: print('unused', extra)
    p = os.path.join(ROOT, 'out', code + '.json')
    json.dump(out, open(p, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    s = json.dumps(out, ensure_ascii=False)
    open(os.path.join(HERE, 'load_' + short + '.sql'), 'w', encoding='utf-8').write(
        "select core.load_written_templates('" + code + "', $tpl$" + s + "$tpl$::jsonb);")
    print(short, len(out))
