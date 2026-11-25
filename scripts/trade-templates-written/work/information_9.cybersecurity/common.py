"""Common rows for the cybersecurity group, worded per trade from a vocab dict."""


def E(m, k, title, subject, body):
    return {'module_key': m, 'kind': 'email', 'key': k, 'title': title, 'body': {'subject': subject, 'body': body}}


def S(m, k, title, body):
    return {'module_key': m, 'kind': 'sms', 'key': k, 'title': title, 'body': {'body': body}}


def C(m, k, title, replies):
    return {'module_key': m, 'kind': 'canned', 'key': k, 'title': title, 'body': {'replies': replies}}


def common(v):
    w = v['work']        # e.g. "network security work"
    c = v['client']      # client word, usually "client"
    t = v['tech']        # engineer, tester, analyst, examiner
    vis = v['visit']     # the job a tech turns up / logs on for
    bk = v['booking']    # the thing that gets booked
    pl = v['plan']       # the subscription plan
    R = []
    # accounting
    R.append(E('accounting', 'invoice_sent', 'Invoice sent', 'Invoice {invoice_no} from {company}',
               "Hello {name},\n\nInvoice {invoice_no} for {total} is attached. It covers %s and is due on {due_date}.\n\n"
               "You can pay online with the link below. If anything on it does not match what we agreed, reply and we will look at it.\n\n"
               "Thank you,\n{company}" % v['inv_covers']))
    R.append(E('accounting', 'receipt', 'Payment receipt', 'Payment received for invoice {invoice_no}',
               "Hello {name},\n\nThank you. We received {amount} on {date} against invoice {invoice_no}. "
               "Your balance with us is now {balance}.\n\nKeep this email for your records.\n\n{company}"))
    R.append(E('accounting', 'reminder_1', 'Payment reminder (friendly)', 'Reminder: invoice {invoice_no} is due {due_date}',
               "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}.\n\n"
               "If you have already paid, thank you, and please ignore this. If your finance team needs a PO number or a copy of the invoice, just reply.\n\n{company}"))
    R.append(E('accounting', 'reminder_2', 'Payment reminder (overdue)', 'Invoice {invoice_no} is now overdue',
               "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.\n\n"
               "Please arrange payment today. If there is a problem with the invoice or the %s, reply and tell us so we can sort it out.\n\n{company}" % v['work_short']))
    R.append(E('accounting', 'reminder_final', 'Final notice', 'Final notice: invoice {invoice_no}',
               "Hello {name},\n\nWe still have not received payment for invoice {invoice_no} ({total}), despite our earlier reminders.\n\n"
               "If it is not paid within 7 days, we will pause %s and may pass the debt to a collection agency. "
               "We would much rather settle this with you directly, so please pay or reply today.\n\n{company}" % v['pause']))
    # chat
    R.append(C('chat', 'common', 'Saved replies', [
        "Thanks, I am looking into this now and will come back to you shortly.",
        "Could you send me your %s so I can check the details?" % v['ref'],
        "Sorry for the trouble. Here is what we will do next: [steps].",
        "Glad that is sorted. Is there anything else on your side we should look at?",
    ]))
    R.append(S('chat', 'auto_reply', 'Out-of-hours reply',
               "{company}: thanks for your message. We are closed now and will reply when we open at {open_time}. %s" % v['urgent']))
    R.append(S('chat', 'incident', 'Incident update',
               "{company}: we are working on an issue affecting {service}. %s Next update by {time}." % v['incident_bit']))
    R.append(S('chat', 'pack_message', 'Ticket resolved',
               "{company}: ticket {ref} is resolved. %s Reply to this message if it comes back." % v['resolved_bit']))
    # contracts
    R.append(E('contracts', 'renewal_due', 'Renewal coming up', 'Your %s agreement renews on {renewal_date}' % v['agreement'],
               "Hello {name},\n\nYour %s agreement with {company} renews on {renewal_date}.\n\n"
               "%s If you want to change the scope or the contacts before then, reply to this email and we will update it.\n\n{company}" % (v['agreement'], v['renew_bit'])))
    # crm
    R.append(E('crm', 'birthday', 'Birthday greeting', 'Happy birthday from {company}',
               "Hello {name},\n\nEveryone at {company} wishes you a happy birthday. Thank you for working with us this year.\n\nBest wishes,\n{company}"))
    R.append(E('crm', 'review_ask', 'Ask for a review', 'Would you review our %s?' % v['review_noun'],
               "Hello {name},\n\nWould you take a minute to write a short review of {company}? %s\n\n"
               "Buyers in security rely on word of mouth, so an honest review from a %s helps us a lot. Thank you.\n\n{company}" % (v['review_bit'], c)))
    R.append(E('crm', 'thank_you', 'Thank you after %s' % v['done_noun'], 'Thank you from {company}',
               "Hello {name},\n\nThank you for choosing us for %s. %s\n\n"
               "If anything does not look right, or a question comes up later, reply any time.\n\n{company}" % (v['thanks_for'], v['thanks_bit'])))
    R.append(E('crm', 'welcome', 'Welcome new %s' % c.capitalize(), 'Welcome to {company}',
               "Hello {name},\n\nWelcome to {company}. Your account is set up.\n\n"
               "Below you will find %s, your named support contact and our status page. %s\n\n"
               "Reply to this email with any questions.\n\n{company}" % (v['onboard'], v['welcome_bit'])))
    R.append(E('crm', 'win_back', 'Win back a lapsed %s' % c.capitalize(), 'Time for a fresh look at your %s?' % v['winback_noun'],
               "Hello {name},\n\nIt has been a while since we last worked together. %s\n\n"
               "If it would help, we can start with a short call to see what has changed on your side.\n\n{company}" % v['winback_bit']))
    R.append(S('crm', 'thank_you_sms', 'Thank-you text',
               "{company}: thanks, {name}. %s Reply here if you need anything." % v['thanks_sms']))
    # discovery
    R.append(E('discovery', 'first_touch', 'First touch to a lead', 'A quick idea for {lead_company}',
               "Hello {name},\n\nI noticed {reason}. %s\n\n"
               "Would a 20 minute call this week be useful? No slides, just a look at where you are.\n\n{company}" % v['pitch']))
    R.append(E('discovery', 'follow_up', 'Lead follow-up', 'Following up',
               "Hello {name},\n\nJust following up on my last note about %s. "
               "If now is not the right time, reply and I will check back in a few months.\n\n{company}" % v['follow_topic']))
    # field
    R.append(S('field', 'arrived', '%s arrived' % t.capitalize(),
               "{company}: {technician} %s." % v.get('arrive_full', 'has %s for your %s' % (v['arrive_verb'], vis))))
    R.append(S('field', 'done', 'Job done, rate us',
               "{company}: your %s is finished. Thank you, {name}. %s How did we do? {link}" % (vis, v['done_sms'])))
    R.append(S('field', 'on_way', '%s on the way' % t.capitalize(),
               "{company}: {technician} %s" % v.get('onway_full', '%s and should %s around {eta}.' % (v['onway_verb'], v['onway_end']))))
    # marketing
    R.append(E('marketing', 'newsletter', 'Monthly newsletter', 'This month from {company}',
               "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\n"
               "%s\n\nIf you want us to look at any of this for your own setup, reply to this email.\n\n{company}" % v['news_bit']))
    R.append(E('marketing', 'offer', 'Seasonal offer', '{offer_title} at {company}',
               "Hello {name},\n\n{offer_text}\n\nThis offer ends {end_date}. Reply to this email to book %s.\n\n{company}" % v['offer_book']))
    R.append(S('marketing', 'offer_sms', 'Offer text',
               "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."))
    # revenue
    R.append(E('revenue', 'quote_follow', 'Quote follow-up', 'Any questions about quote {quote_no}?',
               "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. %s\n\n"
               "Reply here or we can talk it through on a short call.\n\n{company}" % v['quote_adjust']))
    R.append(E('revenue', 'quote_sent', 'Quote sent', 'Your %s quote from {company}' % v['quote_noun'],
               "Hello {name},\n\nThank you for asking. Quote {quote_no} for {total} is attached. %s\n\n"
               "It is valid until {valid_until}. Reply or click accept to go ahead, and we will confirm a start date.\n\n{company}" % v['quote_bit']))
    # scheduler
    R.append(E('scheduler', 'confirmed', 'Booking confirmed', 'Your %s is booked for {date}' % bk,
               "Hello {name},\n\nYour %s is booked for {date} at {time}. %s\n\n"
               "Add it to your calendar with the link below. To change the time, use the same link.\n\n{company}" % (bk, v['confirm_bit'])))
    R.append(E('scheduler', 'no_show', 'Missed booking', 'We missed you at {time} today',
               "Hello {name},\n\nWe had your %s booked for {time} today but could not reach you. "
               "Would you like to pick another time? Reply to this email and we will find one.\n\n{company}" % bk))
    R.append(E('scheduler', 'recall', 'Time to book again', 'Time to book your next {service}',
               "Dear {name},\n\nIt is time to book your next {service}. %s\n\n"
               "Choose a time that suits you here: {link}\n\n{company}" % v['recall_bit']))
    R.append(E('scheduler', 'reminder', 'Appointment reminder email', 'Reminder: {service} on {date}',
               "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}. %s\n\n"
               "If you need to change or cancel, please reply to this email.\n\n{company}" % v['remind_bit']))
    R.append(S('scheduler', 'reminder_24h', 'Reminder 24 hours before',
               "{company}: reminder, your %s is tomorrow at {time}. Reply C to confirm or R to rearrange." % bk))
    R.append(S('scheduler', 'reminder_2h', 'Reminder 2 hours before',
               "{company}: your %s starts at {time} today. %s" % (bk, v['remind_2h'])))
    # subscriptions
    R.append(E('subscriptions', 'cancel', 'Cancellation confirmed', 'Your %s has been cancelled' % pl,
               "Hello {name},\n\nYour {plan} plan ends on {end_date}. %s\n\n"
               "We are sorry to see you go. If you have a moment, reply and tell us why.\n\n{company}" % v['cancel_bit']))
    R.append(E('subscriptions', 'failed', 'Payment failed', 'We could not take your payment',
               "Hello {name},\n\nYour payment for {plan} did not go through. Please update your card here: {link}\n\n"
               "%s\n\n{company}" % v['failed_bit']))
    R.append(E('subscriptions', 'plan_change', 'Plan changed', 'Your {company} plan has changed',
               "Hi {name},\n\nYour plan with {company} is now {plan} at {amount}. %s\n\n"
               "Thank you for staying with us.\n\n{company}" % v['change_bit']))
    R.append(E('subscriptions', 'renewal', 'Renewal notice', 'Your plan renews on {renewal_date}',
               "Hello {name},\n\nYour {plan} plan renews on {renewal_date} for {amount}. You do not need to do anything. %s\n\n{company}" % v['renewal_bit']))
    R.append(E('subscriptions', 'trial_ending', 'Trial ending', 'Your trial ends on {end_date}',
               "Hi {name},\n\nYour trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}, "
               "and you do not need to do anything to keep it.\n\n%s If you would rather not continue, you can cancel before then.\n\n{company}" % v['trial_bit']))
    return R


def send(key, title, subject, intro, lines, outro):
    """Detail email. lines: list of 'Label: {f:x}'."""
    return E('crm', key, title, subject,
             "Hello {name},\n\n%s\n\n%s\n\n%s\n\n{company}" % (intro, '\n'.join(lines), outro))
