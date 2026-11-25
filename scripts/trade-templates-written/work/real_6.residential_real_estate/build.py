import json, os, sys, importlib.util
HERE=os.path.dirname(os.path.abspath(__file__)); ROOT=os.path.dirname(os.path.dirname(HERE))
short=sys.argv[1]; code='real_6.residential_real_estate.'+short
spec=importlib.util.spec_from_file_location('t',os.path.join(HERE,f'texts_{short}.py')); m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m); T=m.T
src=json.load(open(os.path.join(ROOT,'in',code+'.json'),encoding='utf-8'))
out=[];miss=[]
for r in src:
    k=r['key']
    if k not in T: miss.append(k); continue
    v=T[k]
    body={'subject':v[1],'body':v[2]} if r['kind']=='email' else ({'body':v[1]} if r['kind']=='sms' else {'replies':v[1]})
    out.append({'module_key':r['module_key'],'kind':r['kind'],'key':k,'title':v[0],'body':body})
extra=set(T)-{r['key'] for r in src}
if miss or extra: sys.exit(f'missing {miss} extra {sorted(extra)}')
json.dump(out,open(os.path.join(ROOT,'out',code+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
print('wrote',len(out))
