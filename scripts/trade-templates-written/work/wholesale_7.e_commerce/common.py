"""Common rows for the wholesale_7.e_commerce group, written from per-trade vocabulary in v."""


def E(subject, body):
    return {'subject': subject, 'body': body}


def common(v):
    c = v['who']            # customer word (shopper, seller, buyer, subscriber)
    o = v['order']          # order word (order, box, download, shop)
    R = {}
    R[('accounting', 'email', 'invoice_sent')] = ('Invoice sent', E(
        'Invoice {invoice_no} from {company}',
        "Hello {name},\n\nInvoice {invoice_no} for {total} is attached. " + v['inv'] + " It is due on {due_date}.\n\nYou can pay online with the link below.\n\nThank you,\n{company}"))
    R[('accounting', 'email', 'receipt')] = ('Payment received', E(
        'Thank you, payment received',
        "Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.\n\n" + v['receipt_line'] + "\n\n{company}"))
    R[('accounting', 'email', 'reminder_1')] = ('Payment reminder (friendly)', E(
        'Invoice {invoice_no} is due soon',
        "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you, and please ignore this.\n\n{company}"))
    R[('accounting', 'email', 'reminder_2')] = ('Payment reminder (overdue)', E(
        'Invoice {invoice_no} is now overdue',
        "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today, or reply if something on the invoice looks wrong and we will check it.\n\n{company}"))
    R[('accounting', 'email', 'reminder_final')] = ('Final notice', E(
        'Final notice: invoice {invoice_no}',
        "Hello {name},\n\nWe still have not received payment for invoice {invoice_no} ({total}). " + v['final_line'] + "\n\nIf you have paid or there is a problem, reply today so we can sort it out.\n\n{company}"))
    R[('chat', 'canned', 'common')] = ('Saved replies', {'replies': v['replies']})
    R[('chat', 'sms', 'auto_reply')] = ('Out-of-hours reply', {'body':
        "Thanks for your message to {company}. Our team is offline now and will reply when we open at {open_time}."})
    R[('contracts', 'email', 'renewal_due')] = ('Renewal coming up', E(
        'Your agreement renews on {renewal_date}',
        "Hello {name},\n\n" + v['renewal'] + " renews on {renewal_date}. If you want to change anything before then, just reply to this email.\n\n{company}"))
    R[('crm', 'email', 'birthday')] = ('Birthday greeting', E(
        'Happy birthday from {company}',
        "Hello {name},\n\nHappy birthday from all of us at {company}. " + v['bday'] + "\n\n{company}"))
    R[('crm', 'email', 'review_ask')] = ('Ask for a review', E(
        'How did we do?',
        "Hello {name},\n\n" + v['review'] + " A short review helps other " + v['others'] + " decide, and it helps {company} a lot.\n\nThank you."))
    R[('crm', 'email', 'thank_you')] = (v['thank_title'], E(
        'Thank you from {company}',
        "Hello {name},\n\n" + v['thank'] + " If anything is not right, reply to this email and we will sort it.\n\n{company}"))
    R[('crm', 'email', 'welcome')] = (v['welcome_title'], E(
        'Welcome to {company}',
        "Hello {name},\n\nWelcome to {company}. " + v['welcome'] + "\n\nReply any time with a question.\n\n{company}"))
    R[('crm', 'email', 'win_back')] = (v['winback_title'], E(
        'We miss you at {company}',
        "Hello {name},\n\n" + v['winback'] + "\n\n{company}"))
    R[('crm', 'sms', 'thank_you_sms')] = ('Thank-you text', {'body': v['thank_sms']})
    R[('discovery', 'email', 'first_touch')] = ('First touch to a lead', E(
        'A quick idea for {lead_company}',
        "Hello {name},\n\nI noticed {reason}. " + v['pitch'] + " Would a short call this week be useful?\n\n{company}"))
    R[('discovery', 'email', 'follow_up')] = ('Lead follow-up', E(
        'Following up',
        "Hello {name},\n\nJust following up on my last note. " + v['follow'] + " If now is not the right time, reply and I will check back later."))
    R[('ecommerce', 'email', 'abandoned')] = ('Left in basket', E(
        v['abandon_subj'],
        "Hello {name},\n\n" + v['abandon'] + " Pick up where you left off here: {basket_link}"))
    R[('ecommerce', 'email', 'order_confirm')] = (v['confirm_title'], E(
        v['confirm_subj'],
        "Hello {name},\n\n" + v['confirm']))
    R[('ecommerce', 'email', 'shipped')] = (v['shipped_title'], E(
        v['shipped_subj'],
        "Hello {name},\n\n" + v['shipped']))
    if 'pack_sms' in v:
        R[('ecommerce', 'sms', 'pack_message')] = ('Review request', {'body': v['pack_sms']})
    R[('ecommerce', 'sms', 'ready')] = (v['ready_title'], {'body': v['ready']})
    R[('marketing', 'email', 'newsletter')] = ('Monthly newsletter', E(
        'News from {company} this month',
        "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\n" + v['news_line'] + "\n\n{company}"))
    R[('marketing', 'email', 'offer')] = ('Seasonal offer', E(
        '{offer_title} at {company}',
        "Hello {name},\n\n{offer_text}\n\nThe offer ends {end_date}. " + v['offer_line'] + "\n\n{company}"))
    R[('marketing', 'sms', 'offer_sms')] = ('Offer text', {'body': "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."})
    R[('revenue', 'email', 'quote_follow')] = ('Quote follow-up', E(
        'Any questions about your quote?',
        "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. " + v['quote_follow']))
    R[('revenue', 'email', 'quote_sent')] = ('Quote sent', E(
        'Your quote from {company}',
        "Hello {name},\n\nThank you for asking. Quote {quote_no} for {total} is attached. " + v['quote_line'] + " It is valid until {valid_until}.\n\nReply or click accept to go ahead.\n\n{company}"))
    b = v['booking']        # what a scheduler booking is in this trade
    R[('scheduler', 'email', 'confirmed')] = ('Booking confirmed', E(
        v['booked_subj'],
        "Hello {name},\n\n" + v['booked'] + " Add it to your calendar with the link below. To change it, use the same link."))
    R[('scheduler', 'email', 'no_show')] = ('Missed booking', E(
        'We missed you today',
        "Hello {name},\n\nWe had you booked for " + b + " at {time} today but could not reach you. Would you like to book another time?"))
    R[('scheduler', 'email', 'recall')] = ('Time to book again', E(
        'Time to book your next {service}',
        "Dear {name},\n\nIt is time to book your next {service}. " + v['recall'] + " Choose a time that suits you here: {link}\n\n{company}"))
    R[('scheduler', 'email', 'reminder')] = ('Reminder email', E(
        'Reminder: {service} on {date}',
        "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}"))
    R[('scheduler', 'sms', 'reminder_24h')] = ('Reminder 24 hours before', {'body': v['r24']})
    R[('scheduler', 'sms', 'reminder_2h')] = ('Reminder 2 hours before', {'body': v['r2']})
    return R
