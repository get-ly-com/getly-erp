import json
src=json.load(open('in/specialized_26.space_economy.satellite_communications.json',encoding='utf-8'))
rep={}
for r in json.load(open('work/specialized_26.space_economy/eo_diff.json',encoding='utf-8')): rep[r['key']]=r
out=[]
for r in src:
    k=r['key']
    if k.startswith('send_'):
        if k=='send_capacity_contracts_slas':
            out += [rep[x] for x in ['send_change_detection','send_imagery_licence_agreements','send_imagery_privacy_requests','send_imagery_tasking','send_licence_and_resolution']]
        continue
    out.append(rep.get(k,r))
json.dump(out,open('in/specialized_26.space_economy.earth_observation.json','w',encoding='utf-8'),ensure_ascii=False,separators=(',',':'))
print([r['key'] for r in out])
