import json,os,sys
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
G='manufacturing_4.food_beverage_manufacturing.'
def unwrap(t):
    try:t=json.loads(t)['result']
    except Exception:pass
    e=t.rindex('</untrusted-data');i=t.rindex('<untrusted-data',0,e);return json.loads(t[t.index('>',i)+1:e].strip())
base=None
for line in open(sys.argv[1],encoding='utf-8'):
    try:o=json.loads(line)
    except:continue
    c=o.get('message',{}).get('content')
    if not isinstance(c,list):continue
    for x in c:
        if x.get('type')=='tool_result':
            cc=x.get('content')
            if isinstance(cc,list):cc=''.join(y.get('text','') for y in cc)
            if isinstance(cc,str) and "trade_written_input" in cc and "send_poultry_supply" in cc and "56,434" not in cc:
                base=unwrap(cc)[0]['trade_written_input']
if isinstance(base,str):base=json.loads(base)
json.dump(base,open(os.path.join(ROOT,'in',G+'poultry_processing.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
print('poultry',len(base))
raw=open(sys.argv[2],encoding='utf-8').read()
rows=unwrap(raw)
for d in rows:
    diff=d['diff'] or []
    dk={r['key'] for o,r in diff}
    out=[r for r in base]
    # positions: build by ordinal
    n=d['n']; res=[None]*n
    for o,r in diff: res[o-1]=r
    common=[r for r in base]
    # fill remaining slots with base rows in order, skipping base rows replaced (same key)
    rem=[r for r in base if r['key'] not in dk] if True else []
    it=iter(rem)
    for i in range(n):
        if res[i] is None: res[i]=next(it)
    json.dump(res,open(os.path.join(ROOT,'in',d['c']+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(d['c'][len(G):],n,len(diff),sorted(dk))
