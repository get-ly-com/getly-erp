import json,sys,hashlib
def dump(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+dump(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(dump(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
for t in sys.argv[1:]:
    rows=json.load(open('../../out/telecommunications_10.content_production.'+t+'.json',encoding='utf-8'))
    rows.sort(key=lambda r:(r['module_key'].encode(),r['kind'].encode(),r['key'].encode()))
    print(t,hashlib.md5(dump([{k:r[k] for k in ('module_key','kind','key','title','body')} for r in rows]).encode()).hexdigest())
