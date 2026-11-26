import json,sys
G='manufacturing_4.food_beverage_manufacturing.'
b={r['key']:r for r in json.load(open('in/'+G+'poultry_processing.json',encoding='utf-8'))}
for c in sys.argv[1:]:
  print('==',c)
  for r in json.load(open('in/'+G+c+'.json',encoding='utf-8')):
    if r['key'] in b and r==b[r['key']]:continue
    print(r['key'],'|',r['title'],'|',json.dumps(r['body'],ensure_ascii=False))
