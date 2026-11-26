import json, os
from build import inputs, ROOT, G, T
import t1, t2, t3
D = {**{k:getattr(t1,k) for k in ['smart_cities','smart_buildings']}, **{k:getattr(t2,k) for k in ['intelligent_transportation','smart_utilities']}, **{k:getattr(t3,k) for k in ['infrastructure_analytics','urban_technology']}}
for t in T:
    w = D[t]; out = []
    for r in inputs(t):
        kind, title, body = w[r['key']]
        assert kind == r['kind'], (t, r['key'])
        out.append({'module_key': r['module_key'], 'kind': kind, 'key': r['key'], 'title': title, 'body': body})
    json.dump(out, open(os.path.join(ROOT,'out',G+t+'.json'),'w',encoding='utf-8'), ensure_ascii=False, indent=1)
