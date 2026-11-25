import json,os,sys
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
G='manufacturing_4.industrial_machinery.'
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
base=diff=keys=None
for t in payloads():
    try:t=json.loads(t)['result']
    except:pass
    if not isinstance(t,str) or '</untrusted-data' not in t:continue
    try: e=t.rindex('</untrusted-data');i=t.rindex('<untrusted-data',0,e);s=t[t.index('>',i)+1:e].strip()
    except ValueError: continue
    try:rows=json.loads(s)
    except:continue
    if not rows:continue
    if 'trade_written_input' in rows[0] and G in json.dumps(rows[0]) or ('trade_written_input' in rows[0] and 'dealer_and_rental' in json.dumps(rows)):base=rows[0]['trade_written_input']
    if 'diff' in rows[0] and G in rows[0]['c']:diff=rows
    if 'k' in rows[0] and 'h' in rows[0]:keys=rows
if isinstance(base,str):base=json.loads(base)
bk={r['key']:r for r in base}
dd={d['c']:{r['key']:r for _,r in d['diff']} for d in diff}
for k in keys:
    c=k['code'];m=dd.get(c,{})
    rows=[m.get(x) or bk[x] for x in k['k'].split(',')]
    json.dump(rows,open(os.path.join(ROOT,'in',c+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(c[len(G):],len(rows),k['h'])
