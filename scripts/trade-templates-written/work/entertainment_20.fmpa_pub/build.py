import json, os, sys, re
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
from trades import TRADES

N = "Hello {name},\n\n"
S = "\n\n{company}"


def base(c):
    T = {
        'invoice_sent': ('Invoice sent', 'Invoice {invoice_no} for ' + c['inv_short'],
            N + "Here is invoice {invoice_no} for {total}, covering " + c['inv_cover'] + ". It is due on {due_date}.\n\nYou can pay online with the link below. If a line does not match what we agreed, reply and we will check it.\n\nThank you for working with {company}."),
        'receipt': ('Payment receipt', 'Payment received, thank you',
            N + "Thank you. We received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.\n\nWe have filed this with " + c['file_with'] + "." + S),
        'reminder_1': ('Payment reminder (friendly)', 'Invoice {invoice_no} is due soon',
            N + "A short reminder that invoice {invoice_no} for {total} is due on {due_date}. It covers " + c['inv_cover'] + ".\n\nIf you have already paid, thank you, and please ignore this." + S),
        'reminder_2': ('Payment reminder (overdue)', 'Invoice {invoice_no} is now overdue',
            N + "Invoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.\n\nPlease pay today using the link on the invoice. If something on it looks wrong, reply and tell us so we can put it right." + S),
        'reminder_final': ('Final notice', 'Final notice: invoice {invoice_no}',
            N + "We still have not received payment for invoice {invoice_no} ({total}).\n\nIf it is not paid within 7 days, we will pause " + c['pause'] + " and may pass the debt to collection. If there is a problem we do not know about, reply now so we can talk it through." + S),
        'common': ('Saved replies', [
            "Thanks, I am checking that now and will come back to you shortly.",
            "Could you send me " + c['ref'] + " so I can find it?",
            "Sorry about that. Here is what we will do: ...",
            "Glad that is sorted. Is there anything else I can help with on " + c['common_end'] + "?"]),
        'auto_reply': ('Out-of-hours reply',
            "{company}: thanks for your message. " + c['auto'] + " We will reply when we open at {open_time}."),
        'renewal_due': (c['agreement'][0].upper() + c['agreement'][1:] + ' renewal coming up', 'Your ' + c['agreement'] + ' renews on {renewal_date}',
            N + "Your " + c['agreement'] + " with {company} renews on {renewal_date}.\n\nIf you want to change anything before then, such as " + c['renew_items'] + ", reply to this email and we will go through it with you." + S),
        'birthday': ('Birthday greeting', 'Happy birthday from {company}',
            N + "Everyone at {company} wishes you a very happy birthday. " + c['bday'] + S),
        'review_ask': ('Ask for a review', 'How was ' + c['review_subj'] + '?',
            N + "Would you take two minutes to write a short review of {company}? " + c['review_what'] + "\n\nHonest reviews help other " + c['peers'] + " decide, and they show us what to improve." + S),
        'thank_you': ('Thank you after ' + c['thing_title'].lower(), 'Thank you from {company}',
            N + c['thanks'] + "\n\nIf anything was not as you expected, reply to this email and we will look at it." + S),
        'welcome': ('Welcome new ' + c['cust_title'], c['welcome_subj'],
            N + c['welcome'] + S),
        'win_back': ('Win back a lapsed ' + c['cust_title'], 'It has been a while, {name}',
            N + c['winback'] + "\n\nIf something put you off last time, reply and tell us. We read every answer." + S),
        'thank_you_sms': ('Thank-you text', "{company}: hi {name}, " + c['thanks_sms'][0].lower() + c['thanks_sms'][1:] + " Reply here if you need anything."),
        'first_touch': ('First touch to a lead', 'A quick idea for {lead_company}',
            N + "I noticed {reason}. " + c['lead_help'] + "\n\nWould a short call this week be useful? If it is not a priority right now, just say so." + S),
        'follow_up': ('Lead follow-up', 'Following up on my last note',
            N + "Following up on my last email about " + c['lead_topic'] + ". If now is not the right time, reply and I will check back in a few months.\n\nThanks"),
        'newsletter': ('Monthly newsletter', 'This month at {company}',
            N + "Here is what is new at {company} this month: {news}.\n\n" + c['news_tail'] + S),
        'offer': ('Seasonal offer', '{offer_title} at {company}',
            N + "{offer_text}\n\nThis offer ends on {end_date}. " + c['offer_tail'] + S),
        'offer_sms': ('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
        'quote_follow': (c['quote_word'][0].upper() + c['quote_word'][1:] + ' follow-up', 'Any questions about ' + c['quote_word'] + ' {quote_no}?',
            N + "I wanted to check whether you had any questions about " + c['quote_word'] + " {quote_no}. " + c['quote_adjust'] + S),
        'quote_sent': (c['quote_word'][0].upper() + c['quote_word'][1:] + ' sent', 'Your ' + c['quote_word'] + ' from {company}',
            N + "Thank you for asking. Your " + c['quote_word'] + " {quote_no} for {total} is attached and is valid until {valid_until}. " + c['quote_covers'] + "\n\nReply or click accept to go ahead." + S),
        'confirmed': (c['booking'][0].upper() + c['booking'][1:] + ' confirmed', 'Your ' + c['booking'] + ' is confirmed for {date}',
            N + "Your " + c['booking'] + " is confirmed for {date} at {time}. " + c['confirm_tail'] + "\n\nAdd it to your calendar with the link below. To change it, use the same link." + S),
        'no_show': ('Missed ' + c['booking'], 'We missed you today',
            N + "We had you down for " + c['booking_a'] + " at {time} today and did not see you. " + c['noshow_tail'] + S),
        'recall': ('Time to book again', 'Time to book your next {service}',
            "Dear {name},\n\nIt is time to book your next {service}. " + c['recall_tail'] + " Pick a time that suits you here: {link}\n\n{company}"),
        'reminder': ('Reminder email', 'Reminder: {service} on {date}',
            "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}. " + c['remind_tail'] + "\n\nIf you need to change or cancel, please reply to this email.\n\n{company}"),
        'reminder_24h': ('Reminder the day before', "{company}: " + c['r24']),
        'reminder_2h': ('Reminder 2 hours before', "{company}: " + c['r2']),
    }
    return T


def build(code, c):
    src = json.load(open(os.path.join(ROOT, 'in', code + '.json'), encoding='utf-8'))
    T = base(c)
    T['trade_faq'] = ('Answers to common questions', c['faq'])
    T['trade_welcome'] = c['tw']
    T['pack_message'] = c['pack']
    T.update(c.get('extra', {}))
    out = []
    for r in src:
        k = r['key']
        b = r['body']
        if k.startswith('send_'):
            title, subj, intro, outro = c['sends'][k]
            lines = b['body'].split('\n\n')[2]
            nb = {'subject': subj, 'body': N + intro + "\n\n" + lines + "\n\n" + outro + S}
        else:
            t = T[k]
            title = t[0]
            if r['kind'] == 'canned':
                nb = {'replies': t[1]}
            elif r['kind'] == 'sms':
                nb = {'body': t[1]}
            else:
                nb = {'subject': t[1], 'body': t[2]}
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': k, 'title': title, 'body': nb})
    json.dump(out, open(os.path.join(ROOT, 'out', code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(code, len(out))


if __name__ == '__main__':
    for code, c in TRADES.items():
        if len(sys.argv) > 1 and not any(a in code for a in sys.argv[1:]):
            continue
        build(code, c)
