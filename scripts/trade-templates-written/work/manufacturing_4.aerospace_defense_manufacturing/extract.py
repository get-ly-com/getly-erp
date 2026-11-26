import json,os,sys
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
G='manufacturing_4.aerospace_defense_manufacturing.'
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
miss={'drones':{7,12,13,14,15,17},'avionics':{7,12,13,14,15,17},'defense_electronics':{7,12,13,14,15,17},'radar_systems':{7,12,13,14,15,17}}
json.dump(base,open(os.path.join(ROOT,'in',G+'aircraft_manufacturing.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
for d in diff:
    s=d['code'][len(G):]
    m=miss.get(s,{7,12,13,14,17})
    rows=[r for i,r in enumerate(base,1) if i not in m]
    for o,r in sorted(d['diff'],key=lambda x:x[0]):rows.insert(o-1,r)
    assert len(rows)==d['n'],d['code']
    json.dump(rows,open(os.path.join(ROOT,'in',d['code']+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(s,len(rows),[r['key'] for r in rows if r['key'].startswith('send_')])
