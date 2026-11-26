import json, os, sys, hashlib
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
def pg(v):
    if isinstance(v, dict):
        ks = sorted(v, key=lambda k: (len(k.encode()), k.encode()))
        return '{' + ', '.join(json.dumps(k, ensure_ascii=False) + ': ' + pg(v[k]) for k in ks) + '}'
    if isinstance(v, list): return '[' + ', '.join(pg(x) for x in v) + ']'
    return json.dumps(v, ensure_ascii=False)
for slug in sys.argv[1:]:
    d = json.load(open(os.path.join(ROOT, 'out', 'information_9.cloud_computing.' + slug + '.json'), encoding='utf-8'))
    d.sort(key=lambda r: (r['module_key'].encode(), r['kind'].encode(), r['key'].encode()))
    s = '|'.join(r['module_key'] + r['kind'] + r['key'] + r['title'] + pg(r['body']) for r in d)
    print(slug, len(d), hashlib.md5(s.encode()).hexdigest())
