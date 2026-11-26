import json,sys
raw=json.loads(open(sys.argv[1],encoding='utf-8').read())['result']
s=raw.index('>\n[')+2; e=raw.index('</untrusted')
rows=json.loads(raw[s:e])
for r in rows:
    if r['j'] is None or r['code'].startswith('zz'): continue
    code='telecommunications_10.advertising_technology.'+r['code']
    arr=json.loads(r['j'])
    json.dump(arr,open('../../in/'+code+'.json','w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(code,len(arr))
