import json,sys,hashlib,os
H=os.path.dirname(os.path.abspath(__file__))
for s in sys.argv[1:]:
    rows=sorted(json.load(open(os.path.join(H,'..','..','out','nonprofit_24.community_faith.'+s+'.json'),encoding='utf-8')),key=lambda r:r['key'].encode())
    t='~'.join(r['key']+'|'+r['title']+'|'+(r['body'].get('subject') or '')+'|'+(r['body'].get('body') or '')+'|'+'^'.join(r['body'].get('replies') or []) for r in rows)
    print(s,len(rows),hashlib.md5(t.encode()).hexdigest())
