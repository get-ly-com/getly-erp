import json
def jb(v):
    if isinstance(v, dict):
        ks = sorted(v, key=lambda k: (len(k.encode()), k.encode()))
        return '{' + ', '.join(json.dumps(k, ensure_ascii=False) + ': ' + jb(v[k]) for k in ks) + '}'
    if isinstance(v, list):
        return '[' + ', '.join(jb(x) for x in v) + ']'
    return json.dumps(v, ensure_ascii=False)
def md5rows(rows):
    import hashlib
    return hashlib.md5('|'.join(jb(r) for r in rows).encode()).hexdigest()
