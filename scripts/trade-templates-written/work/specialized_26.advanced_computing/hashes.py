"""Print md5 over per-row md5s of out/<code>.json (sorted by key) to compare with the DB. Usage: python hashes.py <code>"""
import json, hashlib, os, sys
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
rows = json.load(open(os.path.join(ROOT, (sys.argv[2] if len(sys.argv) > 2 else 'out'), sys.argv[1] + '.json'), encoding='utf-8'))
hs = []
for r in sorted(rows, key=lambda r: r['key'].encode()):
    b = r['body']
    s = r['title'] + '|' + (b.get('subject') or '') + '|' + (b.get('body') or '') + '|' + '#'.join(b.get('replies') or [])
    hs.append(hashlib.md5(s.encode('utf-8')).hexdigest())
print(hashlib.md5(('\n'.join(hs) + '\n').encode()).hexdigest())
