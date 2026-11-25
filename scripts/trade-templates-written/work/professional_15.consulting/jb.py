"""Print md5 of postgres jsonb::text form of in/<code>.json files. Usage: python jb.py code..."""
import json, sys, os, hashlib
HERE=os.path.dirname(os.path.abspath(__file__)); ROOT=os.path.dirname(os.path.dirname(HERE))
def s(v):
    if isinstance(v, dict):
        ks=sorted(v, key=lambda k:(len(k.encode()), k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+s(v[k]) for k in ks)+'}'
    if isinstance(v, list): return '['+', '.join(s(x) for x in v)+']'
    return json.dumps(v, ensure_ascii=False)
if __name__=="__main__":
 for c in sys.argv[1:]:
  if 1:
    p=os.path.join(ROOT,'in',c+'.json')
    print(c, hashlib.md5(s(json.load(open(p,encoding='utf-8'))).encode()).hexdigest() if os.path.exists(p) else 'none')
