import json,hashlib,sys,os
ROOT=os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
for t in sys.argv[1:]:
    d=json.load(open(os.path.join(ROOT,'out','real_6.facilities_management.'+t+'.json'),encoding='utf-8'))
    d.sort(key=lambda r:(r['module_key'].encode(),r['kind'].encode(),r['key'].encode()))
    s='~'.join('|'.join([r['module_key'],r['key'],r['title'],r['body'].get('subject',''),r['body'].get('body',''),'#'.join(r['body'].get('replies',[]))]) for r in d)
    print(t,hashlib.md5(s.encode()).hexdigest())
