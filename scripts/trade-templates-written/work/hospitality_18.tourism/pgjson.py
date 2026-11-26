import json, hashlib
def enc(v):
    if isinstance(v, dict):
        ks = sorted(v, key=lambda k: (len(k.encode()), k.encode()))
        return '{' + ', '.join(json.dumps(k, ensure_ascii=False) + ': ' + enc(v[k]) for k in ks) + '}'
    if isinstance(v, list):
        return '[' + ', '.join(enc(x) for x in v) + ']'
    return json.dumps(v, ensure_ascii=False)
def md5(v): return hashlib.md5(enc(v).encode('utf-8')).hexdigest()
