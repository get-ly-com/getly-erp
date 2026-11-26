import json,hashlib,os,sys
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
G='manufacturing_4.pharmaceutical_medical_manufacturing.'
exec(open(os.path.join(os.path.dirname(os.path.abspath(__file__)),'h.py')).read().split('d=sys.argv')[0])
for s in sys.argv[1:]:
    rows=json.load(open(os.path.join(ROOT,'out',G+s+'.json'),encoding='utf-8'))
    rows.sort(key=lambda r:(r['module_key']+'|'+r['kind']+'|'+r['key']).encode())
    t='\n'.join(r['module_key']+'|'+r['kind']+'|'+r['key']+'|'+r['title']+'|'+jt(r['body']) for r in rows)
    print(s,hashlib.md5(t.encode()).hexdigest())
