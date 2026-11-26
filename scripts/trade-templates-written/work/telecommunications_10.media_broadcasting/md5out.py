import json,hashlib,sys
def ser(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+ser(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(ser(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
G='telecommunications_10.media_broadcasting.'
for t in sys.argv[1:]:
    print(t, hashlib.md5(ser(json.load(open('out/'+G+t+'.json',encoding='utf-8'))).encode()).hexdigest())
