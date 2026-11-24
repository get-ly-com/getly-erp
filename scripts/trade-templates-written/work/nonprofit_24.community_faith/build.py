"""python build.py <short>: texts_<short>.py -> out/<code>.json"""
import json, os, sys, importlib.util
H=os.path.dirname(os.path.abspath(__file__)); R=os.path.join(H,'..','..')
s=sys.argv[1]; code='nonprofit_24.community_faith.'+s
sp=importlib.util.spec_from_file_location('t',os.path.join(H,f'texts_{s}.py')); m=importlib.util.module_from_spec(sp); sp.loader.exec_module(m); T=m.T
src=json.load(open(os.path.join(R,'in',code+'.json'),encoding='utf-8'))
out=[]; miss=[]
for r in src:
    k=r['key']
    if k not in T: miss.append(k); continue
    v=T[k]
    b={'subject':v[1],'body':v[2]} if r['kind']=='email' else ({'body':v[1]} if r['kind']=='sms' else {'replies':v[1]})
    out.append({'module_key':r['module_key'],'kind':r['kind'],'key':k,'title':v[0],'body':b})
extra=set(T)-{r['key'] for r in src}
if miss or extra: sys.exit(f'missing {miss} extra {extra}')
json.dump(out,open(os.path.join(R,'out',code+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
print('wrote',len(out))
