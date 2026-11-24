import json,sys,hashlib
def leaf(r):
    b=r['body']; parts=[r['module_key'],r['kind'],r['key'],r['title']]
    if 'subject' in b: parts.append(b['subject'])
    if 'body' in b: parts.append(b['body'])
    if 'replies' in b: parts+=b['replies']
    return '|'.join(parts)
for p in sys.argv[1:]:
    d=json.load(open(p,encoding='utf-8'))
    print(p.split('/')[-1], hashlib.md5('#'.join(leaf(r) for r in d).encode()).hexdigest(), len(d))
