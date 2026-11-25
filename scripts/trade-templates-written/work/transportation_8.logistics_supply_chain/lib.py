import json, os, hashlib
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
G = 'transportation_8.logistics_supply_chain'


def pg(v):
    if isinstance(v, dict):
        ks = sorted(v, key=lambda k: (len(k.encode()), k.encode()))
        return '{' + ', '.join(f'{pg(k)}: {pg(v[k])}' for k in ks) + '}'
    if isinstance(v, list):
        return '[' + ', '.join(pg(x) for x in v) + ']'
    return json.dumps(v, ensure_ascii=False)


def h(row):
    return hashlib.md5(pg(row).encode()).hexdigest()


def load_in(short):
    return json.load(open(os.path.join(ROOT, 'in', f'{G}.{short}.json'), encoding='utf-8'))


EXTRA = [
 {"key":"arrived","body":{"body":"{company}: {technician} has arrived for your job."},"kind":"sms","title":"Technician arrived","module_key":"field"},
 {"key":"done","body":{"body":"{company}: your job is done. Thank you, {name}. How did we do? {link}"},"kind":"sms","title":"Job done, rate us","module_key":"field"},
 {"key":"cancel","body":{"body":"Hello {name},\n\nYour {plan} plan ends on {end_date}. We are sorry to see you go; reply to tell us why if you have a moment.","subject":"Your plan has been cancelled"},"kind":"email","title":"Cancellation confirmed","module_key":"subscriptions"},
 {"key":"failed","body":{"body":"Hello {name},\n\nYour payment for {plan} did not go through. Please update your card here: {link}","subject":"We could not take your payment"},"kind":"email","title":"Payment failed","module_key":"subscriptions"},
 {"key":"plan_change","body":{"body":"Hi {name},\n\nYour plan with {company} is now {plan} at {amount}.\n\nThank you for staying with us.","subject":"Your {company} plan has changed"},"kind":"email","title":"Plan changed","module_key":"subscriptions"},
 {"key":"renewal","body":{"body":"Hello {name},\n\nYour {plan} plan renews on {renewal_date} for {amount}. No action needed.","subject":"Your plan renews on {renewal_date}"},"kind":"email","title":"Renewal notice","module_key":"subscriptions"},
 {"key":"trial_ending","body":{"body":"Hi {name},\n\nYour trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep it.\n\nIf you would rather not continue, you can cancel before then.","subject":"Your trial ends on {end_date}"},"kind":"email","title":"Trial ending","module_key":"subscriptions"},
 {"key":"pack_message","body":{"body":"{company}: we received {units} units for {client}. Discrepancies: {issues}."},"kind":"sms","title":"Receipt confirmed","module_key":"supply_chain"},
]
NOUN_KEYS = {'common', 'thank_you', 'welcome', 'win_back', 'thank_you_sms', 'confirmed', 'reminder_24h'}


def candidates():
    """All guessable rows: customs base, extras, and noun/role variants."""
    base = load_in('customs_clearance')
    out = list(base) + EXTRA
    for noun in ['shipment', 'order', 'delivery', 'booking', 'job', 'project', 'consignment', 'return', 'engagement', 'contract']:
        for role in ['Client', 'Buyer', 'Customer', 'Shipper', 'Importer']:
            for r in base:
                if r['key'] not in NOUN_KEYS: continue
                s = json.dumps(r, ensure_ascii=False)
                s = s.replace('order number', noun + ' number').replace('your order', 'your ' + noun).replace('Your order', 'Your ' + noun) \
                     .replace('last order', 'last ' + noun).replace('after Order', 'after ' + noun.capitalize()) \
                     .replace('new Buyer', 'new ' + role).replace('lapsed Buyer', 'lapsed ' + role)
                out.append(json.loads(s))
    return {h(r): r for r in out}
