import json,hashlib,sys
def enc(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+enc(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(enc(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
if __name__=="__main__":
 for p in sys.argv[1:]:
    print(p.split('/')[-1], hashlib.md5(enc(json.load(open(p,encoding='utf-8'))).encode()).hexdigest())
