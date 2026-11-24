import json,re,sys,os
raw=open(sys.argv[1],encoding='utf-8').read()
try: o=json.loads(raw); 
except Exception: o=raw
def find(x):
    if isinstance(x,str):
        m=re.search(r'<untrusted-data-[^>]+>\s*(\[\{.*?)\s*</untrusted-data',x,re.S)
        if m: return json.loads(m.group(1))
        return json.loads(x)
    if isinstance(x,list) and x and 'text' in x[0]: return find(x[0]['text'])
    if isinstance(x,dict) and 'result' in x: return find(x['result'])
    return x
d=find(o)[0]['all_in']
IN=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..','in')
for k,v in d.items():
    json.dump(v,open(os.path.join(IN,'marketing_17.digital_marketing.'+k+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(k,len(v))
# shared rows across all
base=d['search_engine_optimization']
for k,v in d.items():
    diff=[r['key'] for r in v if r not in base]
    print(k,'diff:',diff)
