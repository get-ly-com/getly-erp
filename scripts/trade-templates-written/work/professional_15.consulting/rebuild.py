"""Rebuild in/<code>.json from spec_<short>.json (list of keys shared with management_consulting, or full rows)."""
import json, sys, os
HERE=os.path.dirname(os.path.abspath(__file__)); ROOT=os.path.dirname(os.path.dirname(HERE))
G='professional_15.consulting.'
base={r['key']:r for r in json.load(open(os.path.join(ROOT,'in',G+'management_consulting.json'),encoding='utf-8'))}
for s in sys.argv[1:]:
    spec=json.load(open(os.path.join(HERE,'spec_'+s+'.json'),encoding='utf-8'))
    rows=[base[x] if isinstance(x,str) else x for x in spec]
    json.dump(rows, open(os.path.join(ROOT,'in',G+s+'.json'),'w',encoding='utf-8'), ensure_ascii=False)
    print(s,len(rows))
