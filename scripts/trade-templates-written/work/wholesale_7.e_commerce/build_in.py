import json,sys,os
H='scripts/trade-templates-written'
base=json.load(open(H+'/in/wholesale_7.e_commerce.online_marketplaces.json',encoding='utf-8'))
spec_keys=lambda r: r['key'] in('trade_faq','trade_welcome') or r['key'].startswith('send_')
common=[r for r in base if not spec_keys(r)]
k=lambda r:(r['module_key'],r['kind'],r['key'])
for t in sys.argv[1:]:
    sp=json.load(open(f'{H}/work/wholesale_7.e_commerce/spec/{t}.json',encoding='utf-8'))
    sk={k(r) for r in sp}; keys={r['key'] for r in sp}
    rows=[r for r in common if k(r) not in sk and not (t=='online_grocery' and r['key']=='pack_message')]+sp
    rows.sort(key=k)
    json.dump(rows,open(f'{H}/in/wholesale_7.e_commerce.{t}.json','w',encoding='utf-8'),ensure_ascii=False)
    print(t,len(rows))
