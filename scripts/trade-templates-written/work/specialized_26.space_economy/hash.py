import json,sys,hashlib
def pg(v):
    if isinstance(v,dict):
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+pg(v[k]) for k in sorted(v,key=lambda k:(len(k.encode()),k.encode())))+'}'
    if isinstance(v,list): return '['+', '.join(pg(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
rows=json.load(open(sys.argv[1],encoding='utf-8'))
for r in rows: print(r['key'], hashlib.md5(pg(r).encode()).hexdigest()[:10])
print('ALL', hashlib.md5(''.join(pg(r) for r in sorted(rows,key=lambda r:r['key'])).encode()).hexdigest())
