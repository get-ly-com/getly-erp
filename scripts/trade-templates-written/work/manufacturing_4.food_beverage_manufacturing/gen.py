"""Shared builder for the food and beverage manufacturing trades.
Each t_<short>.py passes trade wording in P plus hand-written rows in X."""


def contract(title, subject, intro, fields, check):
    lines = '\n'.join('%s: %s' % (a, b) for a, b in fields)
    return (title, subject, "Hello {name},\n\n%s\n\n%s\n\n%s If anything is wrong, reply and we will put it right.\n\n{company}" % (intro, lines, check))


def a(w):
    return ('an ' if w[0].lower() in 'aeiou' else 'a ') + w


def make(P, X):
    n = P['noun']          # short product word for titles: "bread"
    site = P['site']       # "the bakery"
    cust = P['cust']       # "bread customer"
    drop = P.get('drop', 'delivery')
    T = {
        'invoice_sent': ('Invoice for %s' % P['inv_title'], P.get('inv_subj', '%s invoice {invoice_no} from {company}' % n.capitalize()),
            "Hello {name},\n\nInvoice {invoice_no} for {total} is attached %s. It is due on {due_date}.\n\nYou can pay online with the link below. %s\n\n{company}" % (P['inv_line'], P['inv_check'])),
        'receipt': ('%s payment received' % n.capitalize(), 'Payment received for {invoice_no}',
            "Hello {name},\n\nThank you. We received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.\n\n{company}"),
        'reminder_1': ('%s invoice due soon' % n.capitalize(), 'Reminder: invoice {invoice_no} due {due_date}',
            "Hello {name},\n\nA friendly reminder that invoice {invoice_no} for {total} is due on {due_date}.\n\nIf your accounts team has already paid it, thank you, and please ignore this.\n\n{company}"),
        'reminder_2': ('%s invoice overdue' % n.capitalize(), 'Invoice {invoice_no} is overdue',
            "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.\n\nPlease pay today, or reply if there is a query, such as %s.\n\n{company}" % P['query']),
        'reminder_final': ('Final notice on %s account' % n, 'Final notice: invoice {invoice_no}',
            "Hello {name},\n\nWe have still not received payment for invoice {invoice_no} ({total}).\n\nUnless it is paid within 7 days, we will pause further work on your account and may pass the debt to collection.\n\nIf something is wrong, please reply today.\n\n{company}"),
        'common': (P['common_title'], [
            "Thanks, I am checking this with %s now." % P['check_with'],
            "Could you send your order number or %s date so I can look it up?" % drop,
            "Sorry for the trouble. Here is what we will do: ...",
            "Good, that is sorted. Anything else for your next %s?" % P['next']]),
        'auto_reply': ('%s closed reply' % P['office'].capitalize(),
            "{company}: thanks for your message. The %s is closed now. We will reply when we open at {open_time}." % P['office']),
        'renewal_due': ('%s agreement renewal' % n.capitalize(), 'Your %s agreement renews {renewal_date}' % n,
            "Hello {name},\n\nYour agreement with {company} renews on {renewal_date}.\n\n%s reply before then so we can plan %s.\n\n{company}" % (P['renew_if'], P['plan'])),
        'birthday': ('Birthday note to %s' % a(cust), 'Happy birthday from {company}',
            "Hello {name},\n\nHappy birthday from everyone at {company}, %s.\n\n{company}" % P['bday']),
        'review_ask': ('Ask %s for a review' % a(cust), P['review_subj'],
            "Hello {name},\n\nCould you take a minute to review {company}? %s\n\nThank you,\n{company}" % P['review_line']),
        'thank_you': ('Thanks after %s order' % a(n), 'Thank you for your %s order' % n,
            "Hello {name},\n\nThank you for your order. %s\n\nIf anything was not right, reply and tell us.\n\n{company}" % P['thanks_line']),
        'welcome': ('Welcome a new %s' % cust, 'Welcome to {company}',
            "Hello {name},\n\nThank you for your first order. Your account manager will confirm lead times for %s.\n\nEvery %s comes with its batch details and quality certificate.\n\n{company}" % (P['lead_for'], drop)),
        'win_back': ('Win back a lapsed %s' % cust, P['wb_subj'],
            "Hello {name},\n\nIt has been a while since your last order with {company}. %s\n\n{company}" % P['wb_line']),
        'thank_you_sms': ('%s thank-you text' % n.capitalize(),
            "{company}: thanks for your %s order, {name}. If anything was not right, reply here." % n),
        'first_touch': ('First note to %s prospect' % a(n), '%s for {lead_company}' % P['ft_subj'],
            "Hello {name},\n\nI noticed {reason}. {company} %s.\n\nWould a short call this week be useful?\n\n{company}" % P['ft_line']),
        'follow_up': ('Follow-up to %s prospect' % a(n), 'Following up on %s' % P['fu'],
            "Hello {name},\n\nJust following up on my note about %s. If now is not the right time, reply and I will check back later.\n\n{company}" % P['fu']),
        'pack_message': ('%s recall hold' % n.capitalize(),
            "{company}: please hold batch {batch} of {product}. %s and wait for our instructions." % P['hold']),
        'newsletter': ('Monthly %s news' % n, P['news_subj'],
            "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nReply if you want any of it on your next order.\n\n{company}"),
        'offer': ('Seasonal %s offer' % n, '{offer_title} at {company}',
            "Hello {name},\n\n{offer_text}\n\nThe offer ends {end_date}. Reply to add it to your next %s.\n\n{company}" % drop),
        'offer_sms': ('%s offer text' % n.capitalize(), "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
        'quote_follow': ('%s quote follow-up' % n.capitalize(), 'Any questions on quote {quote_no}?',
            "Hello {name},\n\nI wanted to check whether quote {quote_no} works for you. We can change %s to suit.\n\n{company}" % P['qchange']),
        'quote_sent': ('%s quote sent' % n.capitalize(), 'Your %s quote from {company}' % n,
            "Hello {name},\n\nThank you for asking. Quote {quote_no} for {total} is attached and is valid until {valid_until}.\n\nReply or click accept to go ahead.\n\n{company}"),
        'confirmed': ('%s %s booked' % (n.capitalize(), drop), 'Your %s %s is booked for {date}' % (n, drop),
            "Hello {name},\n\nYour %s %s is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.\n\n{company}" % (n, drop)),
        'no_show': ('Missed %s %s' % (n, drop), 'We could not hand over your %s today' % P.get('what', n),
            "Hello {name},\n\nWe were due with your %s at {time} today but could not complete the handover. Would you like to book another time?\n\n{company}" % P.get('what', n)),
        'recall': ('Time to book again', 'Time to book your next {service}',
            "Dear {name},\n\nIt is time to book your next {service}. Choose a time that suits you here: {link}\n\n{company}"),
        'reminder': ('%s booking reminder' % n.capitalize(), 'Reminder: {service} on {date}',
            "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, reply to this email.\n\n{company}"),
        'reminder_24h': ('%s reminder, day before' % drop.capitalize(),
            "{company}: your %s %s is tomorrow at {time}. Reply C to confirm or R to rearrange." % (n, drop)),
        'reminder_2h': ('%s reminder, same day' % drop.capitalize(),
            "{company}: your %s arrives at {time} today." % P['arrives']),
        'dispatch': ('%s order dispatched' % n.capitalize(),
            "{company}: order {order_no} left %s today%s. Expected delivery {eta}." % (site, P.get('transport', ''))),
    }
    T.update(X)
    return T


def supplier(site_word):
    return contract('Send: supplier approval record', 'Your supplier approval with {company}',
        'This is the approval record we hold for you as a supplier to our %s:' % site_word,
        [('Supplier', '{f:supplier}'), ('Material supplied', '{f:material}'), ('Certification scheme', '{f:scheme}'),
         ('Risk rating', '{f:risk}'), ('Certificate expiry', '{f:cert_expiry}'),
         ('Audit or questionnaire score', '{f:audit_score}'), ('Approved', '{f:approved}')],
        'Please send your renewed certificate before the current one expires.')
