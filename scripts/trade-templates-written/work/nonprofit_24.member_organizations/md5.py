import json,hashlib,sys,os
d=sys.argv[1]
for s in ['professional_associations','trade_associations','chambers_of_commerce','labor_unions','cooperatives']:
  p=d+'/nonprofit_24.member_organizations.'+s+'.json'
  if not os.path.exists(p): continue
  rows=json.load(open(p,encoding='utf-8'))
  parts=[]
  for e in rows:
    b=e['body']; v=[e['module_key'],e['kind'],e['key'],e['title'],b.get('subject'),b.get('body'),json.dumps(b['replies'],ensure_ascii=False) if 'replies' in b else None]
    parts.append('|'.join(x for x in v if x is not None))
  print(s,hashlib.md5('#'.join(parts).encode()).hexdigest())
