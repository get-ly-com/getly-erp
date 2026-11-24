import json, os, sys
from build_in import inputs, ROOT, G
def run(t, T):
    out = []
    for r in inputs(t):
        v = T[r['key']]
        if r['kind'] == 'email': b = {'subject': v[1], 'body': v[2]}
        elif r['kind'] == 'sms': b = {'body': v[1]}
        else: b = {'replies': v[1]}
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': v[0], 'body': b})
    extra = set(T) - {r['key'] for r in inputs(t)}
    if extra: print('unused', extra)
    json.dump(out, open(os.path.join(ROOT, 'out', G + t + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(t, len(out))
