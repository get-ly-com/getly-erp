import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
code = 'transportation_8.logistics_supply_chain.' + sys.argv[1]
d = json.load(open(os.path.join(ROOT, 'out', code + '.json'), encoding='utf-8'))
s = json.dumps(d, ensure_ascii=False, separators=(',', ':'))
assert '$tpl$' not in s
sys.stdout.reconfigure(encoding='utf-8')
print(s)
