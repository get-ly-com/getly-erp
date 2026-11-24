"""Validate a written trade template file against its input.
Usage: python scripts/trade-templates-written/check.py <code> [<code> ...]
Prints OK per code, or the problems to fix.
"""
import json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
BANNED = ['excited', 'thrilled', 'delighted', 'seamless', 'elevate', 'unlock', 'journey', 'leverage',
          "don't hesitate", 'do not hesitate', 'rest assured', 'valued customer', 'tailored', 'cutting-edge',
          'cutting edge', 'world-class', 'game-changer', 'embark', 'delve']
PH = re.compile(r'\{[a-z_:0-9]+\}')


def texts(kind, body):
    if kind == 'canned':
        return list(body.get('replies') or [])
    out = []
    if 'subject' in body: out.append(body['subject'])
    if 'body' in body: out.append(body['body'])
    return out


def placeholders(kind, body):
    return set(PH.findall(' '.join(texts(kind, body))))


def check(code):
    probs = []
    try:
        src = json.load(open(os.path.join(HERE, 'in', code + '.json'), encoding='utf-8'))
    except FileNotFoundError:
        return [f'missing in/{code}.json']
    try:
        out = json.load(open(os.path.join(HERE, 'out', code + '.json'), encoding='utf-8'))
    except FileNotFoundError:
        return [f'missing out/{code}.json']
    except json.JSONDecodeError as e:
        return [f'out/{code}.json is not valid JSON: {e}']
    key = lambda r: (r.get('module_key'), r.get('kind'), r.get('key'))
    sm = {key(r): r for r in src}
    om = {key(r): r for r in out}
    for k in sm.keys() - om.keys(): probs.append(f'{k}: missing in output')
    for k in om.keys() - sm.keys(): probs.append(f'{k}: not in input, remove it')
    for k in sm.keys() & om.keys():
        s, o = sm[k], om[k]
        kind = k[1]
        ob = o.get('body') or {}
        if set(ob.keys()) != set((s.get('body') or {}).keys()):
            probs.append(f'{k}: body keys {sorted(ob)} must be {sorted(s["body"])}')
            continue
        if not (o.get('title') or '').strip(): probs.append(f'{k}: empty title')
        lost = placeholders(kind, s['body']) - placeholders(kind, ob)
        added = placeholders(kind, ob) - placeholders(kind, s['body']) - {'{company}', '{name}'}  # sign-offs may be added
        if lost: probs.append(f'{k}: dropped placeholders {sorted(lost)}')
        if added: probs.append(f'{k}: new placeholders {sorted(added)} (not allowed)')
        if kind == 'canned' and not isinstance(ob.get('replies'), list):
            probs.append(f'{k}: replies must be a list')
        for t in texts(kind, ob) + [o.get('title') or '']:
            if not isinstance(t, str) or not t.strip(): probs.append(f'{k}: empty text'); continue
            if '—' in t or '–' in t: probs.append(f'{k}: has an em or en dash')
            low = PH.sub('', t).lower()  # placeholder names like {f:journey} are not prose
            for w in BANNED:
                if w in low: probs.append(f'{k}: uses "{w}"')
            if t.count('!') > 1: probs.append(f'{k}: more than one exclamation mark')
            if re.search(r'[^\x00-\x7F’‘“”£€é]', t): probs.append(f'{k}: unusual characters')
        if kind == 'sms' and len(ob.get('body', '')) > 300: probs.append(f'{k}: text over 300 characters')
        if kind == 'email' and len(ob.get('subject', '')) > 80: probs.append(f'{k}: subject over 80 characters')
    return probs


if __name__ == '__main__':
    bad = 0
    for code in sys.argv[1:]:
        p = check(code)
        if p:
            bad += 1
            print(f'{code}: {len(p)} problems'); [print('  -', x) for x in p[:60]]
        else:
            print(f'{code}: OK')
    sys.exit(1 if bad else 0)
