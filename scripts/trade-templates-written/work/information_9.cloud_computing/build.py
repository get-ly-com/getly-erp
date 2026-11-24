"""Assemble out/<code>.json from a hand-written trade file t_<slug>.py (ROWS: key -> texts).
email: (title, subject, body); sms: (title, body); canned: (title, [replies])."""
import json, os, sys, importlib
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
slug = sys.argv[1]; code = 'information_9.cloud_computing.' + slug
R = importlib.import_module('t_' + slug).ROWS
src = json.load(open(os.path.join(ROOT, 'in', code + '.json'), encoding='utf-8'))
keys = [r['key'] for r in src]; assert len(keys) == len(set(keys))
assert not set(R) - set(keys), set(R) - set(keys)
out = []
for r in src:
    v = R[r['key']]
    if r['kind'] == 'email': body = {'subject': v[1], 'body': v[2]}
    elif r['kind'] == 'sms': body = {'body': v[1]}
    else: body = {'replies': v[1]}
    out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': v[0], 'body': body})
json.dump(out, open(os.path.join(ROOT, 'out', code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
print(code, len(out))
