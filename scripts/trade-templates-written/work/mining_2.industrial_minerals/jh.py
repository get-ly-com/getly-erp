import json,sys,hashlib,os
def jt(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+jt(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(jt(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
d=sys.argv[1]
for c in sys.argv[2:]:
    p=os.path.join(d,'mining_2.industrial_minerals.'+c+'.json')
    if not os.path.exists(p): print(c,'none'); continue
    a=json.load(open(p,encoding='utf-8'))
    print(c,hashlib.md5(jt(a).encode()).hexdigest())
