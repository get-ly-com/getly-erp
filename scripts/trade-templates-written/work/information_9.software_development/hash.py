import json,sys,os,hashlib
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
def jt(v):
    if isinstance(v,dict):
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+jt(v[k]) for k in sorted(v,key=lambda k:(len(k.encode()),k.encode())))+'}'
    if isinstance(v,list): return '['+', '.join(jt(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
for s in sys.argv[1:]:
    o=json.load(open(os.path.join(ROOT,'out','information_9.software_development.'+s+'.json'),encoding='utf-8'))
    o=sorted(o,key=lambda r:(r['module_key'].encode(),r['kind'].encode(),r['key'].encode()))
    print(s,len(o),hashlib.md5(''.join(r['key']+r['title']+jt(r['body']) for r in o).encode()).hexdigest())
