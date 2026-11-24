"""Rebuild in/<code>.json for wholesale_7.distribution trades and print md5 of the jsonb text form."""
import json, hashlib, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
G = 'wholesale_7.distribution.'

def E(mk, key, title, subject, body): return {"key": key, "body": {"body": body, "subject": subject}, "kind": "email", "title": title, "module_key": mk}
def S(mk, key, title, body): return {"key": key, "body": {"body": body}, "kind": "sms", "title": title, "module_key": mk}
def C(mk, key, title, replies): return {"key": key, "body": {"replies": replies}, "kind": "canned", "title": title, "module_key": mk}

def base(n, Nt, W):
    d = {}
    d['accounting.invoice_sent'] = E('accounting','invoice_sent','Invoice sent','Invoice {invoice_no} from {company}',"Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.")
    d['accounting.receipt'] = E('accounting','receipt','Payment receipt','Thank you, payment received',"Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.")
    d['accounting.reminder_1'] = E('accounting','reminder_1','Payment reminder (friendly)','Reminder: invoice {invoice_no} is due',"Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.")
    d['accounting.reminder_2'] = E('accounting','reminder_2','Payment reminder (overdue)','Invoice {invoice_no} is now overdue',"Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.")
    d['accounting.reminder_final'] = E('accounting','reminder_final','Final notice','Final notice: invoice {invoice_no}',"Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.")
    d['chat.common'] = C('chat','common','Saved replies',["Thanks, I am looking into this now.",f"Could you send your {n} number so I can check?","Sorry for the trouble. Here is what we will do: ...","Glad that is sorted. Anything else?"])
    d['chat.auto_reply'] = S('chat','auto_reply','Out-of-hours reply',"Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}.")
    d['contracts.renewal_due'] = E('contracts','renewal_due','Renewal coming up','Your agreement renews on {renewal_date}',"Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.")
    d['crm.birthday'] = E('crm','birthday','Birthday greeting','Happy birthday from {company}',"Hello {name},\n\nEveryone at {company} wishes you a happy birthday.")
    d['crm.review_ask'] = E('crm','review_ask','Ask for a review','How did we do?',"Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot.")
    d['crm.thank_you'] = E('crm','thank_you',f'Thank you after {Nt}','Thank you from {company}',f"Hello {{name}},\n\nThank you for your {n}. We hope everything was as you expected. Reply any time if not.")
    d['crm.welcome'] = E('crm','welcome',f'Welcome new {W}','Welcome to {company}',"Hello {name},\n\nWelcome to {company}. Your trade account is open with {terms} payment terms. Our price list and order cut-off times are attached.")
    d['crm.win_back'] = E('crm','win_back',f'Win back a lapsed {W}','We miss you at {company}',f"Hello {{name}},\n\nIt has been a while since your last {n}. Here is what is new, and we would love to see you again.")
    d['crm.thank_you_sms'] = S('crm','thank_you_sms','Thank-you text',f"Thanks for your {n} with {{company}}, {{name}}. Reply here if you need anything.")
    d['discovery.first_touch'] = E('discovery','first_touch','First touch to a lead','A quick idea for {lead_company}',"Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?")
    d['discovery.follow_up'] = E('discovery','follow_up','Lead follow-up','Following up',"Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.")
    d['ecommerce.ready'] = S('ecommerce','ready','Order ready to collect',f"{{company}}: your {n} {{order_no}} is ready to collect. Bring this text with you.")
    d['ecommerce.abandoned'] = E('ecommerce','abandoned','Left in basket','You left something in your basket',"Hello {name},\n\nYour basket is saved. Complete your sale here: {basket_link}")
    d['ecommerce.order_confirm'] = E('ecommerce','order_confirm','Online Sale confirmed','Your sale {order_no} is confirmed',"Hello {name},\n\nThank you for your sale. We will tell you when it ships.")
    d['ecommerce.shipped'] = E('ecommerce','shipped','Sale shipped','Your sale is on the way',"Hello {name},\n\nYour sale {order_no} has shipped. Track it here: {tracking_link}")
    d['field.arrived'] = S('field','arrived','Technician arrived',"{company}: {technician} has arrived for your job.")
    d['field.done'] = S('field','done','Job done, rate us',"{company}: your job is done. Thank you, {name}. How did we do? {link}")
    d['field.on_way'] = S('field','on_way','Technician on the way',"{company}: {technician} is on the way and should arrive around {eta}.")
    d['marketing.newsletter'] = E('marketing','newsletter','Monthly newsletter','News from {company} this month',"Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon.")
    d['marketing.offer'] = E('marketing','offer','Seasonal offer','{offer_title} at {company}',"Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}.")
    d['marketing.offer_sms'] = S('marketing','offer_sms','Offer text',"{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.")
    d['revenue.quote_follow'] = E('revenue','quote_follow','Quote follow-up','Any questions about your quote?',"Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need.")
    d['revenue.quote_sent'] = E('revenue','quote_sent','Quote sent','Your quote from {company}',"Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead.")
    d['revenue.pack_message'] = S('revenue','pack_message','Price update',"{company}: our new price list starts {date}. Order before then at current prices.")
    d['supply_chain.pack_message'] = S('supply_chain','pack_message','Shipment update',"{company}: container {container} departed {port}. ETA {eta}.")
    d['scheduler.confirmed'] = E('scheduler','confirmed','Booking confirmed',f'Your {n} is booked for {{date}}',f"Hello {{name}},\n\nYour {n} is booked for {{date}} at {{time}}. Add it to your calendar with the link below. To change it, use the same link.")
    d['scheduler.no_show'] = E('scheduler','no_show','Missed booking','We missed you today',"Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?")
    d['scheduler.recall'] = E('scheduler','recall','Time to book again','Time to book your next {service}',"Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}")
    d['scheduler.reminder'] = E('scheduler','reminder','Appointment reminder email','Reminder: {service} on {date}',"Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}")
    d['scheduler.reminder_24h'] = S('scheduler','reminder_24h','Reminder 24 hours before',f"Reminder: your {n} with {{company}} is tomorrow at {{time}}. Reply C to confirm or R to rearrange.")
    d['scheduler.reminder_2h'] = S('scheduler','reminder_2h','Reminder 2 hours before',"See you at {time} today at {company}.")
    return d

