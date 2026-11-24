import json,re,sys
raw=json.load(open(sys.argv[1],encoding="utf-8"))["result"]
s=raw.index('[{"jsonb'); e=raw.rindex('</untrusted-data')
txt=raw[s:e].strip()
try: rows=json.loads(txt)
except Exception: rows=json.loads(json.loads('"'+txt+'"'))
obj=list(rows[0].values())[0]
cargo={(r['module_key'],r['kind'],r['key']):r for r in json.load(open('in/transportation_8.air_transportation.cargo_airlines.json',encoding='utf-8'))}
for code,arr in obj.items():
    json.dump(arr,open('in/'+code+'.json','w',encoding='utf-8'),ensure_ascii=False)
    print('==',code,len(arr))
    for r in arr:
        k=(r['module_key'],r['kind'],r['key'])
        if cargo.get(k)!=r: print(json.dumps(r,ensure_ascii=False))
