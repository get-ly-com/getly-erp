import json,hashlib,os,sys
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
def jt(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+jt(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(jt(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
for c in sys.argv[1:]:
    o=sorted(json.load(open(os.path.join(ROOT,'out',c+'.json'),encoding='utf-8')),key=lambda r:(r['module_key']+'|'+r['kind']+'|'+r['key']).encode())
    s='\n'.join(r['module_key']+'|'+r['kind']+'|'+r['key']+'|'+r['title']+'|'+jt(r['body']) for r in o)
    print(c.split('.')[-1],len(o),hashlib.md5(s.encode()).hexdigest())
