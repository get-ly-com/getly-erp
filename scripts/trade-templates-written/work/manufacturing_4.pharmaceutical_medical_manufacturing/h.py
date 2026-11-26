import json,hashlib,os,sys
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
G='manufacturing_4.pharmaceutical_medical_manufacturing.'
def jt(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+jt(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(jt(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
d=sys.argv[1]
for f in sorted(os.listdir(os.path.join(ROOT,d))):
    if f.startswith(G): print(f[len(G):-5], hashlib.md5(jt(json.load(open(os.path.join(ROOT,d,f),encoding='utf-8'))).encode()).hexdigest())
