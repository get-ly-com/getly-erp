import json,sys,os,hashlib
from jh import enc
R=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..')
for c in sys.argv[1:]:
    d=json.load(open(os.path.join(R,'out','marketing_17.market_intelligence.'+c+'.json'),encoding='utf-8'))
    d.sort(key=lambda r:(r['module_key'].encode(),r['kind'].encode(),r['key'].encode()))
    print(c,len(d),hashlib.md5('#'.join(r['key']+'|'+r['title']+'|'+enc(r['body']) for r in d).encode()).hexdigest())
