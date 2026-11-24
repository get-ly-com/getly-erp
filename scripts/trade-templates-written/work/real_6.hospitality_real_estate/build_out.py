import json,sys,importlib.util
W='work/real_6.hospitality_real_estate/'
t=sys.argv[1]; code='real_6.hospitality_real_estate.'+t
spec=importlib.util.spec_from_file_location('m',W+'texts_'+t+'.py'); m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
T=m.T
rows=json.load(open('in/'+code+'.json',encoding='utf-8'))
out=[]
for r in rows:
    k=r['module_key']+'/'+r['key']; v=T[k]
    if r['kind']=='canned': body={'replies':v[1]}
    elif r['kind']=='sms': body={'body':v[1]}
    else: body={'subject':v[1],'body':v[2]}
    out.append({'module_key':r['module_key'],'kind':r['kind'],'key':r['key'],'title':v[0],'body':body})
extra=set(T)-{r['module_key']+'/'+r['key'] for r in rows}
assert not extra,extra
json.dump(out,open('out/'+code+'.json','w',encoding='utf-8'),ensure_ascii=False,indent=1)
print(len(out))
