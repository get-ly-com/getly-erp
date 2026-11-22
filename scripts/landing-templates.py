"""Check every landing page template against BRIEF.md and write frontend/public/data/landing-templates.json.

python scripts/landing-templates.py        -> report problems, write the merged file only if there are none
"""
import glob, json, os, re, sys

ROOT = os.path.dirname(os.path.abspath(__file__))
DIR = os.path.join(ROOT, 'landing-templates')
OUT = os.path.join(ROOT, '..', 'frontend', 'public', 'data', 'landing-templates.json')
ORDER = ['hero', 'text', 'features', 'steps', 'proof', 'faq', 'cta', 'form']
BANNED = re.compile(r"\b(revolutionary|world-class|best-in-class|cutting-edge|seamless(ly)?|unlock|game-chang\w*|synergy)\b", re.I)
FIELDS = {'name', 'email', 'phone', 'company', 'message'}

codes = set()
for f in glob.glob(os.path.join(DIR, 'codes', '*.json')):
    codes |= set(json.load(open(f, encoding='utf8')))

merged, problems = {}, []
for f in sorted(glob.glob(os.path.join(DIR, 'out', '*.json'))):
    try:
        data = json.load(open(f, encoding='utf8'))
    except Exception as e:
        problems.append(f'{os.path.basename(f)}: not valid JSON ({e})'); continue
    merged.update(data)

def text_of(o):
    return json.dumps(o, ensure_ascii=False)

for code, tpls in merged.items():
    p = lambda m: problems.append(f'{code}: {m}')
    if code not in codes: p('unknown code'); continue
    if not isinstance(tpls, list) or not tpls: p('no template'); continue
    for t in tpls:
        for k, n in (('title', 150), ('description', 300), ('thanks', 500)):
            if not isinstance(t.get(k), str) or not t[k].strip() or len(t[k]) > n: p(f'{k} missing or over {n}')
        if not t.get('key') or not t.get('goal'): p('key/goal missing')
        blocks = t.get('blocks') or []
        if [b.get('type') for b in blocks] != ORDER: p(f'block order {[b.get("type") for b in blocks]}')
        for b in blocks:
            if len(b.get('heading') or '') > 200 or len(b.get('text') or '') > 5000 or len(b.get('button') or '') > 60: p(f'{b.get("type")} too long')
            items = b.get('items')
            if b.get('type') in ('features', 'steps', 'faq', 'proof'):
                if not isinstance(items, list) or len(items) > 12: p(f'{b["type"]} items'); continue
                for it in items:
                    if not isinstance(it, dict) or set(it) - {'title', 'text'} or len(it.get('title', '')) > 200 or len(it.get('text', '')) > 1000: p(f'{b["type"]} item shape')
            if b.get('type') == 'proof' and items: p('proof must ship empty')
            if b.get('type') == 'features' and not 3 <= len(items or []) <= 6: p('features need 3-6')
            if b.get('type') == 'steps' and len(items or []) != 3: p('steps need 3')
            if b.get('type') == 'faq' and not 4 <= len(items or []) <= 6: p('faq needs 4-6')
            if b.get('type') == 'form' and (set(b.get('fields') or []) - FIELDS or 'email' not in (b.get('fields') or [])): p('form fields')
        s = text_of(t)
        if '!' in s: p('exclamation mark')
        if BANNED.search(s): p(f'banned word {BANNED.search(s).group(0)}')

missing = sorted(codes - set(merged))
print(f'{len(merged)} of {len(codes)} codes, {len(missing)} missing, {len(problems)} problems')
for m in problems[:60]: print(' -', m)
if missing: print(' missing e.g.', missing[:10])
if '--write' in sys.argv or not problems:
    good = {k: v for k, v in merged.items() if k in codes}
    json.dump(good, open(OUT, 'w', encoding='utf8'), ensure_ascii=False, separators=(',', ':'))
    print('wrote', os.path.relpath(OUT), len(good))
sys.exit(1 if problems else 0)
