import json,re,sys
raw=json.load(open(sys.argv[1],encoding="utf-8"))["result"]
m=re.search(r"\n<untrusted-data-[^>]+>\s*(.*?)\s*</untrusted-data",raw,re.S)
s=m.group(1)
try: d=json.loads(s)
except Exception: raise
j=d[0]['j']
base=j['transportation_8.courier_delivery.parcel_delivery']
for code,rows in j.items():
    json.dump(rows,open(f'in/{code}.json','w',encoding='utf-8'),ensure_ascii=False,indent=1)
    if code.endswith('parcel_delivery'): continue
    bm={(r['module_key'],r['key']):r for r in base}
    print('=====',code,len(rows))
    for r in rows:
        b=bm.get((r['module_key'],r['key']))
        if b!=r: print(json.dumps(r,ensure_ascii=False))
