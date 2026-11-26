import json,sys,os
R=os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
base={(r['module_key'],r['kind'],r['key']):json.dumps(r['body']) for r in json.load(open(R+'/in/insurance_12.insurance.health_insurance.json',encoding='utf-8'))}
for c in sys.argv[1:]:
  a=json.load(open(R+'/in/'+c+'.json',encoding='utf-8'))
  ks={(r['module_key'],r['kind'],r['key']) for r in a}
  print('=====',c,len(a),'missing common:',sorted(k[2] for k in set(base)-ks))
  for r in a:
    k=(r['module_key'],r['kind'],r['key'])
    if base.get(k)==json.dumps(r['body']): continue
    b=r['body']; print(k[2],'|',r['title'],'|',json.dumps(b,ensure_ascii=False).replace('If anything is not right, reply to this email and we will put it right.\n\n{company}','~').replace('Hello {name},\n\nHere are the details of your','HD'))
