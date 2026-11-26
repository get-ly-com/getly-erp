import json,hashlib,sys
G='marketing_17.sales_services.'
for s in sys.argv[1:]:
    d=json.load(open('out/'+G+s+'.json',encoding='utf-8'))
    d.sort(key=lambda r:(r['module_key'].encode(),r['kind'].encode(),r['key'].encode()))
    p=['~'.join([r['module_key'],r['kind'],r['key'],r['title'],r['body'].get('subject',''),r['body'].get('body',''),'|'.join(r['body'].get('replies',[]))]) for r in d]
    print(s,len(d),hashlib.md5('#'.join(p).encode()).hexdigest())
