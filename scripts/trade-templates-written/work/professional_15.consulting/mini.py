import json,sys,os,hashlib
HERE=os.path.dirname(os.path.abspath(__file__)); ROOT=os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0,HERE); from jb import s
for c in sys.argv[2:]:
    d=json.load(open(os.path.join(ROOT,'out','professional_15.consulting.'+c+'.json'),encoding='utf-8'))
    if sys.argv[1]=='md5': print(c, hashlib.md5(s(d).encode()).hexdigest())
    else: print(json.dumps({r['key']:[r['title'],r['body']] for r in d},ensure_ascii=False,separators=(',',':')))
