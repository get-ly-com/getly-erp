import json, hashlib
def jb(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+jb(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(jb(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
def h(rows): return hashlib.md5('|'.join(sorted((jb(r) for r in rows),key=lambda s:s.encode())).encode()).hexdigest()
