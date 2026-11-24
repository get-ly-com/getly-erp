import json, sys, os
HERE=os.path.dirname(os.path.abspath(__file__)); ROOT=os.path.dirname(os.path.dirname(HERE))
L=lambda c:json.load(open(os.path.join(ROOT,'in',c+'.json'),encoding='utf-8'))
G='professional_15.consulting.'
base={r['key']:r for r in L(G+'management_consulting')}
for c in sys.argv[1:]:
    rows=L(G+c); print('=====',c,[r['key'] for r in rows]==list(base))
    for r in rows:
        b=base.get(r['key'])
        if b!=r: print(json.dumps(r,ensure_ascii=False))
