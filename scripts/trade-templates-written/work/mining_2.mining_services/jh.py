import json,hashlib,os,sys
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
def jt(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+jt(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(jt(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
def h(rows): return hashlib.md5('|'.join(sorted(jt(r) for r in rows)).encode()).hexdigest()
d=sys.argv[1]
for c in sys.argv[2:]:
    print(c,h(json.load(open(os.path.join(ROOT,d,'mining_2.mining_services.'+c+'.json'),encoding='utf-8'))))
