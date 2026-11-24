import json,sys
raw=json.load(open(sys.argv[1],encoding="utf-8"))["result"]
a=raw.index('\n[',raw.index('<untrusted-data')); s=raw[a:raw.rindex('</untrusted-data')].strip()
rows=json.loads(s); arr=list(rows[0].values())[0]
IN='../../in/'
base=None
for t in arr:
    json.dump(t['data'],open(IN+t['code']+'.json','w',encoding='utf-8'),ensure_ascii=False)
    print(t['code'],len(t['data']),t['md5'])
    if base is None: base={(r['module_key'],r['key']):r for r in t['data']}; continue
    for r in t['data']:
        k=(r['module_key'],r['key'])
        if base.get(k)!=r: print('  DIFF',json.dumps(r,ensure_ascii=False))
    ks={(r['module_key'],r['key']) for r in t['data']}
    print('  missing',set(base)-ks)
