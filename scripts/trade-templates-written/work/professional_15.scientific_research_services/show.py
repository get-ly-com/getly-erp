import json,sys
G='professional_15.scientific_research_services.'
base=json.load(open('in/'+G+'laboratory_testing.json',encoding='utf-8'))
bm={(r['module_key'],r['key']):r for r in base}
for t in sys.argv[1:]:
  rows=json.load(open('in/'+G+t+'.json',encoding='utf-8'))
  print('==',t,len(rows))
  for r in rows:
    b=bm.get((r['module_key'],r['key']))
    if t=='laboratory_testing' or not b or b['body']!=r['body']: print(r['module_key'],r['key'],r['title'],json.dumps(r['body'],ensure_ascii=False))
