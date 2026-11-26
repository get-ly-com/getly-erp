import json,sys,os,hashlib
R=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..')
for s in sys.argv[1:]:
    c='information_9.artificial_intelligence.'+s
    o=json.load(open(os.path.join(R,'out',c+'.json'),encoding='utf-8'))
    o.sort(key=lambda r:(r['module_key'],r['kind'],r['key']))
    parts=[]
    for r in o:
        b=r['body']
        parts.append('|'.join([r['module_key'],r['kind'],r['key'],r['title'],b.get('subject',''),b.get('body',''),'\n'.join(b.get('replies',[]))]))
    print(s,len(o),hashlib.md5('#'.join(parts).encode()).hexdigest())
