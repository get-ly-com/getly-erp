import json, os, hashlib
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '..', '..'))
G = 'telecommunications_10.digital_media.'
base = json.load(open(os.path.join(HERE, 'base_in.json'), encoding='utf-8'))
diff = json.load(open(os.path.join(HERE, 'diff.json'), encoding='utf-8'))
def inputs(t):
    if t == 'online_publications': return base
    d = {r['key']: r for r in diff[t]}
    out = []; done = False
    for r in base:
        if r['key'].startswith('send_'):
            if not done:
                out += [x for x in diff[t] if x['key'].startswith('send_')]; done = True
            continue
        out.append(d.get(r['key'], r))
    return out
def jt(v):
    if isinstance(v, dict):
        ks = sorted(v, key=lambda k: (len(k.encode()), k.encode()))
        return '{' + ', '.join(json.dumps(k, ensure_ascii=False) + ': ' + jt(v[k]) for k in ks) + '}'
    if isinstance(v, list): return '[' + ', '.join(jt(x) for x in v) + ']'
    return json.dumps(v, ensure_ascii=False)
def h(rows):
    hs = sorted(hashlib.md5(jt(r).encode()).hexdigest() for r in rows)
    return hashlib.md5(''.join(hs).encode()).hexdigest()
TR = ['online_publications','digital_news','podcasts','video_platforms','influencer_media','social_media_platforms','digital_content_networks','online_communities']
if __name__ == '__main__':
    for t in TR:
        rows = inputs(t)
        json.dump(rows, open(os.path.join(ROOT, 'in', G + t + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
        print(t, len(rows), h(rows))
