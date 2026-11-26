import json,hashlib,sys,os
def jb(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+jb(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(jb(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
d=sys.argv[1]
for f in sorted(os.listdir(d)):
    if 'engineering_technical_consulting' not in f: continue
    rows=json.load(open(os.path.join(d,f),encoding='utf-8'))
    print(f.split('.')[2], hashlib.md5(''.join(sorted(jb(r) for r in rows)).encode()).hexdigest())
