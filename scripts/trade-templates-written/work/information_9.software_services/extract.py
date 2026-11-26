import json,sys,os
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
t=open(sys.argv[1],encoding='utf-8').read()
try: t=json.loads(t)['result']
except Exception: pass
e=t.rindex('</untrusted-data');i=t.rindex('<untrusted-data',0,e);s=t[t.index('>',i)+1:e].strip()
rows=json.loads(s)[0]['json_agg']
for r in rows:
    v=r['i']
    json.dump(v,open(os.path.join(ROOT,'in',r['c']+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(r['c'],len(v))
