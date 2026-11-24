import json, os
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '..', '..'))
G = 'telecommunications_10.media_broadcasting.'
base = json.load(open(os.path.join(HERE, 'base.json'), encoding='utf-8'))
diff = json.load(open(os.path.join(HERE, 'diff.json'), encoding='utf-8'))
TV_SENDS = {'send_ad_spot_bookings','send_rights_and_licences','send_talent_and_presenter_contracts'}
def inputs(t):
    if t == 'television_broadcasting': return base
    d = {r['key']: r for r in diff[t]}
    sends = [r for r in diff[t] if r['key'].startswith('send_')]
    out = []
    for r in base:
        if r['key'] in TV_SENDS: continue
        out.append(d.get(r['key'], r))
        if r['key'] == 'review_ask': out += sends
    return out
if __name__ == '__main__':
    for t in ['television_broadcasting'] + list(diff):
        rows = inputs(t)
        json.dump(rows, open(os.path.join(ROOT, 'in', G + t + '.json'), 'w', encoding='utf-8'), ensure_ascii=False)
        print(t, len(rows))
