cd /c/Users/usman/Documents/multi-saas-production/scripts/trade-templates-written
s=$1; c=specialized_26.other_emerging_markets.$s
python work/specialized_26.other_emerging_markets/build.py $s && python check.py $c && python -c "
import json,hashlib,sys
o=json.load(open('out/$c.json',encoding='utf-8'))
o.sort(key=lambda r:(r['module_key'],r['kind'],r['key']))
s='#'.join(r['title']+r['body'].get('subject','')+r['body'].get('body','')+'|'.join(r['body'].get('replies',[])) for r in o)
print('md5',hashlib.md5(s.encode()).hexdigest())
if len(sys.argv)>1: print(json.dumps(o,ensure_ascii=False,separators=(',',':')))
" ${2:-}
