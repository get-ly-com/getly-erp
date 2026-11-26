import json,os
H=os.path.dirname(os.path.abspath(__file__)); R=os.path.dirname(os.path.dirname(H))
G='mining_2.industrial_minerals.'
lime=json.load(open(os.path.join(R,'in',G+'limestone.json'),encoding='utf-8'))
sp=json.load(open(os.path.join(H,'specials.json'),encoding='utf-8'))
drop={'send_aggregate_and_lime_supply_contracts','send_weighbridge_sale','send_silica_exposure_monitoring','trade_faq','trade_welcome'}
for c,rows in sp.items():
    a=[r for r in lime if r['key'] not in drop]+rows
    a.sort(key=lambda r:(r['module_key'],r['kind'],r['key']))
    json.dump(a,open(os.path.join(R,'in',G+c+'.json'),'w',encoding='utf-8'),ensure_ascii=False)
