import json,sys,os,glob
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
D='C:/Users/usman/.claude/projects/C--Users-usman-Documents-ALLAH-KAREEM/7fccdc00-2d8f-4d32-af0c-eb17dfa522e5/tool-results/'
for f in ['mcp-50def103-f401-461e-bb90-d1515e87393a-execute_sql-1795418101758-jhj19r.txt','mcp-50def103-f401-461e-bb90-d1515e87393a-execute_sql-1795418109765-bg09zv.txt']:
    t=open(D+f,encoding='utf-8').read()
    try: t=json.loads(t)
    except: pass
    if isinstance(t,list): t=''.join(x.get('text','') for x in t)
    if isinstance(t,dict): t=t['result']
    e=t.rindex('</untrusted-data'); i=t.rindex('<untrusted-data',0,e); s=t[t.index('>',i)+1:e].strip()
    for r in json.loads(s):
        json.dump(r['inp'],open(os.path.join(ROOT,'in',r['c']+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
        print(r['c'],len(r['inp']))
