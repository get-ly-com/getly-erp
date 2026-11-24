import json,os,sys,hashlib
R=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..')
for c in sys.argv[2:]:
    rows=json.load(open(os.path.join(R,sys.argv[1],'information_9.data_analytics.'+c+'.json'),encoding='utf-8'))
    parts=[]
    for r in sorted(rows,key=lambda r:r['key']):
        b=r['body']; rep=json.dumps(b['replies'],ensure_ascii=False) if 'replies' in b else ''
        parts.append(r['key']+'|'+r['title']+'|'+b.get('subject','')+'|'+b.get('body','')+'|'+rep)
    print(c,len(rows),hashlib.md5('#'.join(parts).encode()).hexdigest())
