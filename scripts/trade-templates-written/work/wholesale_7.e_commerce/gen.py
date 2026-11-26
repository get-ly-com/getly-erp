import json,sys,os
sys.path.insert(0,os.path.dirname(os.path.abspath(__file__)))
from common import common
from trades_a import T as A
from trades_b import T as B
T={**A,**B}
H=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..')
for t in sys.argv[1:]:
    code='wholesale_7.e_commerce.'+t
    src=json.load(open(f'{H}/in/{code}.json',encoding='utf-8'))
    R=common(T[t]); R.update(T[t]['spec'])
    out=[]
    for r in src:
        k=(r['module_key'],r['kind'],r['key'])
        if k not in R: print('MISSING',t,k); continue
        title,body=R[k]
        out.append({'module_key':k[0],'kind':k[1],'key':k[2],'title':title,'body':body})
    json.dump(out,open(f'{H}/out/{code}.json','w',encoding='utf-8'),ensure_ascii=False,indent=1)
