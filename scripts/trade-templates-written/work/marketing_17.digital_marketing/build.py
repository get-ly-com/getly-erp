"""python build.py <short>...  texts_<short>.py defines T: key -> tuple.
email: (title, subject, body) ; send_ email: ('S', title, subject, intro, outro) ; sms: (title, body) ; canned: (title, [replies])"""
import json, os, sys, importlib.util
HERE=os.path.dirname(os.path.abspath(__file__)); ROOT=os.path.dirname(os.path.dirname(HERE))
for short in sys.argv[1:]:
    code='marketing_17.digital_marketing.'+short
    sp=importlib.util.spec_from_file_location('t',os.path.join(HERE,f'texts_{short}.py')); m=importlib.util.module_from_spec(sp); sp.loader.exec_module(m); T=m.T
    src=json.load(open(os.path.join(ROOT,'in',code+'.json'),encoding='utf-8'))
    out,missing=[],[]
    for r in src:
        k=r['key']
        if k not in T: missing.append(k); continue
        v=T[k]
        if v[0]=='S':
            lines='\n'.join(l for l in r['body']['body'].split('\n') if '{f:' in l)
            title,subj,intro,outro=v[1:]
            body={'subject':subj,'body':f"Hello {{name}},\n\n{intro}\n\n{lines}\n\n{outro}\n\n{{company}}"}
        elif r['kind']=='email': title=v[0]; body={'subject':v[1],'body':v[2]}
        elif r['kind']=='sms': title=v[0]; body={'body':v[1]}
        else: title=v[0]; body={'replies':v[1]}
        out.append({'module_key':r['module_key'],'kind':r['kind'],'key':k,'title':title,'body':body})
    extra=set(T)-{r['key'] for r in src}
    if missing or extra: print(short,'missing',missing,'extra',sorted(extra)); continue
    json.dump(out,open(os.path.join(ROOT,'out',code+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(short,'wrote',len(out))
