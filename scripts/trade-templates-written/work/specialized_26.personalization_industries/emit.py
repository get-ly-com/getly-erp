"""Write out/<code>.json from a hand-written mapping {module.key: (title, subject, body) | (title, body) | (title, [replies])}."""
import json, os
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
G = 'specialized_26.personalization_industries.'

def emit(trade, m):
    code = G + trade
    src = json.load(open(os.path.join(ROOT, 'in', code + '.json'), encoding='utf-8'))
    out = []
    for r in src:
        k = r['module_key'] + '.' + r['key']
        v = m[k]
        if r['kind'] == 'email':
            body = {'subject': v[1], 'body': v[2]}
        elif r['kind'] == 'sms':
            body = {'body': v[1]}
        else:
            body = {'replies': v[1]}
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': v[0], 'body': body})
    extra = set(m) - {r['module_key'] + '.' + r['key'] for r in src}
    if extra: raise SystemExit('extra keys: %s' % extra)
    json.dump(out, open(os.path.join(ROOT, 'out', code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(code, len(out))
