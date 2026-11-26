"""Emit out/<code>.json from a hand-written per-trade file w_<slug>.py (dict W: key -> tuple).
Email: (title, subject, body). SMS: (title, body). Canned: (title, [replies]).
Rows are matched to the input by key; nothing is generated from shared frames."""
import json, os, sys, importlib, hashlib
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
G = 'information_9.it_infrastructure.'


def pg_text(v):
    """jsonb::text rendering (keys sorted by length then bytes)."""
    if isinstance(v, dict):
        ks = sorted(v, key=lambda k: (len(k.encode()), k.encode()))
        return '{' + ', '.join(json.dumps(k, ensure_ascii=False) + ': ' + pg_text(v[k]) for k in ks) + '}'
    if isinstance(v, list):
        return '[' + ', '.join(pg_text(x) for x in v) + ']'
    return json.dumps(v, ensure_ascii=False)


for slug in sys.argv[1:]:
    code = G + slug
    W = importlib.import_module('w_' + slug).W
    src = json.load(open(os.path.join(ROOT, 'in', code + '.json'), encoding='utf-8'))
    out = []
    for r in src:
        t = W.pop(r['key'])
        if r['kind'] == 'email':
            b = {'subject': t[1], 'body': t[2]}
        elif r['kind'] == 'sms':
            b = {'body': t[1]}
        else:
            b = {'replies': t[1]}
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': t[0], 'body': b})
    assert not W, ('extra', list(W))
    p = os.path.join(ROOT, 'out', code + '.json')
    json.dump(out, open(p, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    j = json.dumps(out, ensure_ascii=True, separators=(',', ':'))
    assert '$tpl$' not in j
    open(os.path.join(HERE, 'load_' + slug + '.sql'), 'w', encoding='utf-8').write(
        "select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb);" % (code, j))
    rows = sorted(out, key=lambda r: (r['module_key'], r['kind'], r['key']))
    h = hashlib.md5(''.join(r['module_key'] + '|' + r['kind'] + '|' + r['key'] + '|' + r['title'] + '|' + pg_text(r['body']) for r in rows).encode()).hexdigest()
    print(slug, len(out), 'hash', h)
