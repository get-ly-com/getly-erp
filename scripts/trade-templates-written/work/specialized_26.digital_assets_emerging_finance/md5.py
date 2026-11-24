import json,sys,os,hashlib
G='specialized_26.digital_assets_emerging_finance.'
def jtext(v):
    if isinstance(v, dict):
        ks = sorted(v, key=lambda k: (len(k.encode()), k.encode()))
        return '{' + ', '.join(json.dumps(k, ensure_ascii=False) + ': ' + jtext(v[k]) for k in ks) + '}'
    if isinstance(v, list): return '[' + ', '.join(jtext(x) for x in v) + ']'
    return json.dumps(v, ensure_ascii=False)
for s in sys.argv[1:]:
    d=json.load(open(os.path.join('out',G+s+'.json'),encoding='utf-8'))
    print(s, hashlib.md5(jtext(d).encode()).hexdigest())
