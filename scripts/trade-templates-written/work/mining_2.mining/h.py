import json,os,sys,hashlib
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
d=sys.argv[1]
for f in sorted(os.listdir(os.path.join(ROOT,d))):
    if not f.startswith('mining_2.mining.'): continue
    rows=json.load(open(os.path.join(ROOT,d,f),encoding='utf-8'))
    parts=sorted('|'.join([r['module_key'],r['kind'],r['key'],r['title'],r['body'].get('subject',''),r['body'].get('body',''),'#'.join(r['body'].get('replies',[]))]) for r in rows)
    print(f[16:-5], len(rows), hashlib.md5('\n'.join(parts).encode()).hexdigest())
