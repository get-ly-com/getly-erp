import json,hashlib,sys,os
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
def jb(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+jb(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(jb(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
d=sys.argv[1]
for c in sys.argv[2:]:
    rows=json.load(open(os.path.join(ROOT,d,'marketing_17.public_relations.'+c+'.json'),encoding='utf-8'))
    s=''.join(sorted(hashlib.md5((r['module_key']+'|'+r['key']+'|'+r['title']+'|'+jb(r['body'])).encode()).hexdigest() for r in rows))
    print(c,len(rows),hashlib.md5(s.encode()).hexdigest())
