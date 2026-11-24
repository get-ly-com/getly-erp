import json,os,hashlib
H=os.path.dirname(os.path.abspath(__file__));ROOT=os.path.dirname(os.path.dirname(H))
G='manufacturing_4.chemical_manufacturing.'
def jt(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+jt(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(jt(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
base=json.load(open(os.path.join(H,'base.json'),encoding='utf-8'))
D=json.load(open(os.path.join(H,'diffs.json'),encoding='utf-8'))
for s,(seq,h,d) in D.items():
    it=iter(d);rows=[next(it) if x=='d' else base[int(x)-1] for x in seq.split(',')]
    ok=hashlib.md5(jt(rows).encode()).hexdigest()==h
    print(s,len(rows),'hash ok' if ok else 'HASH MISMATCH')
    if ok: json.dump(rows,open(os.path.join(ROOT,'in',G+s+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
