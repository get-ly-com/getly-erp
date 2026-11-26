import json,os,sys,importlib
R=os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0,os.path.dirname(os.path.abspath(__file__)))
from common import common
T={}
for m in ['trades1','trades2','trades3']:
    try: T.update(importlib.import_module(m).T)
    except ModuleNotFoundError: pass
for s,d in T.items():
    if len(sys.argv)>1 and s not in sys.argv[1:]: continue
    c='information_9.cybersecurity.'+s
    src=json.load(open(os.path.join(R,'in',c+'.json'),encoding='utf-8'))
    rows=common(d['v'])+d['rows']
    om={(r['module_key'],r['kind'],r['key']):r for r in rows}
    out=[]
    for r in src:
        k=(r['module_key'],r['kind'],r['key'])
        if k in om: out.append(om.pop(k))
        else: print(s,'MISSING',k)
    for k in om: print(s,'EXTRA',k)
    json.dump(out,open(os.path.join(R,'out',c+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    j=json.dumps(out,ensure_ascii=True,separators=(',',':')); assert '$tpl$' not in j
    open('load_'+s+'.sql','w',encoding='utf-8').write("select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb);"%(c,j))
    print(s,len(out),len(src))
