import json, sys, os
from trades import T
HERE = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))


def E(t, s, b): return {'title': t, 'body': {'subject': s, 'body': b}}
def S(t, b): return {'title': t, 'body': {'body': b}}
def C(t, r): return {'title': t, 'body': {'replies': r}}


def generic(v):
    c, o, g, sl, vis = v['cust'], v['order'], v['goods'], v['slot'], v['visitor']
    O = o[0].upper() + o[1:]
    SL = sl[0].upper() + sl[1:]
    VIS = vis[0].upper() + vis[1:]
    return {
    ('accounting', 'email', 'invoice_sent'): E('Invoice sent', 'Invoice {invoice_no} from {company}',
      f"Hello {{name}},\n\nInvoice {{invoice_no}} for {{total}} is attached. It covers {v['inv_covers']} and is due on {{due_date}}.\n\nYou can pay online with the link below. If a line does not match what was delivered, reply before you pay and we will check it.\n\n{{company}}"),
    ('accounting', 'email', 'receipt'): E('Payment receipt', 'Payment received for invoice {invoice_no}',
      f"Hello {{name}},\n\nThank you. We received {{amount}} on {{date}} against invoice {{invoice_no}}.\n\nYour account balance is now {{balance}}. {v['receipt_line']}\n\n{{company}}"),
    ('accounting', 'email', 'reminder_1'): E('Payment reminder (friendly)', 'Invoice {invoice_no} is due on {due_date}',
      f"Hello {{name}},\n\nA quick note that invoice {{invoice_no}} for {{total}} is due on {{due_date}}.\n\nIf it is already paid, thank you, and please ignore this. If you are waiting on a credit for {v['credit_for']}, tell us and we will sort that first.\n\n{{company}}"),
    ('accounting', 'email', 'reminder_2'): E('Payment reminder (overdue)', 'Invoice {invoice_no} is {days_overdue} days overdue',
      f"Hello {{name}},\n\nInvoice {{invoice_no}} for {{total}} was due on {{due_date}} and is now {{days_overdue}} days overdue.\n\nPlease pay today, or reply if something on the invoice is wrong. We want to keep your account open so {v['keep_flowing']}.\n\n{{company}}"),
    ('accounting', 'email', 'reminder_final'): E('Final notice', 'Final notice: invoice {invoice_no}',
      f"Hello {{name}},\n\nWe still have not received payment for invoice {{invoice_no}} ({{total}}).\n\nIf it is not paid within 7 days, we will put your account on stop and hold further {v['orders_pl']}. We may also pass the debt to collection.\n\nIf there is a problem, reply now and we will talk it through.\n\n{{company}}"),
    ('chat', 'canned', 'common'): C('Saved replies', ["Thanks, I am checking this now.", f"Could you send your {o} number so I can look it up?", "Sorry about that. Here is what we will do: [what happens next].", "Good, that is sorted. Is there anything else on your account?"]),
    ('chat', 'sms', 'auto_reply'): S('Out-of-hours reply', f"Thanks for your message to {{company}}. The {v['desk']} is closed now. We will reply when we open at {{open_time}}."),
    ('contracts', 'email', 'renewal_due'): E('Renewal coming up', 'Your supply agreement renews on {renewal_date}',
      f"Hello {{name}},\n\nYour supply agreement with {{company}} renews on {{renewal_date}}.\n\nIf you want to change {v['renew_change']} before then, reply to this email and we will go through it with you.\n\n{{company}}"),
    ('crm', 'email', 'birthday'): E('Birthday greeting', 'Happy birthday from {company}',
      "Hello {name},\n\nHappy birthday from all of us at {company}. Thank you for your business this year.\n\n{company}"),
    ('crm', 'email', 'review_ask'): E('Ask for a review', 'How are we doing as your supplier?',
      f"Hello {{name}},\n\nCould you take a minute to write a short review of {{company}}? Other {v['cust_pl']} read them when choosing a {v['supplier']}.\n\nTell us what works and what we could do better. We read every one.\n\n{{company}}"),
    ('crm', 'email', 'thank_you'): E(f'Thank you after {o}', 'Thank you from {company}',
      f"Hello {{name}},\n\nThank you for your {o}. We hope {v['ty_check']}.\n\nIf anything was short, damaged or not what you expected, reply to this email and we will put it right.\n\n{{company}}"),
    ('crm', 'email', 'welcome'): E(f'Welcome new {c}', 'Your trade account with {company} is open',
      f"Hello {{name}},\n\nWelcome to {{company}}. Your trade account is open on {{terms}} payment terms.\n\nOur price list and order cut-off times are attached. {v['welcome_line']}\n\nReply to this email with any questions.\n\n{{company}}"),
    ('crm', 'email', 'win_back'): E(f'Win back a lapsed {c}', 'It has been a while, {name}',
      f"Hello {{name}},\n\nWe have not had {v['a_order']} from you for a while. Your trade account is still open.\n\n{v['winback_line']} If something went wrong last time, tell us. We would like the chance to fix it.\n\n{{company}}"),
    ('crm', 'sms', 'thank_you_sms'): S('Thank-you text', f"{{company}}: thanks for your {o}, {{name}}. Anything short or damaged? Reply here and we will sort it."),
    ('discovery', 'email', 'first_touch'): E('First touch to a lead', 'A supply idea for {lead_company}',
      f"Hello {{name}},\n\nI noticed {{reason}}. {{company}} supplies {g} to {v['cust_pl']} like {{lead_company}}.\n\nWould a short call this week help? I can send our trade price list first if you prefer.\n\n{{company}}"),
    ('discovery', 'email', 'follow_up'): E('Lead follow-up', 'Following up on my last note',
      f"Hello {{name}},\n\nJust following up on my last email about supplying your {g}.\n\nIf now is not the right time, reply and say so, and I will check back later.\n\n{{company}}"),
    ('ecommerce', 'sms', 'ready'): S(f'{O} ready to collect', f"{{company}}: your {o} {{order_no}} is ready to collect from the trade counter. Bring this text with you."),
    ('ecommerce', 'email', 'abandoned'): E('Basket left open', 'Your trade basket is saved',
      f"Hello {{name}},\n\nYou left {g} in your trade basket. It is saved, so you can finish your {o} here: {{basket_link}}\n\nStock levels change through the day, so check before the cut-off.\n\n{{company}}"),
    ('ecommerce', 'email', 'order_confirm'): E(f'{O} confirmed', 'Order {order_no} is confirmed',
      f"Hello {{name}},\n\nThank you. Your {o} {{order_no}} is confirmed and is being picked now.\n\nWe will email you again when it leaves the depot.\n\n{{company}}"),
    ('ecommerce', 'email', 'shipped'): E(f'{O} dispatched', 'Order {order_no} is on the way',
      f"Hello {{name}},\n\nYour {o} {{order_no}} has left the depot. Track it here: {{tracking_link}}\n\nPlease check the goods when they arrive and note any damage on the delivery note.\n\n{{company}}"),
    ('field', 'sms', 'arrived'): S(f'{VIS} arrived', f"{{company}}: {{technician}} has arrived {v['arrived_line']}."),
    ('field', 'sms', 'done'): S('Visit done, rate us', f"{{company}}: {v['done_line']}. Thank you, {{name}}. How did we do? {{link}}"),
    ('field', 'sms', 'on_way'): S(f'{VIS} on the way', f"{{company}}: {{technician}} is on the way {v['onway_line']} and should arrive around {{eta}}."),
    ('marketing', 'email', 'newsletter'): E('Monthly newsletter', 'This month at {company}',
      f"Hello {{name}},\n\nHere is what is new at {{company}} this month: {{news}}.\n\n{v['news_line']} Reply to this email or speak to your rep to add anything to your next {o}.\n\n{{company}}"),
    ('marketing', 'email', 'offer'): E('Trade offer', '{offer_title} at {company}',
      f"Hello {{name}},\n\n{{offer_text}}\n\nThe offer ends {{end_date}}. Add it to your next {o}, or reply to this email to reserve stock.\n\n{{company}}"),
    ('marketing', 'sms', 'offer_sms'): S('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
    ('revenue', 'email', 'quote_follow'): E('Quote follow-up', 'Any questions on quote {quote_no}?',
      f"Hello {{name}},\n\nI wanted to check whether you had any questions about quote {{quote_no}}.\n\nIf {v['quote_adjust']}, tell me and I will revise it.\n\n{{company}}"),
    ('revenue', 'email', 'quote_sent'): E('Quote sent', 'Your quote {quote_no} from {company}',
      f"Hello {{name}},\n\nThank you for asking. Quote {{quote_no}} for {{total}} is attached. It is valid until {{valid_until}}.\n\n{v['quote_line']} To go ahead, reply to this email or click accept.\n\n{{company}}"),
    ('revenue', 'sms', 'pack_message'): S('Price list update', f"{{company}}: our new trade price list starts {{date}}. Place your {o} before then to buy at current prices."),
    ('scheduler', 'email', 'confirmed'): E(f'{SL} booked', f'Your {sl} is booked for {{date}}',
      f"Hello {{name}},\n\nYour {sl} is booked for {{date}} at {{time}}.\n\nAdd it to your calendar with the link below. To change it, use the same link. {v['slot_line']}\n\n{{company}}"),
    ('scheduler', 'email', 'no_show'): E(f'Missed {sl}', 'We missed you today',
      f"Hello {{name}},\n\nWe had your {sl} booked for {{time}} today, but {v['noshow_line']}.\n\nReply to this email and we will book another time.\n\n{{company}}"),
    ('scheduler', 'email', 'recall'): E('Time to book again', 'Time to book your next {service}',
      f"Hello {{name}},\n\nIt is time to book your next {{service}}. {v['recall_line']}\n\nPick a time that suits you here: {{link}}\n\n{{company}}"),
    ('scheduler', 'email', 'reminder'): E('Booking reminder email', 'Reminder: {service} on {date}',
      f"Hello {{name}},\n\nThis is a reminder of your {{service}} on {{date}} at {{time}}.\n\n{v['remind_line']} If you need to change or cancel, reply to this email.\n\n{{company}}"),
    ('scheduler', 'sms', 'reminder_24h'): S('Reminder 24 hours before', f"{{company}}: your {sl} is tomorrow at {{time}}. Reply C to confirm or R to rearrange."),
    ('scheduler', 'sms', 'reminder_2h'): S('Reminder 2 hours before', f"{{company}}: see you at {{time}} today for your {sl}."),
    }


def build(short):
    code = 'wholesale_7.wholesale_trade.' + short
    v = T[short]
    src = json.load(open(os.path.join(HERE, 'in', code + '.json'), encoding='utf-8'))
    g = generic(v)
    g.update(v['special'])
    out = []
    for x in src:
        k = (x['module_key'], x['kind'], x['key'])
        if k not in g: sys.exit(f'no text for {k}')
        r = g[k]
        out.append({'module_key': k[0], 'kind': k[1], 'key': k[2], 'title': r['title'], 'body': r['body']})
    json.dump(out, open(os.path.join(HERE, 'out', code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(code, len(out))


for s in sys.argv[1:]: build(s)
