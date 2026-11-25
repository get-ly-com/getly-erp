# usage: python h.py short [short...]  -> local md5 of out file, compare with DB query:
# select md5(jsonb_agg(jsonb_build_object('module_key',module_key,'kind',kind,'key',key,'title',title,'body',body) order by module_key collate "C",kind collate "C",key collate "C")::text) from core.module_templates where scope='<code>' and not generated
import json,hashlib,os,sys
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
G='manufacturing_4.automotive_manufacturing.'
def jt(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+jt(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(jt(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
for s in sys.argv[1:]:
    rows=json.load(open(os.path.join(ROOT,'out',G+s+'.json'),encoding='utf-8'))
    rows.sort(key=lambda r:(r['module_key'].encode(),r['kind'].encode(),r['key'].encode()))
    print(s,hashlib.md5(jt(rows).encode()).hexdigest())
