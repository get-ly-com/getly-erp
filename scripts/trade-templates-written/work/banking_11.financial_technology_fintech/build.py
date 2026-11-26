import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
G = 'banking_11.financial_technology_fintech.'
from trades import TRADES


def cap(x): return x[0].upper() + x[1:]


def base(c):
    """Shared rows, worded per trade from the slots in c."""
    n = "Hello {name},\n\n"
    s = "\n\n{company}"
    T = {
        'invoice_sent': (c.get('inv_title', 'Invoice sent'), 'Invoice {invoice_no} from {company}',
            n + "Invoice {invoice_no} for {total} is ready and due on {due_date}. It covers " + c['inv_cover'] + ", as listed on the invoice.\n\nYou can pay online with the link below. If a line does not match your records, reply and we will check it." + s),
        'receipt': ('Payment receipt', 'Payment received for invoice {invoice_no}',
            n + "Thank you. We received {amount} on {date} against invoice {invoice_no}. The balance on your " + c['acct'] + " is now {balance}.\n\nKeep this email for your records." + s),
        'reminder_1': ('Payment reminder (friendly)', 'Reminder: invoice {invoice_no} is due',
            n + "A short reminder that invoice {invoice_no} for {total} is due on {due_date}. It covers " + c['inv_cover'] + ".\n\nIf you have already paid, thank you, and please ignore this." + s),
        'reminder_2': ('Payment reminder (overdue)', 'Invoice {invoice_no} is now overdue',
            n + "Invoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.\n\nPlease pay today. If something on the invoice looks wrong, reply and tell us, and we will check it before we chase again." + s),
        'reminder_final': ('Final notice', 'Final notice: invoice {invoice_no}',
            n + "We still have not received payment for invoice {invoice_no} ({total}).\n\nIf it is not paid within 7 days, we will pause " + c['pause'] + " and may pass the debt to collection. If there is a problem we do not know about, reply now so we can sort it out first." + s),
        'common': ('Saved replies', [
            "Thanks, I am looking into this now and will come back to you shortly.",
            "Could you send " + c['ref'] + " so I can check?",
            c['sorry'] + " Here is what we will do: ...",
            "Glad that is sorted. Is there anything else on your " + c['acct'] + " I can help with?"]),
        'auto_reply': ('Out-of-hours reply',
            "{company}: thanks for your message. Our " + c['team'] + " is offline now and will reply when we open at {open_time}."),
        'renewal_due': (cap(c['agreement']) + ' renewal coming up', 'Your ' + c['agreement'] + ' renews on {renewal_date}',
            n + "Your " + c['agreement'] + " with {company} renews on {renewal_date}.\n\nIf you want to change anything before then, such as " + c['renew_items'] + ", reply to this email and we will go through it with you." + s),
        'birthday': ('Birthday greeting', 'Happy birthday from {company}',
            n + "Everyone at {company} wishes you a happy birthday. We hope you have a good day." + s),
        'review_ask': ('Ask for a review', 'How has {company} been for you?',
            n + "Would you take two minutes to write a short review of {company}? Tell other " + c['peers'] + " how " + c['review_what'] + " have gone for you.\n\nHonest reviews help others decide, and they show us what to fix." + s),
        'thank_you': ('Thank you after ' + c['thing_title'], 'Thank you from {company}',
            n + c['thanks'] + "\n\nIf anything was not as you expected, reply to this email and we will look at it." + s),
        'welcome': ('Welcome new ' + c['cust_title'], 'Welcome to {company}',
            "Dear {name},\n\nWelcome to {company}. " + c['welcome'] + "\n\nPlease keep your login private. We will never ask for your password or one-time codes, by email, text or phone." + s),
        'win_back': ('Win back a lapsed ' + c['cust_title'], 'It has been a while, {name}',
            n + c['winback'] + "\n\nIf something put you off last time, reply and tell us. We read every answer." + s),
        'thank_you_sms': ('Thank-you text',
            "{company}: thanks, {name}. " + c['thanks_sms'] + " Reply here if you need anything."),
        'first_touch': ('First touch to a lead', 'A quick idea for {lead_company}',
            n + "I noticed {reason}. " + c['lead_help'] + "\n\nWould a 20-minute call this week be useful? If it is not a priority right now, just say so." + s),
        'follow_up': ('Lead follow-up', 'Following up on my last note',
            n + "Following up on my last email about " + c['lead_topic'] + ". If now is not the right time, reply and I will check back in a few months." + s),
        'instalment': ('Instalment reminder',
            "{company}: your instalment of {amount} is due on {due_date}. Please make sure the money is in your account before then."),
        'newsletter': ('Monthly newsletter', 'What is new at {company} this month',
            n + "Here is what is new at {company} this month: {news}.\n\n" + c['news_tail'] + s),
        'offer': ('Seasonal offer', '{offer_title} at {company}',
            n + "{offer_text}\n\nThis offer ends on {end_date}. " + c['offer_tail'] + s),
        'offer_sms': ('Offer text',
            "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
        'quote_follow': (cap(c['quote_word']) + ' follow-up', 'Any questions about ' + c['quote_word'] + ' {quote_no}?',
            n + "I wanted to check whether you had any questions about " + c['quote_word'] + " {quote_no}. " + c['quote_adjust'] + s),
        'quote_sent': (cap(c['quote_word']) + ' sent', 'Your ' + c['quote_word'] + ' from {company}',
            n + "Thank you for asking. Your " + c['quote_word'] + " {quote_no} for {total} is attached and is valid until {valid_until}. " + c['quote_covers'] + "\n\nReply or click accept to go ahead." + s),
        'confirmed': ('Booking confirmed', 'Your ' + c['meet'] + ' is booked for {date}',
            n + "Your " + c['meet'] + " is booked for {date} at {time}. " + c['meet_prep'] + "\n\nAdd it to your calendar with the link below. To change the time, use the same link." + s),
        'no_show': ('Missed booking', 'Sorry we missed you today',
            n + "We had your " + c['meet'] + " booked for {time} today, but could not reach you. Would you like to pick another time? Reply and we will set it up." + s),
        'recall': ('Time to book again', 'Time to book your next {service}',
            "Dear {name},\n\nIt is time to book your next {service}. " + c['recall_why'] + " Pick a time that suits you here: {link}" + s),
        'reminder': ('Appointment reminder email', 'Reminder: {service} on {date}',
            "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}. " + c['meet_prep'] + "\n\nIf you need to change or cancel, please reply to this email." + s),
        'reminder_24h': ('Reminder 24 hours before',
            "{company}: reminder, your " + c['meet'] + " is tomorrow at {time}. Reply C to confirm or R to rearrange."),
        'reminder_2h': ('Reminder 2 hours before',
            "{company}: speak to you at {time} today for your " + c['meet'] + "."),
        'cancel': ('Cancellation confirmed', 'Your {plan} plan has been cancelled',
            n + "Your {plan} plan ends on {end_date}. " + c['cancel_tail'] + "\n\nIf you have a moment, reply and tell us why you left. It helps us improve." + s),
        'failed': ('Payment failed', 'We could not take your payment',
            n + "Your payment for the {plan} plan did not go through. Please update your card here: {link}\n\n" + c['failed_tail'] + s),
        'plan_change': ('Plan changed', 'Your {company} plan has changed',
            "Hi {name},\n\nYour plan with {company} is now {plan} at {amount}. " + c['plan_tail'] + "\n\nThank you for staying with us." + s),
        'renewal': ('Renewal notice', 'Your plan renews on {renewal_date}',
            n + "Your {plan} plan renews on {renewal_date} for {amount}. You do not need to do anything.\n\n" + c['renew_tail'] + s),
        'trial_ending': ('Trial ending', 'Your trial ends on {end_date}',
            "Hi {name},\n\nYour trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep it.\n\nIf you would rather not continue, you can cancel before then. " + c['trial_tail'] + s),
        'pack_message_subscriptions': ('Trial ending',
            "{company}: your trial ends in {days} days. Pick a plan to keep " + c['trial_keep'] + "."),
        'pack_message_finance': ('Repayment reminder',
            "{company}: your repayment of {amount} is due {due_date}. Please keep funds in your account. Thank you."),
    }
    return T


def build(short):
    code = G + short
    c = TRADES[short]
    T = base(c)
    T.update(c['rows'])
    src = json.load(open(os.path.join(ROOT, 'in', code + '.json'), encoding='utf-8'))
    out = []
    for r in src:
        k = r['key']
        if k == 'pack_message' and k not in c['rows']:
            k = 'pack_message_' + r['module_key']
        v = T[k]
        if r['kind'] == 'email':
            if r['key'].startswith('send_'):
                fields = '\n'.join(l for l in r['body']['body'].split('\n') if '{f:' in l)
                body = {'subject': v[1], 'body': "Hello {name},\n\n" + v[2] + '\n\n' + fields + '\n\n' + v[3] + "\n\n{company}"}
            else:
                body = {'subject': v[1], 'body': v[2]}
        elif r['kind'] == 'canned':
            body = {'replies': v[1]}
        else:
            body = {'body': v[1]}
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': v[0], 'body': body})
    sends = {k for k in c['rows'] if k.startswith('send_')}
    unused = sends - {r['key'] for r in src}
    if unused: print('unused', unused)
    json.dump(out, open(os.path.join(ROOT, 'out', code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    s = json.dumps(out, ensure_ascii=True, separators=(',', ':'))
    open(os.path.join(HERE, 'load_' + short + '.sql'), 'w', encoding='utf-8').write(
        "select core.load_written_templates('" + code + "', $tpl$" + s + "$tpl$::jsonb);")
    print(short, len(out))


if __name__ == '__main__':
    for a in sys.argv[1:]: build(a)
