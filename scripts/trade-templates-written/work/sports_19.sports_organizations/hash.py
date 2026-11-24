import json,sys,hashlib
d=json.load(open('out/'+sys.argv[1]+'.json',encoding='utf-8'))
d.sort(key=lambda r:(r['module_key'],r['kind'],r['key']))
s='|'.join(r['title']+'#'+r['body'].get('subject','')+'#'+r['body'].get('body','')+'#'+'~'.join(r['body'].get('replies',[])) for r in d)
print(hashlib.md5(s.encode()).hexdigest())
