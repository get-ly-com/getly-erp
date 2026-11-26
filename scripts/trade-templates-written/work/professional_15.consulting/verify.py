import json,sys,os,hashlib
HERE=os.path.dirname(os.path.abspath(__file__)); ROOT=os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0,HERE); from jb import s
for c in sys.argv[1:]:
    d=json.load(open(os.path.join(ROOT,'out','professional_15.consulting.'+c+'.json'),encoding='utf-8'))
    d.sort(key=lambda r:(r['module_key'].encode(),r['kind'].encode(),r['key'].encode()))
    print(c,len(d),hashlib.md5('#'.join(r['key']+'|'+r['title']+'|'+s(r['body']) for r in d).encode()).hexdigest())
