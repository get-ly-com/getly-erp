"""Build out/<code>.json from in/<code>.json + spec_<short>.py in this folder.
Usage: python build.py <short>   (short = last part of trade code)
Spec defines V (dict of trade words) and O (dict key -> (title, body dict)) for trade-specific rows.
"""
import json, os, sys, importlib.util

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
GROUP = 'transportation_8.logistics_supply_chain'


def generic(V):
    V = {**dict(welcome_tail='Every shipment gets a tracking link and proof of delivery.', win_tail='If you have shipments coming up, reply and we will take a look.'), **V}
    V['a_job'] = ('an ' if V['job'][0] in 'aeiou' else 'a ') + V['job']
    g = lambda s: s.format(**V).replace('[[', '{').replace(']]', '}')
    E = lambda t, s, b: (g(t), {'subject': g(s), 'body': g(b)})
    S = lambda t, b: (g(t), {'body': g(b)})
    return {
        'invoice_sent': E('Invoice sent', 'Invoice [[invoice_no]] for your {job}',
            'Hello [[name]],\n\nInvoice [[invoice_no]] for [[total]] covers {inv_cover}. It is due on [[due_date]].\n\nYou can pay online with the link below. If any line does not match your {ref}, reply and we will check it.\n\n[[company]]'),
        'receipt': E('Payment receipt', 'Payment received for invoice [[invoice_no]]',
            'Hello [[name]],\n\nThank you. We received [[amount]] on [[date]] against invoice [[invoice_no]]. Your account balance is now [[balance]].\n\n[[company]]'),
        'reminder_1': E('Payment reminder (friendly)', 'Invoice [[invoice_no]] is due on [[due_date]]',
            'Hello [[name]],\n\nA short reminder that invoice [[invoice_no]] for [[total]] is due on [[due_date]]. It covers {inv_cover}.\n\nIf you have already paid, thank you and please ignore this.\n\n[[company]]'),
        'reminder_2': E('Payment reminder (overdue)', 'Invoice [[invoice_no]] is now overdue',
            'Hello [[name]],\n\nInvoice [[invoice_no]] for [[total]] was due on [[due_date]] and is now [[days_overdue]] days overdue.\n\nPlease pay today, or reply if something on the invoice needs checking against your {ref}.\n\n[[company]]'),
        'reminder_final': E('Final notice', 'Final notice: invoice [[invoice_no]]',
            'Hello [[name]],\n\nWe still have not received payment for invoice [[invoice_no]] ([[total]]).\n\nUnless it is paid within 7 days we will pause {pause_what} and may pass the debt to collection. If there is a problem, reply now so we can sort it out.\n\n[[company]]'),
        'common': ('Saved replies', {'replies': [
            g('Thanks, I am checking {check_what} now and will come back to you.'),
            g('Could you send your {ref} so I can find it?'),
            'Sorry for the trouble. Here is what we will do next: [steps].',
            g('Glad that is sorted. Is there anything else on your {jobs} I can help with?')]}),
        'auto_reply': S('Out-of-hours reply',
            '[[company]]: thanks for your message. Our {team} is closed now and will reply when we open at [[open_time]].'),
        'renewal_due': E('Renewal coming up', 'Your {agreement} renews on [[renewal_date]]',
            'Hello [[name]],\n\nYour {agreement} with [[company]] renews on [[renewal_date]].\n\nIf your {change_what} have changed, reply before then and we will update the agreement.\n\n[[company]]'),
        'birthday': E('Birthday greeting', 'Happy birthday from [[company]]',
            'Hello [[name]],\n\nEveryone in the {team} at [[company]] wishes you a happy birthday. Thank you for working with us.\n\n[[company]]'),
        'review_ask': E('Ask for a review', 'How did we do with your {jobs}?',
            'Hello [[name]],\n\nWould you take a minute to write a short review of how [[company]] handled your {jobs}? Other {clients} read these when choosing a partner, and it helps us a lot.\n\nThank you.\n\n[[company]]'),
        'thank_you': E('Thank you after {a_job}', 'Thank you from [[company]]',
            'Hello [[name]],\n\nThank you for trusting us with your {job}. {thanks_line}\n\nIf anything was not as you expected, reply and we will look into it.\n\n[[company]]'),
        'welcome': E('Welcome new {client}', 'Welcome to [[company]]',
            'Hello [[name]],\n\nThank you for choosing [[company]]. {welcome_line}\n\n{welcome_tail} Reply any time with a question.\n\n[[company]]'),
        'win_back': E('Win back a lapsed {client}', 'It has been a while, [[name]]',
            'Hello [[name]],\n\nIt has been a while since we last handled {win_what} for you. {win_line}\n\n{win_tail}\n\n[[company]]'),
        'thank_you_sms': S('Thank-you text',
            '[[company]]: thanks for your {job}, [[name]]. Reply here if you need anything.'),
        'first_touch': E('First touch to a lead', 'A quick idea for [[lead_company]]',
            'Hello [[name]],\n\nI noticed [[reason]]. [[company]] {pitch_line}\n\nWould a short call this week be useful?\n\n[[company]]'),
        'follow_up': E('Lead follow-up', 'Following up on {follow_what}',
            'Hello [[name]],\n\nJust following up on my last note about {follow_what}. If now is not the right time, reply and I will check back later.\n\n[[company]]'),
        'on_way': S('Driver on the way',
            '[[company]]: your {delivery} is about [[eta]] away. Driver: [[technician]].'),
        'newsletter': E('Monthly newsletter', '{news_subject} from [[company]]',
            'Hello [[name]],\n\nHere is what is new at [[company]] this month: [[news]].\n\nReply if any of it affects your {jobs} and we will talk it through.\n\n[[company]]'),
        'offer': E('Seasonal offer', '[[offer_title]] at [[company]]',
            'Hello [[name]],\n\n[[offer_text]]\n\nThe offer ends [[end_date]]. Reply to this email to use it on your next {job}.\n\n[[company]]'),
        'offer_sms': S('Offer text',
            '[[company]]: [[offer_title]]. Ends [[end_date]]. Reply STOP to opt out.'),
        'quote_follow': E('Quote follow-up', 'Any questions about quote [[quote_no]]?',
            'Hello [[name]],\n\nI wanted to check whether you had any questions about quote [[quote_no]]. If your {quote_vars} have changed, tell me and I will update it.\n\n[[company]]'),
        'quote_sent': E('Quote sent', 'Your {job} quote from [[company]]',
            'Hello [[name]],\n\nThank you for asking. Quote [[quote_no]] for [[total]] is attached and is valid until [[valid_until]]. {quote_line}\n\nReply or click accept to go ahead.\n\n[[company]]'),
        'confirmed': E('Booking confirmed', 'Your {booking} is booked for [[date]]',
            'Hello [[name]],\n\nYour {booking} is booked for [[date]] at [[time]]. Add it to your calendar with the link below, and use the same link if you need to change it.\n\n[[company]]'),
        'no_show': E('Missed booking', 'We missed your {booking} today',
            'Hello [[name]],\n\nWe had your {booking} booked for [[time]] today but could not complete it. Would you like to book another time?\n\n[[company]]'),
        'recall': E('Time to book again', 'Time to book your next [[service]]',
            'Dear [[name]],\n\nIt is time to book your next [[service]]. Pick a time that suits you here: [[link]]\n\n[[company]]'),
        'reminder': E('Appointment reminder email', 'Reminder: [[service]] on [[date]]',
            'Dear [[name]],\n\nThis is a reminder of your [[service]] on [[date]] at [[time]]. {remind_line}\n\nIf you need to change or cancel, please reply to this email.\n\n[[company]]'),
        'reminder_24h': S('Reminder 24 hours before',
            '[[company]]: your {booking} is tomorrow at [[time]]. Reply C to confirm or R to rearrange.'),
        'reminder_2h': S('Reminder 2 hours before',
            '[[company]]: your {booking} is today at [[time]]. {two_h_line}'),
        'arrived': S('Team arrived on site',
            '[[company]]: [[technician]] has arrived for your {visit}.'),
        'done': S('Visit done, rate us',
            '[[company]]: your {visit} is finished. Thank you, [[name]]. How did we do? [[link]]'),
        'cancel': E('Cancellation confirmed', 'Your [[plan]] service has been cancelled',
            '''Hello [[name]],

Your [[plan]] service with us ends on [[end_date]]. {cancel_line}

If you have a moment, reply and tell us why you are leaving. It helps us improve.

[[company]]'''),
        'failed': E('Payment failed', 'We could not take your [[plan]] payment',
            '''Hello [[name]],

Your payment for [[plan]] did not go through. Please update your card here so your {service_noun} carries on without a break: [[link]]

[[company]]'''),
        'plan_change': E('Plan changed', 'Your [[company]] plan has changed',
            '''Hi [[name]],

Your plan with [[company]] is now [[plan]] at [[amount]]. {plan_line}

Thank you for staying with us.

[[company]]'''),
        'renewal': E('Renewal notice', 'Your [[plan]] plan renews on [[renewal_date]]',
            '''Hello [[name]],

Your [[plan]] plan renews on [[renewal_date]] for [[amount]]. You do not need to do anything.

If your {change_what} have changed, reply and we will review the plan with you.

[[company]]'''),
        'trial_ending': E('Trial ending', 'Your trial ends on [[end_date]]',
            '''Hi [[name]],

Your trial of [[plan]] with [[company]] ends on [[end_date]]. After that it carries on at [[amount]], and you do not need to do anything to keep it.

If you would rather not continue, you can cancel before then.

[[company]]'''),
    }


def main(short):
    code = f'{GROUP}.{short}'
    spec_path = os.path.join(HERE, f'spec_{short}.py')
    sp = importlib.util.spec_from_file_location('spec', spec_path)
    m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
    G = generic(m.V); G.update(m.O)
    src = json.load(open(os.path.join(ROOT, 'in', code + '.json'), encoding='utf-8'))
    out = []
    for r in src:
        if r['key'] not in G:
            sys.exit(f'no text for {r["key"]}')
        t, b = G[r['key']]
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': t, 'body': b})
    json.dump(out, open(os.path.join(ROOT, 'out', code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print('built', code, len(out))


if __name__ == '__main__':
    main(sys.argv[1])
