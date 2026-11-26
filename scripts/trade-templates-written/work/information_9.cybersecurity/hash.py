"""Print md5 of an out file in the same form as SQL below, to compare after loading.
select md5(string_agg(module_key||'|'||kind||'|'||key||'|'||title||'|'||coalesce(body->>'subject','')||'|'||coalesce(body->>'body','')||'|'||
  coalesce((select string_agg(x,'~' order by o) from jsonb_array_elements_text(body->'replies') with ordinality t(x,o)),''),
  '#' order by module_key collate "C",kind collate "C",key collate "C")) from core.module_templates where scope='<code>';
"""
import json, os, sys, hashlib
R = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
for slug in sys.argv[1:]:
    code = 'information_9.cybersecurity.' + slug
    rows = json.load(open(os.path.join(R, 'out', code + '.json'), encoding='utf-8'))
    rows.sort(key=lambda r: (r['module_key'].encode(), r['kind'].encode(), r['key'].encode()))
    parts = []
    for r in rows:
        b = r['body']
        parts.append('|'.join([r['module_key'], r['kind'], r['key'], r['title'], b.get('subject', ''), b.get('body', ''), '~'.join(b.get('replies', []))]))
    print(slug, hashlib.md5('#'.join(parts).encode('utf-8')).hexdigest())
