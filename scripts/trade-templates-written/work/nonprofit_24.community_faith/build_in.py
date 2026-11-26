import json, os, hashlib
H=os.path.dirname(os.path.abspath(__file__)); IN=os.path.join(H,'..','..','in')
P='nonprofit_24.community_faith.'
base=json.load(open(os.path.join(H,'base.json'),encoding='utf-8')); bk={r['key']:r for r in base}
d=json.load(open(os.path.join(H,'diffs.json'),encoding='utf-8'))
sets={'religious_organizations':base}
for c,l in d.items(): sets[c]=[bk[x] if isinstance(x,str) else x for x in l]
for c,rows in sets.items():
    json.dump(rows,open(os.path.join(IN,P+c+'.json'),'w',encoding='utf-8'),ensure_ascii=False)
    s='~'.join(r['key']+'|'+r['title']+'|'+(r['body'].get('subject') or '')+'|'+(r['body'].get('body') or '')+'|'+'^'.join(r['body'].get('replies') or []) for r in rows)
    print(c,len(rows),hashlib.md5(s.encode()).hexdigest())
