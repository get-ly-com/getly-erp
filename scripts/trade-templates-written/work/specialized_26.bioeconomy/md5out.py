import json,hashlib,sys,os
sys.path.insert(0,os.path.dirname(os.path.abspath(__file__)))
from build_in import pgtext
for s in sys.argv[1:]:
    rows=json.load(open('out/specialized_26.bioeconomy.'+s+'.json',encoding='utf-8'))
    rows=[{k:r[k] for k in ('key','body','kind','title','module_key')} for r in rows]
    rows.sort(key=lambda r:(r['module_key'],r['key']))
    print(s,hashlib.md5(pgtext(rows).encode()).hexdigest())
