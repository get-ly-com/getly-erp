import json,hashlib,sys
o=json.load(open(f'in/specialized_26.other_emerging_markets.{sys.argv[1]}.json',encoding='utf-8'))
s='#'.join(r['module_key']+r['kind']+r['key']+r['title']+r['body'].get('subject','')+r['body'].get('body','')+'|'.join(r['body'].get('replies',[])) for r in o)
print(len(o),hashlib.md5(s.encode()).hexdigest())
