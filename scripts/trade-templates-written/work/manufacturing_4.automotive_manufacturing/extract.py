import json,os,sys,hashlib
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
G='manufacturing_4.automotive_manufacturing.'
def jt(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+jt(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(jt(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
def payloads():
    for line in open(sys.argv[1],encoding='utf-8'):
        try:o=json.loads(line)
        except:continue
        c=o.get('message',{}).get('content')
        if not isinstance(c,list):continue
        for x in c:
            if x.get('type')=='tool_result':
                cc=x.get('content')
                if isinstance(cc,list):cc=''.join(y.get('text','') for y in cc)
                yield cc
base=diff=None
for t in payloads():
    try:t=json.loads(t)['result']
    except:pass
    if not isinstance(t,str) or '</untrusted-data' not in t:continue
    try: e=t.rindex('</untrusted-data');i=t.rindex('<untrusted-data',0,e);s=t[t.index('>',i)+1:e].strip()
    except ValueError: continue
    try:rows=json.loads(s)
    except:continue
    if rows and 'trade_written_input' in rows[0]:
        v=rows[0]['trade_written_input']; base=json.loads(v) if isinstance(v,str) else v
    if rows and 'diff' in rows[0]:diff=rows
k=lambda r:(r['module_key'],r['kind'],r['key'])
def save(code,rows,h):
    got=hashlib.md5(jt(rows).encode()).hexdigest()
    json.dump(rows,open(os.path.join(ROOT,'in',code+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(code[len(G):],len(rows),'hash ok' if got==h else 'HASH MISMATCH '+got)
for d in diff:
    if d['code']=='base': save(G+'passenger_vehicles',base,d['h']); continue
    rows=[r for r in base if r['key'] not in d['missing']]
    dk={r['key']:r for r in d['diff']}
    rows=[dk.pop(r['key'],r) for r in rows]+list(dk.values())
    rows.sort(key=k)
    save(d['code'],rows,d['h'])
