import json,sys,importlib,os
os.chdir(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0,'.')
P='telecommunications_10.content_production.'
R='../../'
for t in sys.argv[1:]:
    S=importlib.import_module('s_'+t).S
    rows=json.load(open(R+'in/'+P+t+'.json',encoding='utf-8'))
    out=[]
    for r in rows:
        v=S[r['key']]; o=dict(module_key=r['module_key'],kind=r['kind'],key=r['key'],title=v[0])
        if r['kind']=='email': o['body']={'subject':v[1],'body':v[2]}
        elif r['kind']=='sms': o['body']={'body':v[1]}
        else: o['body']={'replies':v[1]}
        out.append(o)
    extra=set(S)-{r['key'] for r in rows}
    if extra: print('unused',extra)
    json.dump(out,open(R+'out/'+P+t+'.json','w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(t,len(out))
