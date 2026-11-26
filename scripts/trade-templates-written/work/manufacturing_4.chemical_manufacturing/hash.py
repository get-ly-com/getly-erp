import json,os,hashlib
ROOT=os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
G='manufacturing_4.chemical_manufacturing.'
for s in __import__("sys").argv[1:]:
    rows=json.load(open(os.path.join(ROOT,'out',G+s+'.json'),encoding='utf-8'))
    rows.sort(key=lambda r:(r['module_key'].encode(),r['kind'].encode(),r['key'].encode()))
    t='#'.join('~'.join([r['module_key'],r['kind'],r['key'],r['title'],r['body'].get('subject',''),r['body'].get('body',''),'|'.join(r['body'].get('replies',[]))]) for r in rows)
    print(G+s,len(rows),hashlib.md5(t.encode()).hexdigest())
