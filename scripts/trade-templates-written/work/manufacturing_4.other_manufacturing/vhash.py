import json,hashlib,os,sys
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
G='manufacturing_4.other_manufacturing.'
def jt(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+jt(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(jt(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
for s in sys.argv[1:]:
    rows=json.load(open(os.path.join(ROOT,'out',G+s+'.json'),encoding='utf-8'))
    rows.sort(key=lambda r:(r['module_key'].encode(),r['kind'].encode(),r['key'].encode()))
    t='\n'.join(r['module_key']+'|'+r['kind']+'|'+r['key']+'|'+r['title']+'|'+jt(r['body']) for r in rows)
    print(s,hashlib.md5(t.encode()).hexdigest())
