import json,sys
base={r['key']:r for r in json.load(open('../../in/legal_25.compliance_services.corporate_compliance.json',encoding='utf-8'))}
rows=json.load(open('../../in/'+sys.argv[1]+'.json',encoding='utf-8'))
print('missing:',set(base)-{r['key'] for r in rows}, 'keys:',[r['key'] for r in rows])
for r in rows:
    if base.get(r['key'])!=r: print(r['key'],r['kind'],r['title'],'|',json.dumps(r['body'],ensure_ascii=False))
