import json,os,sys
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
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
    if rows and 'trade_written_input' in rows[0]:base=rows[0]['trade_written_input']
    if rows and 'diff' in rows[0]:diff=rows
K=lambda r:(r['module_key'],r['kind'],r['key'])
for d in diff:
    dk={K(r) for o,r in d['diff']}
    pos={o:r for o,r in d['diff']}
    pool=[r for r in base if K(r) not in dk]
    # drop extra base rows: remove supply_chain pack_message first if too many
    extra=len(pool)+len(pos)-d['n']
    if extra>0: pool=[r for r in pool if K(r)!=('supply_chain','sms','pack_message')]
    rows=[];it=iter(pool)
    for o in range(1,d['n']+1): rows.append(pos[o] if o in pos else next(it))
    assert next(it,None) is None, d['c']
    json.dump(rows,open(os.path.join(ROOT,'in',d['c']+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(d['c'],len(rows))
