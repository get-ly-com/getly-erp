"""Assemble in/<code>.json from known generic rows (lib.candidates) plus diff_<short>.json (rows unique to the trade).
diff: {"order": [...optional...], "pick": {key: md5 prefix, optional}, "rows": [...]}
Prints md5 of joined row md5s, to compare with the database.
"""
import json, os, sys, hashlib
import lib

DEFAULT = {'invoice_sent': '2028b5', 'receipt': 'e6706e', 'reminder_1': '428e59', 'reminder_2': 'c5866b', 'reminder_final': '63f9df',
           'common': 'ac2f57', 'auto_reply': '606036', 'renewal_due': 'fea251', 'birthday': '04f34f', 'review_ask': 'deb743',
           'thank_you': 'ed9353', 'welcome': '51e43b', 'win_back': '04f301', 'thank_you_sms': '36c8e0', 'first_touch': '6733f3',
           'follow_up': '9c7aff', 'arrived': '34e8e1', 'done': 'f43383', 'on_way': '74d0e7', 'newsletter': '59ac19', 'offer': 'e50f10',
           'offer_sms': '7be5a7', 'quote_follow': 'ae8746', 'quote_sent': '93f8a6', 'confirmed': '8b88b1', 'no_show': '5f3055',
           'recall': '0a8e25', 'reminder': 'c4d96d', 'reminder_24h': 'e66ecf', 'reminder_2h': 'ef304d', 'cancel': 'f3ae18',
           'failed': 'b670f8', 'plan_change': 'cb01fc', 'renewal': '6bccc3', 'trial_ending': '671750', 'pack_message': '136669'}
HEAD = ['invoice_sent', 'receipt', 'reminder_1', 'reminder_2', 'reminder_final', 'common', 'trade_faq', 'auto_reply', 'renewal_due', 'birthday', 'review_ask']
TAIL = ['thank_you', 'trade_welcome', 'welcome', 'win_back', 'thank_you_sms', 'first_touch', 'follow_up', 'arrived', 'done', 'on_way', 'newsletter',
        'offer', 'offer_sms', 'quote_follow', 'quote_sent', 'confirmed', 'no_show', 'recall', 'reminder', 'reminder_24h', 'reminder_2h',
        'cancel', 'failed', 'plan_change', 'renewal', 'trial_ending', 'pack_message']

short = sys.argv[1]
d = json.load(open(os.path.join(lib.HERE, f'diff_{short}.json'), encoding='utf-8'))
rows = {r['key']: r for r in d['rows']}
order = d.get('order') or HEAD + [k for k in rows if k.startswith('send_')] + TAIL
pick = dict(DEFAULT); pick.update(d.get('pick', {}))
cand = lib.candidates()
out = []
for k in order:
    if k in rows: out.append(rows[k]); continue
    m = [r for hh, r in cand.items() if hh.startswith(pick[k])]
    assert len(m) == 1 and m[0]['key'] == k, (k, len(m))
    out.append(m[0])
json.dump(out, open(os.path.join(lib.ROOT, 'in', f'{lib.G}.{short}.json'), 'w', encoding='utf-8'), ensure_ascii=False)
print(short, len(out), hashlib.md5(''.join(lib.h(r) for r in out).encode()).hexdigest())
