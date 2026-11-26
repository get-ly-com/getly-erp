import json, os, sys, importlib.util, subprocess
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
for code in sys.argv[1:]:
    short = code.split('.')[-1]
    spec = importlib.util.spec_from_file_location('t', os.path.join(HERE, 't_' + short + '.py'))
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    T = m.T
    src = json.load(open(os.path.join(ROOT, 'in', code + '.json'), encoding='utf-8'))
    out = []; miss=[]
    for r in src:
        if r['key'] not in T: miss.append(r['key']); continue
        v = T[r['key']]
        if r['kind'] == 'email': body = {'subject': v[1], 'body': v[2]}
        elif r['kind'] == 'canned': body = {'replies': v[1]}
        else: body = {'body': v[1]}
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': v[0], 'body': body})
    if miss: print('MISSING', miss); continue
    extra = set(T) - {r['key'] for r in src}
    if extra: print('unused', extra)
    json.dump(out, open(os.path.join(ROOT, 'out', code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    subprocess.run([sys.executable, os.path.join(ROOT, 'check.py'), code])
    print(len(out), 'rows')
