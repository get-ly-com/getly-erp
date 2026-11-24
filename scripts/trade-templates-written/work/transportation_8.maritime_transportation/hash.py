import json,hashlib,sys,os
def j(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+j(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(j(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
d=sys.argv[1]
for f in sorted(os.listdir(d)):
    if 'maritime' in f: print(f.split('.')[-2], hashlib.md5(j(json.load(open(os.path.join(d,f),encoding='utf-8'))).encode()).hexdigest())
