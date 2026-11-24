import json,os,sys,re
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
G='manufacturing_4.electronics_electrical_manufacturing.'
def unwrap(t):
    e=t.rindex('</untrusted-data');i=t.rindex('<untrusted-data',0,e);return json.loads(t[t.index('>',i)+1:e].strip())
base=None;KH={}
from hashlib import md5
def jt(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+jt(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(jt(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
for line in open(sys.argv[1],encoding='utf-8'):
    if 'send_foundry_customer_agreements' not in line: continue
    if 'f11c875598a3' in line:
        o=json.loads(line)
        for x in o['message']['content']:
            if x.get('type')=='tool_result':
                cc=x['content']; cc=''.join(y.get('text','') for y in cc) if isinstance(cc,list) else cc
                for r in unwrap(json.loads(cc)['result']): KH[r['c']]=(r['k'],r['h'])
        continue
    o=json.loads(line); c=o.get('message',{}).get('content')
    if not isinstance(c,list): continue
    for x in c:
        if x.get('type')!='tool_result': continue
        cc=x.get('content')
        if isinstance(cc,list): cc=''.join(y.get('text','') for y in cc)
        try: t=json.loads(cc)['result']; rows=unwrap(t)
        except Exception: continue
        if rows and 'trade_written_input' in rows[0] and base is None:
            v=rows[0]['trade_written_input']; base=json.loads(v) if isinstance(v,str) else v
p=json.load(open(sys.argv[2],encoding='utf-8'))
diff=unwrap(json.loads(p[0]['text'])['result'])
assert md5(jt(base).encode()).hexdigest()==KH['semiconductor_manufacturing'][1]
json.dump(base,open(os.path.join(ROOT,'in',G+'semiconductor_manufacturing.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
for d in diff:
    dm={r['key']:r for o,r in d['diff']}; bm={r['key']:r for r in base}
    short=d['c'][len(G):]
    rows=[dm.get(k) or bm[k] for k in KH[short][0]]
    assert len(rows)==d['n']
    assert md5(jt(rows).encode()).hexdigest()==KH[short][1],short
    json.dump(rows,open(os.path.join(ROOT,'in',d['c']+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(d['c'][len(G):],len(rows),[r['key'] for o,r in d['diff']])
