import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(os.path.dirname(HERE))
G = 'manufacturing_4.chemical_manufacturing.'
for s in sys.argv[1:]:
    d = json.load(open(os.path.join(ROOT, 'out', G + s + '.json'), encoding='utf-8'))
    j = json.dumps(d, ensure_ascii=True, separators=(',', ':'))
    assert '$tpl$' not in j
    print("select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb) as n; -- rows %d" % (G + s, j, len(d)))
