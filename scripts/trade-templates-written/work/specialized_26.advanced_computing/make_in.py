"""Build in/<code>.json from the DB rows: shared rows (identical across this group, from quantum's saved input)
plus the trade's own rows in trade_rows_<short>.json (trade_faq, trade_welcome, send_*), in DB order. Usage: python make_in.py <short>"""
import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(os.path.dirname(HERE))
G = 'specialized_26.advanced_computing.'
base = json.load(open(os.path.join(ROOT, 'in', G + 'quantum_computing.json'), encoding='utf-8'))
own = json.load(open(os.path.join(HERE, f'trade_rows_{sys.argv[1]}.json'), encoding='utf-8'))
byk = {r['key']: r for r in own}
sends = [r for r in own if r['key'].startswith('send_')]
out = []
for r in base:
    if r['key'].startswith('send_'): continue
    if r['key'] in ('trade_faq', 'trade_welcome'): out.append(byk[r['key']]); continue
    out.append(r)
    if r['key'] == 'review_ask': out.extend(sends)
json.dump(out, open(os.path.join(ROOT, 'in', G + sys.argv[1] + '.json'), 'w', encoding='utf-8'), ensure_ascii=False)
print(len(out))
