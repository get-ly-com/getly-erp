import json, os, sys, importlib.util
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
G = 'manufacturing_4.electronics_electrical_manufacturing.'


def an(w):
    return ('an ' if w[0].lower() in 'aeiou' or w.startswith('IT') or w.startswith('OEM') else 'a ') + w


def common(p):
    n = "Hello {name},\n\n"
    s = "\n\n{company}"
    return {
        'invoice_sent': (f"Invoice for {p['things']}", 'Invoice {invoice_no} from {company}',
            n + f"Invoice {{invoice_no}} for {{total}} is attached for your {p['things']}. It is due on {{due_date}}.\n\nYou can pay online with the link below. Please quote the invoice number or your PO when you pay." + s),
        'receipt': (f"{p['Short']} payment received", 'Payment received, thank you',
            n + f"Thanks, we received {{amount}} on {{date}} for invoice {{invoice_no}}. Your balance is now {{balance}}.\n\nNothing more is needed on this invoice." + s),
        'reminder_1': (f"{p['Short']} invoice due soon", 'Invoice {invoice_no} is due soon',
            n + "A reminder that invoice {invoice_no} for {total} is due on {due_date}.\n\nIf you have already paid, thank you, and please ignore this." + s),
        'reminder_2': (f"{p['Short']} invoice overdue", 'Invoice {invoice_no} is overdue',
            n + f"Invoice {{invoice_no}} for {{total}} was due on {{due_date}} and is now {{days_overdue}} days overdue.\n\nPlease pay today, or reply if the {p['inv_check']} on the invoice look wrong." + s),
        'reminder_final': (f"Final notice on {p['short']} invoice", 'Final notice: invoice {invoice_no}',
            n + f"We have not received payment for invoice {{invoice_no}} ({{total}}).\n\nUnless it is paid within 7 days, we will pause further {p['work']} on your account and may pass the debt to collection.\n\nIf there is a problem with the {p['things']} or the invoice, reply today." + s),
        'common': (f"{p['Short']} customer replies", [
            f"Thanks, I am checking with {p['floor']} now.",
            f"Could you send your PO number or {p['ref']} so I can find your {p['things']}?",
            f"Sorry about the problem with these {p['things']}. Here is what we will do: ...",
            f"Good, that is sorted. Anything else on this {p['job']}?"]),
        'auto_reply': ('Out-of-hours reply',
            f"{{company}}: thanks for your message. The office is closed now and we will reply about your {p['things']} when we open at {{open_time}}."),
        'renewal_due': (f"{p['Short']} agreement renewal", 'Your supply agreement renews on {renewal_date}',
            n + f"Your {p['agreement']} with {{company}} renews on {{renewal_date}}.\n\nIf your {p['renew_items']} are changing, reply before then and we will update it." + s),
        'birthday': (f"Birthday note to {an(p['short'])} customer", 'Happy birthday from {company}',
            n + f"Happy birthday from everyone at {{company}}, {p['team']}." + s),
        'review_ask': (f"Ask {an(p['short'])} customer for a review", f"How did your {p['things']} work out?",
            n + f"If your last {p['things']} did the job, would you write a short review of {{company}}? {p['reviewers']} find it useful to hear about {p['review_on']}.\n\nThank you,\n{{company}}"),
        'thank_you': ('Thank you after delivery', 'Thank you from {company}',
            n + f"Thank you for your order. {p['hope']}\n\nIf anything is off, reply with the PO or {p['ref']} and we will look at it." + s),
        'welcome': (f"Welcome a new {p['short']} customer", 'Welcome to {company}',
            n + f"Thank you for your first order with {{company}}. {p['welcome']}\n\nReply here if you have any questions about your order." + s),
        'win_back': (f"Win back a lapsed {p['short']} customer", p['wb_subject'],
            n + f"It has been a while since your last order. {p['win_back']}" + s),
        'thank_you_sms': ('Thank-you text',
            f"{{company}}: thanks for your {p['short']} order, {{name}}. Reply here with the PO number if you need anything."),
        'first_touch': (f"First touch to {an(p['lead_kind'])}", p['ft_subject'],
            n + f"I noticed {{reason}}. {{company}} {p['ft_line']}\n\nWould a short call this week be useful, or would you rather send {p['ft_send']} for a quote?" + s),
        'follow_up': ('Lead follow-up', f"Following up on your {p['things']}",
            n + f"Following up on my last note. If you have no {p['things']} to source right now, reply and I will check back later." + s),
        'newsletter': (f"Monthly {p['short']} news", 'This month at {company}',
            n + f"Here is what is new at {{company}} this month: {{news}}.\n\nQuestions about how it affects your next {p['job']}? Just reply." + s),
        'offer': (f"{p['Short']} offer", '{offer_title} at {company}',
            n + f"{{offer_text}}\n\nThe offer ends {{end_date}}. {p['offer_act']}" + s),
        'offer_sms': ('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
        'quote_follow': ('Quote follow-up', f"Questions about your {p['short']} quote?",
            n + f"Did quote {{quote_no}} cover what you need? If you want to change the {p['quote_items']}, tell me and I will requote." + s),
        'quote_sent': ('Quote sent', f"Your {p['short']} quote from {{company}}",
            n + f"Thanks for sending your requirements. Quote {{quote_no}} for {{total}} is attached and is valid until {{valid_until}}.\n\nReply or click accept and {p['next_step']}." + s),
        'confirmed': (f"{p['call_title']} confirmed", 'Your call is booked for {date}',
            n + f"Your call with {p['engineer']} is booked for {{date}} at {{time}}. Add it to your calendar with the link below. Use the same link to change it." + s),
        'no_show': ('Missed call', 'We missed you today',
            n + f"We had a call booked at {{time}} today but could not reach you. Would you like another time to go through {p['call_topic']}?" + s),
        'recall': ('Time to book a review', 'Time to book your next {service}',
            "Dear {name},\n\nIt is time to book your next {service}. " + p['recall_why'] + " Choose a slot that suits you here: {link}" + s),
        'reminder': ('Meeting reminder email', 'Reminder: {service} on {date}',
            "Dear {name},\n\nA reminder of your {service} with us on {date} at {time}. " + p['remind_bring'] + "\n\nIf you need to change or cancel, reply to this email." + s),
        'reminder_24h': ('Reminder 24 hours before',
            f"{{company}}: your call about your {p['things']} is tomorrow at {{time}}. Reply C to confirm or R to rearrange."),
        'reminder_2h': ('Reminder 2 hours before',
            f"{{company}}: speak at {{time}} today about your {p['things']}."),
        'dispatch': (f"{p['Things']} shipped",
            f"{{company}}: your {p['things']} for order {{order_no}} left our factory today. Expected delivery {{eta}}."),
        'pack_message': (f"{p['Things']} ready to ship",
            f"{{company}}: {p['things']} for order {{order_no}} are {p['packed']} and ready to ship on {{date}}."),
    }


for short in sys.argv[1:]:
    code = G + short
    spec = importlib.util.spec_from_file_location('t', os.path.join(HERE, 'p_' + short + '.py'))
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    T = common(m.P); T.update(m.T)
    src = json.load(open(os.path.join(ROOT, 'in', code + '.json'), encoding='utf-8'))
    out = []
    for r in src:
        v = T[r['key']]
        if r['kind'] == 'email': body = {'subject': v[1], 'body': v[2]}
        elif r['kind'] == 'canned': body = {'replies': v[1]}
        else: body = {'body': v[1]}
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': v[0], 'body': body})
    missing = set(m.T) - {r['key'] for r in src}
    if missing: print('unused', missing)
    json.dump(out, open(os.path.join(ROOT, 'out', code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(short, len(out))
