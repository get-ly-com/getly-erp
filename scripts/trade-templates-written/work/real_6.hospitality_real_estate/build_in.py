import json,hashlib
W='work/real_6.hospitality_real_estate/'
base={(r['module_key'],r['key']):r for r in json.load(open(W+'base_hotels.json',encoding='utf-8'))}
d=json.load(open(W+'diffs.json',encoding='utf-8'))
def jt(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+jt(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(jt(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
for t,o in d['order'].items():
    df={(r['module_key'],r['key']):r for r in d['diff'].get(t,[])}
    rows=[df.get(tuple(x.split('/')),base.get(tuple(x.split('/')))) for x in o.split()]
    assert all(rows),t
    code='real_6.hospitality_real_estate.'+t
    json.dump(rows,open('in/'+code+'.json','w',encoding='utf-8'),ensure_ascii=False)
    print(t,len(rows),hashlib.md5(jt(rows).encode()).hexdigest())
