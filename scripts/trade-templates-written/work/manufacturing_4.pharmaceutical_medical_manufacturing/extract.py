import json,os,sys
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
G='manufacturing_4.pharmaceutical_medical_manufacturing.'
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
    if rows and 'trade_written_input' in rows[0]:base=rows[0]['trade_written_input']
    if rows and 'diff' in rows[0]:diff={d['c']:d for d in rows}
    if rows and 'k' in rows[0]:keys=rows
bk={r['key']:r for r in base}
for k in keys:
    c=G+k['c']; d={r['key']:r for o,r in diff[c]['diff']} if c in diff else {}
    rows=[d.get(x) or bk[x] for x in k['k'].split(',')]
    json.dump(rows,open(os.path.join(ROOT,'in',c+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(k['c'],len(rows),k['h'])
