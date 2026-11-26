import json,hashlib,sys
sys.path.insert(0,'work/real_6.hospitality_real_estate')
def jt(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+jt(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(jt(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
for t in sys.argv[1:]:
    rows=json.load(open('out/real_6.hospitality_real_estate.'+t+'.json',encoding='utf-8'))
    s=sorted(rows,key=lambda r:(r['module_key'].encode(),r['kind'].encode(),r['key'].encode()))
    print(t,len(rows),hashlib.md5('#'.join(r['module_key']+'|'+r['kind']+'|'+r['key']+'|'+r['title']+'|'+jt(r['body']) for r in s).encode()).hexdigest())
