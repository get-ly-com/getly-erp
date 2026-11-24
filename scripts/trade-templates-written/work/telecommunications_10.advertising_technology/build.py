import json,sys,importlib
P='telecommunications_10.advertising_technology.'
for short in sys.argv[1:]:
    T=importlib.import_module('t_'+short).T
    src=json.load(open('../../in/'+P+short+'.json',encoding='utf-8'))
    out=[]
    for r in src:
        v=T[r['key']]
        if r['kind']=='email': body={'subject':v[1],'body':v[2]}
        elif r['kind']=='sms': body={'body':v[1]}
        else: body={'replies':v[1]}
        out.append({'module_key':r['module_key'],'kind':r['kind'],'key':r['key'],'title':v[0],'body':body})
    extra=set(T)-{r['key'] for r in src}
    if extra: print('extra keys',extra)
    json.dump(out,open('../../out/'+P+short+'.json','w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(short,len(out))
