def base(V):
    W, Ws, ref = V['W'], V['Ws'], V['ref']
    return {
'invoice_sent': ('Invoice sent', 'Invoice {invoice_no} for your %s from {company}' % W,
 "Hello {name},\n\nInvoice {invoice_no} for {total} covers %s. Payment is due on {due_date}.\n\nYou can pay online with the link below. If your finance team needs a purchase order number or grant code on it, reply and we will reissue the invoice.\n\nThank you for working with {company}." % V['inv']),
'receipt': ('Payment receipt', 'Payment received for invoice {invoice_no}',
 "Hello {name},\n\nThank you. We received {amount} on {date} against invoice {invoice_no}. Your balance with us is now {balance}.\n\nKeep this email for your records.\n\n{company}"),
'reminder_1': ('Payment reminder (friendly)', 'Reminder: invoice {invoice_no} is due',
 "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} for your %s is due on {due_date}.\n\nIf your accounts team has already paid it, thank you, and please ignore this note.\n\n{company}" % W),
'reminder_2': ('Payment reminder (overdue)', 'Invoice {invoice_no} is now overdue',
 "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.\n\nPlease arrange payment today. If something on the invoice does not match the %s you agreed with us, reply and we will check it against your %s.\n\n{company}" % (Ws, ref)),
'reminder_final': ('Final notice', 'Final notice: invoice {invoice_no}',
 "Hello {name},\n\nWe still have not received payment for invoice {invoice_no} ({total}).\n\nUnless it is paid within 7 days we will pause %s on your account and may pass the debt to collection. If there is a problem we should know about, reply today so we can sort it out.\n\n{company}" % V['pause']),
'common': ('Saved replies', V['common']),
'auto_reply': ('Out-of-hours reply', "{company}: thanks for your message. %s We will reply when we open at {open_time}." % V['ooh']),
'renewal_due': ('Agreement renewal coming up', 'Your %s renews on {renewal_date}' % V['agr'],
 "Hello {name},\n\nYour %s with {company} renews on {renewal_date}.\n\nIf %s have changed, reply before then and we will update the terms so they match what you need next.\n\n{company}" % (V['agr'], V['change'])),
'birthday': ('Birthday greeting', 'Happy birthday from {company}',
 "Hello {name},\n\nEveryone at {company} wishes you a happy birthday. We hope you get a day away from %s.\n\nBest wishes,\n{company}" % V['bday']),
'review_ask': ('Ask for feedback', V['review_subj'],
 "Dear {name},\n\n%s\n\nTell us what worked and what we should do better. It takes about one minute and goes straight to the team who ran your %s.\n\n{company}" % (V['review'], W)),
'thank_you': ('Thank you after %s' % V['Wt'], 'Thank you from {company}',
 "Hello {name},\n\n%s\n\nIf anything in what we sent is unclear or missing, reply any time and we will go through it with you.\n\n{company}" % V['thanks']),
'welcome': ('Welcome new client', 'Welcome to {company}',
 "Dear {name},\n\nThank you for registering with {company}.\n\n%s\n\n{company}" % V['reg']),
'win_back': ('Win back a lapsed client', 'Planning your next %s?' % W,
 "Hello {name},\n\n%s\n\nIf something is coming up, reply with a few lines about it and we will set up a short call.\n\n{company}" % V['winback']),
'thank_you_sms': ('Thank-you text', "{company}: thanks for working with us on your %s, {name}. Reply here if you have any questions." % W),
'first_touch': ('First touch to a lead', 'A quick idea for {lead_company}',
 "Hello {name},\n\nI noticed {reason}. %s\n\nWould a short call this week be useful to see if we can help?\n\n{company}" % V['ft']),
'follow_up': ('Lead follow-up', 'Following up',
 "Hello {name},\n\nJust following up on my last note about %s. If now is not the right time, reply and I will check back later.\n\n{company}" % V['fu']),
'newsletter': ('Monthly newsletter', 'News from {company} this month',
 "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\n%s\n\n{company}" % V['news']),
'offer': ('Seasonal offer', '{offer_title} at {company}',
 "Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}. %s\n\n{company}" % V['offer']),
'offer_sms': ('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
'quote_follow': ('Quote follow-up', 'Any questions about your quote?',
 "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. %s\n\n{company}" % V['qf']),
'quote_sent': ('Quote sent', 'Your quote from {company}',
 "Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached. It covers %s and is valid until {valid_until}.\n\nReply or click accept to go ahead, and we will confirm a start date.\n\n{company}" % V['quote']),
'confirmed': ('Booking confirmed', 'Your %s is booked for {date}' % V['booked'],
 "Hello {name},\n\nYour %s is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.\n\n%s\n\n{company}" % (V['booked'], V['book_extra'])),
'no_show': ('Missed booking', 'We missed you today',
 "Hello {name},\n\nWe had you booked for {time} today for your %s and did not manage to connect. Would you like to pick another time? Reply and we will send some options.\n\n{company}" % V['booked']),
'recall': ('Time to book again', 'Time to book your next {service}',
 "Dear {name},\n\nIt is time to book your next {service}. %s\n\nBook a time that suits you here: {link}\n\n{company}" % V['recall']),
'reminder': ('Appointment reminder email', 'Reminder: {service} on {date}',
 "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\n%s If you need to change or cancel, please reply to this email.\n\n{company}" % V['rem']),
'reminder_24h': ('Reminder the day before', "{company}: reminder, your %s is tomorrow at {time}. Reply C to confirm or reply to change it." % V['booked']),
'reminder_2h': ('Reminder 2 hours before', "{company}: %s at {time} today for your %s." % (V.get('meet', 'speak to you'), V['booked'])),
    }


def common(ref, thing):
    return ["Thanks, I am checking this with the team now.",
            "Could you send your %s so I can find it?" % ref,
            "Sorry for the trouble with your %s. Here is what we will do: ..." % thing,
            "Good, that is sorted. Is there anything else about your %s?" % thing]


def send(title, subj, intro, lines, close="If any of these details are wrong, reply to this email and we will correct our records."):
    return (title, subj, "Hello {name},\n\n%s\n\n%s\n\n%s\n\n{company}" % (intro, '\n'.join(lines), close))
