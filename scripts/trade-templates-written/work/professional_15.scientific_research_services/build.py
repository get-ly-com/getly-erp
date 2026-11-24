import json,sys,os,importlib.util
HERE=os.path.dirname(os.path.abspath(__file__)); ROOT=os.path.dirname(os.path.dirname(HERE))
G='professional_15.scientific_research_services.'
t=sys.argv[1]
spec=importlib.util.spec_from_file_location('m',os.path.join(HERE,'t_'+t+'.py')); m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
src=json.load(open(os.path.join(ROOT,'in',G+t+'.json'),encoding='utf-8'))
out=[]
for r in src:
    v=m.T[r['key']]
    if r['kind']=='canned': b={'replies':v[1]}
    elif r['kind']=='sms': b={'body':v[1]}
    else: b={'subject':v[1],'body':v[2]}
    out.append({'module_key':r['module_key'],'kind':r['kind'],'key':r['key'],'title':v[0],'body':b})
extra=set(m.T)-{r['key'] for r in src}
if extra: print('unused',extra)
json.dump(out,open(os.path.join(ROOT,'out',G+t+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
open(os.path.join(HERE,'load_'+t+'.sql'),'w',encoding='utf-8').write("select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb)"%(G+t,json.dumps(out,ensure_ascii=False)))
print('built',len(out))
