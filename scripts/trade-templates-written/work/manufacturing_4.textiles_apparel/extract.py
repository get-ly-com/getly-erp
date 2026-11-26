import json,os,sys
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
G='manufacturing_4.textiles_apparel.'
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
    if rows and 'trade_written_input' in rows[0]:base=json.loads(rows[0]['trade_written_input'])
    if rows and 'diff' in rows[0]:diff=rows
spec={'trade_faq','send_brand_vendor_agreements','send_textile_buyer_claims','trade_welcome'}
json.dump(base,open(os.path.join(ROOT,'in',G+'textile_manufacturing.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
common=[r for r in base if r['key'] not in spec]
for d in diff:
    rows=list(common)
    for o,r in sorted(d['diff']):rows.insert(o-1,r)
    assert len(rows)==d['n'],d['c']
    json.dump(rows,open(os.path.join(ROOT,'in',d['c']+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(d['c'],len(rows))
