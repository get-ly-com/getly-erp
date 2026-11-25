import json,sys,os
raw=open(sys.argv[1],encoding='utf-8').read()
outer=json.loads(raw)
s=outer['result']; a=s.index('['); b=s.rindex(']')
rows=json.loads(s[a:b+1])
av=json.load(open('in/specialized_26.future_mobility.autonomous_vehicles.json',encoding='utf-8'))
for r in rows:
    diff={d['i']:d['e'] for d in (r['diff'] or [])}
    arr=[]
    for i in range(1,r['n']+1):
        arr.append(diff.get(i, av[i-1] if i<=len(av) else None))
    code='specialized_26.future_mobility.'+r['code']
    json.dump(arr,open('in/'+code+'.json','w',encoding='utf-8'),ensure_ascii=False)
    print(code,r['n'],len(diff),[e['key'] for e in arr])
