"""Build out/<code>.json from texts_<short>.py. Usage: python build.py <short>..."""
import json, os, sys, importlib.util
HERE=os.path.dirname(os.path.abspath(__file__)); ROOT=os.path.dirname(os.path.dirname(HERE))
for short in sys.argv[1:]:
    code='professional_15.consulting.'+short
    jp=os.path.join(HERE,f'texts_{short}.json')
    if os.path.exists(jp): T=json.load(open(jp,encoding='utf-8'))
    else:
        sp=importlib.util.spec_from_file_location('t',os.path.join(HERE,f'texts_{short}.py')); m=importlib.util.module_from_spec(sp); sp.loader.exec_module(m); T=m.T
    src=json.load(open(os.path.join(ROOT,'in',code+'.json'),encoding='utf-8'))
    out,missing=[],[]
    for r in src:
        k=r['key']
        if k not in T: missing.append(k); continue
        v=T[k]
        body={'subject':v[1],'body':v[2]} if r['kind']=='email' else ({'body':v[1]} if r['kind']=='sms' else {'replies':v[1]})
        out.append({'module_key':r['module_key'],'kind':r['kind'],'key':k,'title':v[0],'body':body})
    extra=set(T)-{r['key'] for r in src}
    if missing or extra: print(short,'missing',missing,'extra',sorted(extra)); continue
    json.dump(out,open(os.path.join(ROOT,'out',code+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(short,'wrote',len(out))
