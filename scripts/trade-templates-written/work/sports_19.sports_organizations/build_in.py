# Build in/<code>.json from a base in-file with identical shared rows, replacing trade-specific rows.
import json,sys
base,code,spec=sys.argv[1],sys.argv[2],sys.argv[3]
b=json.load(open('in/'+base+'.json',encoding='utf-8'))
s=json.load(open(spec,encoding='utf-8'))
sk={r['key']:r for r in s}
out=[]
for r in b:
    if r['key'].startswith('send_'):
        if not any(x['key'].startswith('send_') for x in out):
            out+= [x for x in s if x['key'].startswith('send_')]
        continue
    out.append(sk.get(r['key'],r))
json.dump(out,open('in/'+code+'.json','w',encoding='utf-8'),ensure_ascii=False,separators=(',',':'))
print(len(out))
