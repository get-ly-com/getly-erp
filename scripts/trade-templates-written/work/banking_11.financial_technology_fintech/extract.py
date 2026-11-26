import json,os
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
f='C:/Users/usman/.claude/projects/C--Users-usman-Documents-ALLAH-KAREEM/d8c667b8-0c04-4c91-a139-04a3ef0cd72f/tool-results/mcp-82858458-433d-4639-a3d5-4248a06c5746-execute_sql-1795421005394-9dxuey.txt'
t=open(f,encoding='utf-8').read()
try: t=json.loads(t)
except: pass
if isinstance(t,list): t=''.join(x.get('text','') for x in t)
if isinstance(t,dict): t=t['result']
e=t.rindex('</untrusted-data'); i=t.rindex('<untrusted-data',0,e); s=t[t.index('>',i)+1:e].strip()
rows=json.loads(s)[0]['jsonb_agg']
for r in rows:
    json.dump(r['inp'],open(os.path.join(ROOT,'in',r['c']+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(r['c'],len(r['inp']))
