import json,re,sys,os
t=open(sys.argv[1],encoding='utf-8').read()
o=json.loads(t)
if isinstance(o,dict) and 'result' in o: t=o['result']
i=t.rindex('<untrusted-data',0,t.rindex('</untrusted-data')); s=t[i:]; s=s[s.index('>')+1:s.rindex('</untrusted-data')].strip()
rows=json.loads(s); d=list(rows[0].values())[0]
for k,v in d.items():
    json.dump(v,open('in/healthcare_13.biotechnology_life_sciences.%s.json'%k,'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(k,len(v))
