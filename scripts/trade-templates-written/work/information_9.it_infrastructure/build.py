import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
G = 'information_9.it_infrastructure.'
from trades import TRADES

N = "Hello {name},\n\n"
S = "\n\n{company}"


def base(c):
    """Shared rows keyed by (module, kind, key), worded per trade from the slots in c."""
    c = dict({k: '' for k in ('cancel_tail','failed_tail','plan_tail','renew_tail','trial_tail')}, **c)
    T = {
        ('accounting', 'email', 'invoice_sent'): (c.get('inv_title', 'Invoice sent'), 'Invoice {invoice_no} from {company}',
            N + "Here is invoice {invoice_no} for {total}, due on {due_date}. It covers " + c['inv_cover'] + ".\n\nYou can pay online with the link below. If a line does not match " + c['inv_match'] + ", reply and we will check it.\n\nThank you,\n{company}"),
        ('accounting', 'email', 'receipt'): ('Payment received', 'Payment received, thank you',
            N + "Thank you. We received {amount} on {date} against invoice {invoice_no}. The balance on your " + c['acct'] + " is now {balance}.\n\nKeep this email for your accounts team." + S),
        ('accounting', 'email', 'reminder_1'): ('Payment reminder (friendly)', 'Reminder: invoice {invoice_no} is due',
            N + "A short reminder that invoice {invoice_no} for {total} is due on {due_date}. It covers " + c['inv_cover'] + ".\n\nIf your accounts team has already paid it, thank you, and please ignore this." + S),
        ('accounting', 'email', 'reminder_2'): ('Invoice overdue', 'Invoice {invoice_no} is now overdue',
            N + "Invoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.\n\nPlease arrange payment today. If something on the invoice needs fixing, such as " + c['query_eg'] + ", reply and we will sort it before we chase again." + S),
        ('accounting', 'email', 'reminder_final'): ('Final notice', 'Final notice: invoice {invoice_no}',
            N + "We still have not received payment for invoice {invoice_no} ({total}).\n\nUnless it is paid within 7 days, we will pause " + c['pause'] + " and may pass the debt to collection. If there is a problem we do not know about, reply now so we can deal with it first." + S),
        ('chat', 'canned', 'common'): ('Saved replies', [
            "Thanks, I am looking into this now and will come back to you shortly.",
            "Could you send " + c['ref'] + " so I can check?",
            "Sorry for the trouble. Here is what we will do: ...",
            "Good, that is sorted. Is there anything else on your " + c['acct'] + " I can help with?"]),
        ('chat', 'sms', 'auto_reply'): ('Out-of-hours reply',
            "{company}: thanks for your message. Our " + c['team'] + " is closed now and will reply when we open at {open_time}."),
        ('chat', 'sms', 'incident'): ('Incident update',
            "{company}: we are working on " + c['incident'] + " affecting {service}. Next update by {time}."),
        ('chat', 'sms', 'pack_message'): (c.get('pack_title', 'Ticket resolved'),
            c.get('pack_sms', "{company}: ticket {ref} is resolved. If the problem comes back, reply here and we will reopen it.")),
        ('crm', 'sms', 'pack_message'): (c.get('pack_title', 'Ticket resolved'), c.get('pack_sms', '')),
        ('contracts', 'email', 'renewal_due'): (c['agreement'][0].upper() + c['agreement'][1:] + ' renewal coming up', 'Your ' + c['agreement'] + ' renews on {renewal_date}',
            N + "Your " + c['agreement'] + " with {company} renews on {renewal_date}.\n\nIf you want to change anything before then, such as " + c['renew_items'] + ", reply to this email and we will go through it with you." + S),
        ('crm', 'email', 'birthday'): ('Birthday greeting', 'Happy birthday from {company}',
            N + "Everyone at {company} wishes you a happy birthday. We hope you get a quiet day with nothing to fix." + S),
        ('crm', 'email', 'review_ask'): ('Ask for a review', 'How has {company} been for you?',
            N + "Would you take two minutes to write a short review of {company}? Tell other " + c['peers'] + " how " + c['review_what'] + " went for you.\n\nHonest reviews help a small business a lot, and they show us what to improve." + S),
        ('crm', 'email', 'thank_you'): ('Thank you after ' + c['thing_title'], 'Thank you from {company}',
            N + c['thanks'] + "\n\nIf anything was not as you expected, reply to this email and we will look at it." + S),
        ('crm', 'email', 'welcome'): ('Welcome new ' + c['cust_title'], 'Welcome to {company}',
            N + "Welcome to {company}. " + c['welcome'] + "\n\nSave our support contact somewhere your team can find it." + S),
        ('crm', 'email', 'win_back'): ('Win back a lapsed ' + c['cust_title'], 'It has been a while, {name}',
            N + c['winback'] + "\n\nIf something put you off last time, reply and tell us. We read every answer." + S),
        ('crm', 'sms', 'thank_you_sms'): ('Thank-you text',
            "{company}: thanks, {name}. " + c['thanks_sms'] + " Reply here if you need anything."),
        ('discovery', 'email', 'first_touch'): ('First touch to a lead', 'A quick idea for {lead_company}',
            N + "I noticed {reason}. " + c['lead_help'] + "\n\nWould a short call this week be useful? If it is not a priority right now, just say so." + S),
        ('discovery', 'email', 'follow_up'): ('Lead follow-up', 'Following up on my last note',
            N + "Following up on my last email about " + c['lead_topic'] + ". If now is not the right time, reply and I will check back in a few months." + S),
        ('field', 'sms', 'arrived'): (c['tech'][0].upper() + c['tech'][1:] + ' arrived',
            "{company}: {technician} has arrived on site for your " + c['job'] + "."),
        ('field', 'sms', 'done'): ('Job done, rate us',
            "{company}: your " + c['job'] + " is finished. Thank you, {name}. How did we do? {link}"),
        ('field', 'sms', 'on_way'): (c['tech'][0].upper() + c['tech'][1:] + ' on the way',
            "{company}: {technician} is on the way for your " + c['job'] + " and should arrive around {eta}."),
        ('marketing', 'email', 'newsletter'): ('Monthly newsletter', 'What is new at {company} this month',
            N + "Here is what is new at {company} this month: {news}.\n\n" + c['news_tail'] + S),
        ('marketing', 'email', 'offer'): ('Seasonal offer', '{offer_title} at {company}',
            N + "{offer_text}\n\nThis offer ends on {end_date}. " + c['offer_tail'] + S),
        ('marketing', 'sms', 'offer_sms'): ('Offer text',
            "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
        ('revenue', 'email', 'quote_follow'): (c['quote_word'][0].upper() + c['quote_word'][1:] + ' follow-up', 'Any questions about ' + c['quote_word'] + ' {quote_no}?',
            N + "I wanted to check whether you had any questions about " + c['quote_word'] + " {quote_no}. " + c['quote_adjust'] + S),
        ('revenue', 'email', 'quote_sent'): (c['quote_word'][0].upper() + c['quote_word'][1:] + ' sent', 'Your ' + c['quote_word'] + ' from {company}',
            N + "Thank you for asking. Your " + c['quote_word'] + " {quote_no} for {total} is attached and is valid until {valid_until}. " + c['quote_covers'] + "\n\nReply or click accept to go ahead." + S),
        ('scheduler', 'email', 'confirmed'): ('Booking confirmed', 'Your ' + c['meet'] + ' is booked for {date}',
            N + "Your " + c['meet'] + " is booked for {date} at {time}. " + c['meet_prep'] + "\n\nAdd it to your calendar with the link below. To change the time, use the same link." + S),
        ('scheduler', 'email', 'no_show'): ('Missed booking', 'Sorry we missed you today',
            N + "We had your " + c['meet'] + " booked for {time} today, but could not " + c['miss'] + ". Would you like to pick another time? Reply and we will set it up." + S),
        ('scheduler', 'email', 'recall'): ('Time to book again', 'Time to book your next {service}',
            N + "It is time to book your next {service}. " + c['recall_why'] + "\n\nPick a time that suits you here: {link}" + S),
        ('scheduler', 'email', 'reminder'): ('Appointment reminder email', 'Reminder: {service} on {date}',
            N + "This is a reminder of your {service} on {date} at {time}. " + c['meet_prep'] + "\n\nIf you need to change or cancel, please reply to this email." + S),
        ('scheduler', 'sms', 'reminder_24h'): ('Reminder 24 hours before',
            "{company}: reminder, your " + c['meet'] + " is tomorrow at {time}. Reply C to confirm or R to rearrange."),
        ('scheduler', 'sms', 'reminder_2h'): ('Reminder 2 hours before',
            "{company}: " + c['see_you'] + " at {time} today for your " + c['meet'] + "."),
        ('subscriptions', 'email', 'cancel'): ('Cancellation confirmed', 'Your {plan} plan has been cancelled',
            N + "Your {plan} plan ends on {end_date}. " + c['cancel_tail'] + "\n\nIf you have a moment, reply and tell us why you are leaving. It helps us improve." + S),
        ('subscriptions', 'email', 'failed'): ('Payment failed', 'We could not take your payment',
            N + "Your payment for the {plan} plan did not go through. Please update your card here: {link}\n\n" + c['failed_tail'] + S),
        ('subscriptions', 'email', 'plan_change'): ('Plan changed', 'Your {company} plan has changed',
            N + "Your plan with {company} is now {plan} at {amount}. " + c['plan_tail'] + "\n\nThank you for staying with us." + S),
        ('subscriptions', 'email', 'renewal'): ('Renewal notice', 'Your plan renews on {renewal_date}',
            N + "Your {plan} plan renews on {renewal_date} for {amount}. You do not need to do anything.\n\n" + c['renew_tail'] + S),
        ('subscriptions', 'email', 'trial_ending'): ('Trial ending', 'Your trial ends on {end_date}',
            N + "Your trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}, and you do not need to do anything to keep it.\n\n" + c['trial_tail'] + " If you would rather not continue, you can cancel before then." + S),
    }
    return T


def render(row, val):
    kind = row['kind']
    if kind == 'canned':
        title, replies = val
        return {'module_key': row['module_key'], 'kind': kind, 'key': row['key'], 'title': title, 'body': {'replies': replies}}
    if kind == 'sms':
        title, body = val
        return {'module_key': row['module_key'], 'kind': kind, 'key': row['key'], 'title': title, 'body': {'body': body}}
    title, subj, body = val
    return {'module_key': row['module_key'], 'kind': kind, 'key': row['key'], 'title': title, 'body': {'subject': subj, 'body': body}}


def build(short):
    c = TRADES[short]
    code = G + short
    src = json.load(open(os.path.join(ROOT, 'in', code + '.json'), encoding='utf-8'))
    T = base(c)
    T.update(c.get('extra', {}))
    out = []
    for r in src:
        k = (r['module_key'], r['kind'], r['key'])
        if k not in T:
            raise SystemExit(f'{short}: no text for {k}')
        out.append(render(r, T[k]))
    json.dump(out, open(os.path.join(ROOT, 'out', code + '.json'), 'w', encoding='utf-8'), ensure_ascii=True, indent=1)
    print(code, len(out))


def sql(short):
    code = G + short
    d = json.load(open(os.path.join(ROOT, 'out', code + '.json'), encoding='utf-8'))
    s = json.dumps(d, separators=(',', ':'), ensure_ascii=True)
    assert '$tpl$' not in s
    return f"select core.load_written_templates('{code}', $tpl${s}$tpl$::jsonb)"


if __name__ == '__main__':
    if len(sys.argv) > 1 and sys.argv[1] == 'sql':
        print(sql(sys.argv[2]))
    else:
        for t in (sys.argv[1:] or TRADES):
            build(t)