NOUN = {'importers': ('order','Order','Buyer'), 'exporters': ('order','Order','Buyer'), 'franchise_distribution': ('sale','Sale','Customer')}

def jsonb_text(v):
    if isinstance(v, dict):
        ks = sorted(v.keys(), key=lambda k: (len(k.encode()), k.encode()))
        return '{' + ', '.join(json.dumps(k, ensure_ascii=False) + ': ' + jsonb_text(v[k]) for k in ks) + '}'
    if isinstance(v, list):
        return '[' + ', '.join(jsonb_text(x) for x in v) + ']'
    return json.dumps(v, ensure_ascii=False)

def build(trade, order, specific):
    n, Nt, W = NOUN.get(trade, ('sales order', 'Sales order', 'Customer'))
    b = base(n, Nt, W)
    sp = {r['module_key'] + '.' + r['key']: r for r in specific}
    rows = [sp.get(k) or b[k] for k in order.split(',')]
    path = os.path.join(ROOT, 'in', G + trade + '.json')
    with open(path, 'w', encoding='utf-8') as f: json.dump(rows, f, ensure_ascii=False, indent=1)
    return hashlib.md5(jsonb_text(rows).encode()).hexdigest()

if __name__ == '__main__':
    data = json.load(open(os.path.join(HERE, 'specific.json'), encoding='utf-8'))
    for trade, v in data.items():
        print(trade, build(trade, v['order'], v['rows']), v['md5'])
