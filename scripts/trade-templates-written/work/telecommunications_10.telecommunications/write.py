import json, os, sys
from build import inputs, ROOT, G

def E(title, subject, body): return ('email', title, {'subject': subject, 'body': body})
def S(title, body): return ('sms', title, {'body': body})
def C(title, replies): return ('canned', title, {'replies': replies})

def details(intro, lines, close):
    return 'Hello {name},\n\n' + intro + '\n\n' + '\n'.join(lines) + '\n\n' + close + '\n\n{company}'

def generic(v):
    c, s = v['cust'], v['svc']
    r = {
        'invoice_sent': E('Invoice sent', 'Invoice {invoice_no} from {company}',
            'Hello {name},\n\nInvoice {invoice_no} for ' + v['inv'] + ' is attached. The total is {total}, due on {due_date}.\n\nYou can pay online with the link below. If any line does not match what you expected, reply and we will check it.\n\n{company}'),
        'receipt': E('Payment receipt', 'Payment received for invoice {invoice_no}',
            'Hello {name},\n\nThank you. We received {amount} on {date} against invoice {invoice_no}.\n\nYour balance on the account is now {balance}. Keep this email for your records.\n\n{company}'),
        'reminder_1': E('Payment reminder (friendly)', 'Reminder: invoice {invoice_no} is due',
            'Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}.\n\nIf you have already paid, thank you and please ignore this. If you have a question about the charges, reply and our billing team will look at it.\n\n{company}'),
        'reminder_2': E('Payment reminder (overdue)', 'Invoice {invoice_no} is now overdue',
            'Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.\n\nPlease pay today. If something on the invoice is wrong or you need to talk about payment, reply to this email so we can sort it out.\n\n{company}'),
        'reminder_final': E('Final notice', 'Final notice: invoice {invoice_no}',
            'Hello {name},\n\nWe still have not received payment for invoice {invoice_no} ({total}).\n\nUnless it is paid within 7 days we will ' + v['pause'] + ' and may pass the debt to collection. If you have already paid or want to agree a plan, reply now.\n\n{company}'),
        'common': C('Saved replies', [
            'Thanks, I am looking into this now.',
            'Could you send your ' + v['ref'] + ' so I can check?',
            'Sorry for the trouble. Here is what we will do next: ...',
            'Glad that is sorted. Is there anything else I can help with?']),
        'auto_reply': S('Out-of-hours reply', '{company}: thanks for your message. We are closed now and will reply when we open at {open_time}.' + v.get('auto_extra', '')),
        'outage_sms': S('Outage notice', v['outage']),
        'renewal_due': E('Renewal coming up', 'Your ' + v['agreement'] + ' renews on {renewal_date}',
            'Hello {name},\n\nYour ' + v['agreement'] + ' with {company} renews on {renewal_date}.\n\n' + v['renew_tip'] + ' Reply before then if you would like to change anything.\n\n{company}'),
        'birthday': E('Birthday greeting', 'Happy birthday from {company}',
            'Hello {name},\n\nEveryone at {company} wishes you a happy birthday. Thank you for being one of our ' + c + 's.\n\n{company}'),
        'review_ask': E('Ask for a review', 'How did we do?',
            'Hello {name},\n\nWould you take a minute to say how ' + v['review'] + ' went with {company}? A short review helps other ' + c + 's choose, and tells us what to improve.\n\nThank you,\n{company}'),
        'thank_you': E('Thank you after ' + v['job'], 'Thank you from {company}',
            'Hello {name},\n\nThank you for choosing {company} for your ' + v['job_l'] + '. We hope everything is working as you expected.\n\nIf anything is not right, reply to this email and we will pick it up.\n\n{company}'),
        'welcome': E('Welcome new ' + c, 'Welcome to {company}',
            'Dear {name},\n\nWelcome to {company}. Your ' + s + ' will be active on {start_date}.\n\nYour contract summary and how to get help are attached. ' + v['welcome_tip'] + '\n\n{company}'),
        'win_back': E('Win back a lapsed ' + c, 'It has been a while, {name}',
            'Hello {name},\n\nIt has been a while since we last worked together on your ' + v['job_l'] + '. A few things have changed at {company} since then.\n\nIf you would like to talk about what you need now, reply and we will set up a call.\n\n{company}'),
        'thank_you_sms': S('Thank-you text', '{company}: thanks {name}, your ' + v['job_l'] + ' is done. Reply here if anything is not working.'),
        'first_touch': E('First touch to a lead', 'A quick idea for {lead_company}',
            'Hello {name},\n\nI noticed {reason}. {company} works with ' + v['lead'] + ' on exactly this.\n\nWould a short call this week be useful to see if we can help?\n\n{company}'),
        'follow_up': E('Lead follow-up', 'Following up on my last note',
            'Hello {name},\n\nJust following up on my last note about ' + v['lead_topic'] + '.\n\nIf now is not the right time, reply and I will check back later.\n\n{company}'),
        'newsletter': E('Monthly newsletter', 'News from {company} this month',
            'Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nReply if you would like to talk about any of it.\n\n{company}'),
        'offer': E('Seasonal offer', '{offer_title} at {company}',
            'Hello {name},\n\n{offer_text}\n\nThe offer ends {end_date}. Reply to this email and we will check how it applies to your ' + v['offer_on'] + '.\n\n{company}'),
        'offer_sms': S('Offer text', '{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.'),
        'quote_follow': E('Quote follow-up', 'Any questions about quote {quote_no}?',
            'Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}.\n\nIf ' + v['quote_adj'] + ' has changed, tell me and I will update the quote to match.\n\n{company}'),
        'quote_sent': E('Quote sent', 'Your quote from {company}',
            'Hello {name},\n\nThank you for asking. Quote {quote_no} for ' + v['quote_for'] + ' is attached. The total is {total} and it is valid until {valid_until}.\n\nReply or click accept to go ahead, and we will confirm the next steps.\n\n{company}'),
        'confirmed': E('Booking confirmed', 'Your ' + v['visit'] + ' is booked for {date}',
            'Hello {name},\n\nYour ' + v['visit'] + ' is booked for {date} at {time}.\n\n' + v['visit_tip'] + ' Add it to your calendar with the link below. To change it, use the same link.\n\n{company}'),
        'no_show': E('Missed booking', 'We missed you today',
            'Hello {name},\n\nWe had your ' + v['visit'] + ' booked for {time} today, but ' + v['missed'] + '.\n\nReply to this email and we will find another time that suits you.\n\n{company}'),
        'recall': E('Time to book again', 'Time to book your next {service}',
            'Dear {name},\n\nIt is time to book your next {service}. ' + v['recall_why'] + '\n\nBook a time that suits you here: {link}\n\n{company}'),
        'reminder': E('Appointment reminder email', 'Reminder: {service} on {date}',
            'Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\n' + v['visit_tip'] + ' If you need to change or cancel, please reply to this email.\n\n{company}'),
        'reminder_24h': S('Reminder 24 hours before', '{company}: your ' + v['visit'] + ' is tomorrow at {time}. Reply C to confirm or R to rearrange.'),
        'reminder_2h': S('Reminder 2 hours before', '{company}: see you at {time} today for your ' + v['visit'] + '.'),
        'cancel': E('Cancellation confirmed', 'Your {plan} plan has been cancelled',
            'Hello {name},\n\nWe have cancelled your {plan} plan. It ends on {end_date}' + v['cancel_extra'] + '.\n\nWe are sorry to see you go. If you have a moment, reply and tell us why.\n\n{company}'),
        'failed': E('Payment failed', 'We could not take your payment',
            'Hello {name},\n\nYour payment for {plan} did not go through.\n\nPlease update your card here so your ' + s + ' is not interrupted: {link}\n\n{company}'),
        'plan_change': E('Plan changed', 'Your {company} plan has changed',
            'Hi {name},\n\nYour plan with {company} is now {plan} at {amount}.\n\nThe change shows on your next bill. Thank you for staying with us.\n\n{company}'),
        'renewal': E('Renewal notice', 'Your plan renews on {renewal_date}',
            'Hello {name},\n\nYour {plan} plan renews on {renewal_date} for {amount}.\n\nYou do not need to do anything. Reply if you would like to review it first.\n\n{company}'),
        'trial_ending': E('Trial ending', 'Your trial ends on {end_date}',
            'Hi {name},\n\nYour trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}, and you do not need to do anything to keep it.\n\nIf you would rather not continue, you can cancel before then.\n\n{company}'),
        'pack_message': S('Bill ready', v.get('bill', '{company}: your bill of {amount} is ready. Pay by {due_date} to keep your ' + s + ' running.')),
    }
    return r

def run(t, v, custom):
    rows = inputs(t)
    g = generic(v)
    g.update(custom)
    out = []
    for r in rows:
        kind, title, body = g[r['key']]
        assert kind == r['kind'], r['key']
        out.append({'module_key': r['module_key'], 'kind': kind, 'key': r['key'], 'title': title, 'body': body})
    json.dump(out, open(os.path.join(ROOT, 'out', G + t + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(t, len(out))
