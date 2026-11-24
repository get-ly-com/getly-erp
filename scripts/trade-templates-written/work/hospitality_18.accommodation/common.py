"""Shared rows rewritten per trade, driven by each trade's own wording in V[trade]."""


def E(title, subject, body):
    return ('email', title, {'subject': subject, 'body': body})


def S(title, body):
    return ('sms', title, {'body': body})


def C(title, replies):
    return ('canned', title, {'replies': replies})


def common(v):
    g = v['guest']; st = v['stay']
    r = {}
    r['invoice_sent'] = E('Invoice sent', 'Invoice {invoice_no} from {company}',
        f"Hello {{name}},\n\nPlease find invoice {{invoice_no}} for {{total}}, due on {{due_date}}. {v['inv']}\n\nYou can pay online with the link below.\n\nThank you for {v['thanks_for']}.\n\n{{company}}")
    r['receipt'] = E('Payment receipt', 'Payment received, thank you',
        f"Hello {{name}},\n\nWe received {{amount}} on {{date}} for invoice {{invoice_no}}. Your balance is now {{balance}}.\n\n{v['receipt']}\n\n{{company}}")
    r['reminder_1'] = E('Payment reminder (friendly)', 'Reminder: invoice {invoice_no} is due',
        f"Hello {{name}},\n\nA short reminder that invoice {{invoice_no}} for {{total}} is due on {{due_date}}. {v['r1']}\n\nIf you have already paid, thank you, and please ignore this note.\n\n{{company}}")
    r['reminder_2'] = E('Payment reminder (overdue)', 'Invoice {invoice_no} is now overdue',
        f"Hello {{name}},\n\nInvoice {{invoice_no}} for {{total}} was due on {{due_date}} and is now {{days_overdue}} days overdue.\n\nPlease pay today. If something on the bill looks wrong, reply and we will go through it with you.\n\n{{company}}")
    r['reminder_final'] = E('Final notice', 'Final notice: invoice {invoice_no}',
        f"Hello {{name}},\n\nWe still have not received payment for invoice {{invoice_no}} ({{total}}). If it is not paid within 7 days, we will {v['final']} and may pass the debt to a collection agency.\n\nIf there is a problem with the bill, reply now so we can sort it out first.\n\n{{company}}")
    r['common'] = C('Saved replies', v['common'])
    r['auto_reply'] = S('Out-of-hours reply', v['auto'])
    r['renewal_due'] = E('Agreement renewal coming up', 'Your agreement renews on {renewal_date}',
        f"Hello {{name}},\n\nYour {v['agreement']} with {{company}} renews on {{renewal_date}}. {v['renew']}\n\nIf you would like to change anything before then, just reply to this email.\n\n{{company}}")
    r['birthday'] = E('Birthday greeting', 'Happy birthday from {company}',
        f"Hello {{name}},\n\nHappy birthday from all of us at {{company}}. {v['bday']}\n\n{{company}}")
    r['review_ask'] = E(f"Ask for a review after the {st}", f"How was your {st} at {{company}}?",
        f"Hello {{name}},\n\nThank you for staying with us. {v['review']}\n\nIf you have a minute, a short review helps other {g}s choose us and tells the team what to keep doing.\n\n{{company}}")
    r['thank_you'] = E(f"Thank you after the {st}", 'Thank you from {company}',
        f"Hello {{name}},\n\nThank you for your {st}. {v['thanks']}\n\nIf anything was not as you expected, reply to this email and I will look into it myself.\n\n{{company}}")
    r['welcome'] = E(f"Welcome a new {g}", 'Welcome to {company}',
        f"Hello {{name}},\n\nThank you for booking with {{company}}. {v['welcome']}\n\nJust reply to this email and we will be ready for you.\n\n{{company}}")
    r['win_back'] = E(f"Win back a past {g}", 'It has been a while since your last stay',
        f"Hello {{name}},\n\nIt has been a while since you stayed with us at {{company}}. {v['winback']}\n\nReply with your dates and we will check what is free.\n\n{{company}}")
    r['thank_you_sms'] = S('Thank-you text', f"{{company}}: thank you for staying with us, {{name}}. {v['sms_thanks']} Reply here if you need anything.")
    r['first_touch'] = E('First touch to a lead', 'A quick idea for {lead_company}',
        f"Hello {{name}},\n\nI noticed {{reason}}. {v['pitch']}\n\nWould a short call this week be useful?\n\n{{company}}")
    r['follow_up'] = E('Lead follow-up', 'Following up from {company}',
        f"Hello {{name}},\n\nI am following up on my last note about {v['follow']}. If now is not the right time, reply and I will check back later.\n\n{{company}}")
    r['newsletter'] = E('Monthly newsletter', 'News from {company} this month',
        f"Hello {{name}},\n\nHere is what is new at {{company}} this month: {{news}}.\n\n{v['news_close']}\n\n{{company}}")
    r['offer'] = E('Seasonal offer', '{offer_title} at {company}',
        f"Hello {{name}},\n\n{{offer_text}}\n\n{v['offer']} The offer ends {{end_date}}.\n\n{{company}}")
    r['offer_sms'] = S('Offer text', f"{{company}}: {{offer_title}}. Ends {{end_date}}. {v['offer_sms']} Reply STOP to opt out.")
    r['quote_follow'] = E('Quote follow-up', 'Any questions about your quote?',
        f"Hello {{name}},\n\nI wanted to check whether you have any questions about quote {{quote_no}}. {v['qf']}\n\n{{company}}")
    r['quote_sent'] = E('Quote sent', 'Your quote from {company}',
        f"Hello {{name}},\n\nThank you for asking. Your quote {{quote_no}} for {{total}} is attached and is valid until {{valid_until}}. {v['qs']}\n\nReply or click accept to go ahead.\n\n{{company}}")
    r['confirmed'] = E('Booking confirmed', f"Your {st} is booked for {{date}}",
        f"Hello {{name}},\n\nYour {st} is booked for {{date}}, arriving at {{time}}. Add it to your calendar with the link below. If you need to change it, use the same link.\n\n{v['conf']}\n\n{{company}}")
    r['no_show'] = E('Missed arrival', 'We missed you today',
        f"Hello {{name}},\n\nWe had you booked for {{time}} today, but you did not arrive. {v['ns']}\n\nWould you like to book another date?\n\n{{company}}")
    r['recall'] = E('Time to book again', 'Time to book your next {service}',
        f"Dear {{name}},\n\nIt is about time for your next {{service}} with us. {v['recall']} Choose dates that suit you here: {{link}}\n\n{{company}}")
    r['reminder'] = E('Booking reminder email', 'Reminder: {service} on {date}',
        f"Dear {{name}},\n\nThis is a reminder of your {{service}} on {{date}} at {{time}}. {v['rem']}\n\nIf you need to change or cancel, reply to this email.\n\n{{company}}")
    if v['pack_kind'] == 'link':
        r['pack_message'] = S('Pre-arrival text', f"{{company}}: your stay at {{property}} starts {{date}}. {v['pack']} Check in online: {{link}}")
    else:
        r['pack_message'] = S('Pre-arrival text', f"{{company}}: we look forward to welcoming you on {{date}}. Check-in is from {{time}}. {v['pack']}")
    r['reminder_24h'] = S(v['r24_title'], v['r24'])
    r['reminder_2h'] = S('Reminder on the day', v['r2'])
    r['abandoned'] = E('Booking left unfinished', 'Your booking is not finished yet',
        f"Hello {{name}},\n\nYou started a booking with us but did not finish it. Your details are saved. Complete your {st} here: {{basket_link}}\n\n{v['ab']}\n\n{{company}}")
    r['order_confirm'] = E('Online booking confirmed', 'Booking {order_no} is confirmed',
        f"Hello {{name}},\n\nThank you for booking with {{company}}. Your booking {{order_no}} is confirmed. {v['oc']}\n\n{{company}}")
    r['shipped'] = E('Arrival details sent', 'Your arrival details are ready',
        f"Hello {{name}},\n\nThe arrival details for booking {{order_no}} are ready. See them here: {{tracking_link}}\n\n{v['ship']}\n\n{{company}}")
    return r
