import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '..', '..'))
G = 'telecommunications_10.telecommunications.'
base = json.load(open(os.path.join(HERE, 'base.json'), encoding='utf-8'))
diff = {d['c']: d['jsonb_agg'] for d in json.load(open(os.path.join(HERE, 'diff.json'), encoding='utf-8'))}
K = lambda r: (r['module_key'], r['kind'], r['key'])

def inputs(t):
    if t == 'mobile_network_operators':
        return base
    d = {K(r): r for r in diff[t]}
    out = []
    for r in base:
        if r['key'].startswith('send_'): continue
        if t == 'network_equipment' and r['module_key'] == 'subscriptions': continue
        out.append(d.pop(K(r), r))
    out += [r for r in diff[t] if K(r) in d]
    return out

if __name__ == '__main__':
    for t in [x[:-5] for x in os.listdir(os.path.join(HERE, 'out_src'))] if len(sys.argv) < 2 else sys.argv[1:]:
        rows = inputs(t)
        json.dump(rows, open(os.path.join(ROOT, 'in', G + t + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
        print(t, len(rows))
