import json,sys
raw=json.load(open(sys.argv[1],encoding='utf-8'))['result']
s=raw[raw.index('\n['):raw.rindex('</untrusted-data')].strip()
data=json.loads(s)
base={r['key']:r for r in json.load(open('in/environmental_22.waste_management.municipal_waste_collection.json',encoding='utf-8'))}
for row in data:
    rows=[base[x] if isinstance(x,str) else x for x in row['r']]
    code='environmental_22.waste_management.'+row['c']
    json.dump(rows,open('in/'+code+'.json','w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(code,len(rows),[x if isinstance(x,str) else '*'+x['key'] for x in row['r']])
