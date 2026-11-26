import json,hashlib,os,sys
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
G='manufacturing_4.electronics_electrical_manufacturing.'
def jt(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+jt(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(jt(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
for f in sorted(os.listdir(os.path.join(ROOT,'out'))):
    if not f.startswith(G): continue
    rows=json.load(open(os.path.join(ROOT,'out',f),encoding='utf-8'))
    rows.sort(key=lambda r:(r['module_key'].encode(),r['kind'].encode(),r['key'].encode()))
    s='\n'.join('|'.join([r['module_key'],r['kind'],r['key'],r['title'],jt(r['body'])]) for r in rows)
    print(f[len(G):-5],hashlib.md5(s.encode()).hexdigest())
