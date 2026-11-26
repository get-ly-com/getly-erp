import json, sys, os
from pgjson import md5
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
cmd, code = sys.argv[1], sys.argv[2]
d = json.load(open(os.path.join(ROOT, 'out', code + '.json'), encoding='utf-8'))
if cmd == 'sql':
    s = json.dumps(d, ensure_ascii=False)
    assert '$tpl$' not in s
    open(code + '.sql', 'w', encoding='utf-8').write("select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb)" % (code, s))
    print(len(d), 'rows')
elif cmd == 'hash':
    d = sorted(d, key=lambda r: (r['module_key'], r['kind'], r['key']))
    print(len(d), md5([{'title': r['title'], 'body': r['body']} for r in d]))
