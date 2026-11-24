import json, os, sys, subprocess
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
PFX = 'information_9.data_analytics.'


def common(p):
    w = p['work']; pr = p['project']; mt = p['meeting']
    return {
        'invoice_sent': (p['inv_title'], 'Invoice {invoice_no} from {company}',
            "Hello {name},\n\nHere is invoice {invoice_no} for {total}, covering " + p['inv_lines'] + ". It is due on {due_date}.\n\nYou can pay online with the link below. If your finance team needs a PO number on it, reply and we will reissue it.\n\nThank you,\n{company}"),
        'receipt': ('Payment received', 'Payment received, thank you',
            "Hello {name},\n\nThank you. We received {amount} on {date} against invoice {invoice_no}. Your balance with us is now {balance}.\n\n{company}"),
        'reminder_1': ('Invoice due soon', 'Reminder: invoice {invoice_no} is due',
            "Hello {name},\n\nA short reminder that invoice {invoice_no} for {total} is due on {due_date}. If it is already in your payment run, thank you, and please ignore this note.\n\n{company}"),
        'reminder_2': ('Invoice overdue', 'Invoice {invoice_no} is now overdue',
            "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please arrange payment today, or reply if something needs fixing, such as " + p['dispute'] + ".\n\n{company}"),
        'reminder_final': ('Final notice before work pauses', 'Final notice: invoice {invoice_no}',
            "Hello {name},\n\nWe still have not received payment for invoice {invoice_no} ({total}). If it is not paid within 7 days we will pause further work, including " + p['pause'] + ", and may pass the debt to collection.\n\nPlease reply now if there is a problem we can sort out first.\n\n{company}"),
        'common': (p['common_title'], p['common']),
        'auto_reply': ('Out-of-hours reply',
            "Thanks for contacting {company}. Our team is offline now and will reply when we open at {open_time}."),
        'incident': (p['incident_title'],
            "{company}: we are fixing " + p['incident'] + " affecting {service}. Next update by {time}."),
        'renewal_due': (p['renewal_title'], 'Your agreement renews on {renewal_date}',
            "Hello {name},\n\nYour agreement with {company} renews on {renewal_date}.\n\n" + p['renewal'] + " Reply before then and we will check the scope still fits.\n\n{company}"),
        'birthday': ('Birthday greeting', 'Happy birthday from {company}',
            "Hello {name},\n\nEveryone at {company} wishes you a happy birthday. " + p['birthday'] + "\n\n{company}"),
        'review_ask': ('Ask for a review', 'Would you write a short review?',
            "Hello {name},\n\nIf our " + w + " helped your team, would you take a minute to write a short review? " + p['review'] + " It helps a small firm like ours a lot.\n\nThank you,\n{company}"),
        'thank_you': ('Thank you after ' + ('an ' if pr[0] in 'aeiou' else 'a ') + pr, 'Thank you from {company}',
            "Hello {name},\n\nThank you for working with us on your " + pr + ". We hope " + p['thanks'] + "\n\nIf anything is unclear or not working as expected, reply any time.\n\n{company}"),
        'welcome': ('Welcome new client', 'Welcome to {company}',
            "Hello {name},\n\nWelcome to {company}. Your account is ready. Below you will find " + p['onboard'] + ", the name of your support contact and our status page.\n\nReply to this email with any questions before we start.\n\n{company}"),
        'win_back': ('Win back a past client', p['winback_subject'],
            "Hello {name},\n\nIt has been a while since we last worked together. " + p['winback'] + "\n\nIf you would like a fresh look, reply and we can set up a short call.\n\n{company}"),
        'thank_you_sms': ('Thank-you text',
            "{company}: thank you for working with us on your " + pr + ", {name}. Reply here if you need anything."),
        'first_touch': ('First touch to a lead', 'A quick idea for {lead_company}',
            "Hello {name},\n\nI noticed {reason}. " + p['first_touch'] + "\n\n{company} helps businesses like yours with this. Would a short call this week be useful?\n\n{company}"),
        'follow_up': ('Lead follow-up', 'Following up on my last note',
            "Hello {name},\n\nI am following up on my note about " + p['follow_topic'] + ". If now is not the right time, reply and tell me when to check back.\n\n{company}"),
        'newsletter': ('Monthly newsletter', 'News from {company} this month',
            "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nIf any of it is relevant to " + p['news_topic'] + " and you want to talk it through, reply to this email.\n\n{company}"),
        'offer': ('Seasonal offer', '{offer_title} at {company}',
            "Hello {name},\n\n{offer_text}\n\nThis offer ends {end_date}. Reply if you would like to talk about how it fits " + p['news_topic'] + ".\n\n{company}"),
        'offer_sms': ('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
        'pack_message': ('Weekly ' + pr + ' status', "{company}: weekly status on your " + pr + ": {summary}."),
        'quote_follow': ('Quote follow-up', 'Any questions about quote {quote_no}?',
            "Hello {name},\n\nI wanted to check whether you had questions about quote {quote_no}. If the scope needs to change, for example " + p['scope'] + ", tell me and I will revise it.\n\n{company}"),
        'quote_sent': ('Quote sent', 'Your quote from {company}',
            "Hello {name},\n\nThank you for your time on the call. Quote {quote_no} for {total} is attached and sets out the " + w + " we discussed. It is valid until {valid_until}.\n\nReply or click accept to go ahead.\n\n{company}"),
        'confirmed': (mt.capitalize() + ' booked', 'Your ' + mt + ' is booked for {date}',
            "Hello {name},\n\nYour " + mt + " with us is booked for {date} at {time}. Add it to your calendar with the link below. To change the time, use the same link.\n\n" + p['prep'] + "\n\n{company}"),
        'no_show': ('Missed meeting', 'We missed you today',
            "Hello {name},\n\nWe had your " + mt + " booked for {time} today but did not see you on the call. Would you like to pick another time? Reply and we will send some options.\n\n{company}"),
        'recall': ('Time to book again', 'Time to book your next {service}',
            "Dear {name},\n\nIt is time to book your next {service}. " + p['recall'] + " Choose a time that suits you here: {link}\n\n{company}"),
        'reminder': ('Meeting reminder email', 'Reminder: {service} on {date}',
            "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}. " + p['prep'] + "\n\nIf you need to change or cancel, please reply to this email.\n\n{company}"),
        'reminder_24h': ('Reminder 24 hours before',
            "{company}: reminder of your " + mt + " tomorrow at {time}. Reply C to confirm or R to rearrange."),
        'reminder_2h': ('Reminder 2 hours before',
            "{company}: speak to you at {time} today for your " + mt + "."),
    }


def build(code, p, spec):
    T = common(p); T.update(spec)
    src = json.load(open(os.path.join(ROOT, 'in', code + '.json'), encoding='utf-8'))
    out = []; miss = []
    for r in src:
        if r['key'] not in T: miss.append(r['key']); continue
        v = T[r['key']]
        if r['kind'] == 'email': body = {'subject': v[1], 'body': v[2]}
        elif r['kind'] == 'canned': body = {'replies': v[1]}
        else: body = {'body': v[1]}
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': v[0], 'body': body})
    if miss: print(code, 'MISSING', miss); return
    json.dump(out, open(os.path.join(ROOT, 'out', code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    subprocess.run([sys.executable, os.path.join(ROOT, 'check.py'), code])


def send(subject, intro, fields, outro):
    return "Hello {name},\n\n" + intro + "\n\n" + "\n".join(fields) + "\n\n" + outro + "\n\n{company}"
