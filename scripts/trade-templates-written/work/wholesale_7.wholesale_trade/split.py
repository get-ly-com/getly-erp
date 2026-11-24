import json,re,sys
res=json.load(open(sys.argv[1],encoding='utf-8'))['result']
m=re.search(r'(\[\{"code".*\}\])\s*</untrusted',res,re.S)
rows=json.loads(m.group(1))
base=None
for r in rows:
    arr=json.loads(r['t'])
    json.dump(arr,open('in/'+r['code']+'.json','w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(r['code'],len(arr))
    if base is None: base={(x['module_key'],x['kind'],x['key']):x for x in arr}; continue
    for x in arr:
        k=(x['module_key'],x['kind'],x['key'])
        if base.get(k)!=x: print('  DIFF',k)
