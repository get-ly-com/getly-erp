import json,sys
t=open(sys.argv[1],encoding='utf-8').read()
o=json.loads(t)
if isinstance(o,dict) and 'result' in o: t=o['result']
elif isinstance(o,list): t=o[0]['text'] if 'text' in o[0] else t
i=t.rindex('<untrusted-data',0,t.rindex('</untrusted-data')); s=t[i:]; s=s[s.index('>')+1:s.rindex('</untrusted-data')].strip()
d=list(json.loads(s)[0].values())[0]
for k,v in d.items():
    json.dump(v,open('in/%s.json'%k,'w',encoding='utf-8'),ensure_ascii=False,indent=1); print(k,len(v))
