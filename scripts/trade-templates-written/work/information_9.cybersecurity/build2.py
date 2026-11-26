"""Pack one hand-written trade file (w_<slug>.py, dict D keyed by template key) into out/<code>.json.
No text is generated here: module_key and kind come from the input, every title and sentence from D."""
import json, os, sys, importlib, hashlib
HERE = os.path.dirname(os.path.abspath(__file__))
R = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
for slug in sys.argv[1:]:
    code = 'information_9.cybersecurity.' + slug
    D = importlib.import_module('w_' + slug).D
    src = json.load(open(os.path.join(R, 'in', code + '.json'), encoding='utf-8'))
    out = []
    for r in src:
        v = D.pop(r['key'])
        if r['kind'] == 'email':
            t, s, b = v; body = {'subject': s, 'body': b.strip('\n')}
        elif r['kind'] == 'sms':
            t, b = v; body = {'body': b}
        else:
            t, rep = v; body = {'replies': rep}
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': t, 'body': body})
    assert not D, ('extra keys', list(D))
    p = os.path.join(R, 'out', code + '.json')
    json.dump(out, open(p, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    j = json.dumps(out, ensure_ascii=True, separators=(',', ':'))
    assert '$tpl$' not in j
    open(os.path.join(HERE, 'load_' + slug + '.sql'), 'w', encoding='utf-8').write(
        "select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb);" % (code, j))
    print(slug, len(out), hashlib.md5(json.dumps(out, sort_keys=True, ensure_ascii=False).encode()).hexdigest())
