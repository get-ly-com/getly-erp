D = {
'invoice_sent': ('Invoice sent', 'Invoice {invoice_no} from {company}', """
Hello {name},

Invoice {invoice_no} for {total} is attached. It covers the firewall, Wi-Fi and network work shown on the invoice, and payment is due on {due_date}.

You can pay online with the link below. If a line does not match the work we agreed, reply and we will check it.

Thank you for choosing {company}."""),
'receipt': ('Payment receipt', 'Thank you, payment received', """
Hello {name},

We received {amount} on {date} against invoice {invoice_no}. Your balance with us is now {balance}.

Thank you. Please keep this email with your network support records.

{company}"""),
'reminder_1': ('Payment reminder (friendly)', 'Reminder: invoice {invoice_no} is due', """
Hello {name},

A quick reminder that invoice {invoice_no} for {total}, for your network security work, is due on {due_date}.

If you have already paid, thank you and please ignore this. If your accounts team needs a copy or a PO number on it, just reply.

{company}"""),
'reminder_2': ('Payment reminder (overdue)', 'Invoice {invoice_no} is now overdue', """
Hello {name},

Invoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.

Please pay today using the link on the invoice. If something on it is wrong, or you are waiting on a sign-off for the firewall work, reply and tell us so we can sort it out.

{company}"""),
'reminder_final': ('Final notice', 'Final notice: invoice {invoice_no}', """
Hello {name},

We have still not received payment for invoice {invoice_no} ({total}).

Unless it is paid within 7 days, we will pause further work on your network and may pass the debt to collection. We would much rather settle it with you, so please pay or reply today.

{company}"""),
'common': ('Saved replies', [
    "Thanks, I am checking this on our side now.",
    "Could you send the site name or ticket number so I can find it?",
    "Sorry for the disruption. Here is what we will do next: ...",
    "Good to hear the connection is back to normal. Anything else on the network?",
]),
'trade_faq': ('Answers to common questions', [
    "Do we need new equipment? Not always. We first check whether your current firewall and switches can be set up properly.",
    "Will the internet go down while you work? We plan changes for [your quiet hours] to keep disruption low.",
    "What does it cost? [your pricing]. Any equipment is quoted separately.",
    "Which areas do you cover? [your service area].",
    "Can you look after several branches? Yes, we can connect and secure sites across [your coverage].",
]),
'auto_reply': ('Out-of-hours reply', "Thanks for contacting {company}. Our office is closed. We will reply when we open at {open_time}."),
'incident': ('Incident update', "{company}: we are working on a network issue affecting {service}. Next update by {time}."),
'pack_message': ('Ticket resolved', "{company}: network ticket {ref} is fixed. Reply here if the problem comes back."),
'renewal_due': ('Renewal coming up', 'Your network support renews on {renewal_date}', """
Hello {name},

Your network support agreement with {company} renews on {renewal_date}.

If you have opened new sites, added staff working from home or changed equipment, reply before then and we will check the agreement still covers it.

{company}"""),
'birthday': ('Birthday greeting', 'Happy birthday from {company}', """
Hello {name},

Happy birthday from all of us at {company}. We hope you get a quiet day with nothing on the network asking for your attention.

{company}"""),
'review_ask': ('Ask for a review', 'How did the network work go?', """
Hello {name},

Would you take a minute to write a short review of the work {company} did on your network? A line on how the firewall or Wi-Fi changes went is plenty.

It helps other businesses decide who to trust with their network.

Thank you,
{company}"""),
'send_managed_firewall_and_support_contracts': ('Send: managed firewall and support contracts', 'Your managed firewall contract details from {company}', """
Hello {name},

Here is a summary of your managed firewall and support contract with us:

Client or vendor: {f:counterparty}
Contract: {f:contract}
Total value: {f:total_value}
Start date: {f:starts_on}
Expiry date: {f:expires_on}
Break notice: {f:break_notice}
Auto renews: {f:auto_renews}
Key terms: {f:key_terms}

If any of this does not match your copy, reply and we will correct it.

{company}"""),
'send_network_segmentation_tests': ('Send: network segmentation tests', 'Your network segmentation test results from {company}', """
Hello {name},

Here are the results of the segmentation test on your network:

Segment: {f:segment}
Test date: {f:test_date}
Paths tested: {f:paths_tested}
Unexpected paths: {f:unexpected_paths}

Any unexpected path means one part of the network can reach another when it should not. We will go through what needs closing with you.

{company}"""),
'thank_you': ('Thank you after a project', 'Thank you from {company}', """
Hello {name},

Thank you for trusting us with your network. We hope the work went as you expected and your team has noticed nothing but a steadier connection.

If anything is not working as it should, reply and we will look at it.

{company}"""),
'trade_welcome': ('Welcome, in your words', 'Lock down your office network and remote access', """
Hello {name},

We look after networks for businesses with offices, shops or sites linked to each other and to staff at home. We check, secure and monitor them so one weak device cannot open the door to everything else.

What you get with us:
- Firewalls set up and maintained: configured, updated and reviewed regularly.
- A network split by risk: guests, cameras, tills and office systems kept apart.
- Secure remote access: staff connect with multi-factor login.
- Secure Wi-Fi: staff and guest Wi-Fi separated and properly encrypted.
- Monitoring and alerts: suspicious traffic flagged to our team during [your monitoring hours].

Reply any time with a question.

{company}"""),
'welcome': ('Welcome new client', 'Welcome to {company}', """
Hello {name},

Welcome to {company}. Your account is set up.

Attached is your onboarding plan, which starts with a look at your sites, firewalls and Wi-Fi. You will also find your support contact and the link to our status page.

Reply to this email with any questions before we start.

{company}"""),
'win_back': ('Win back a lapsed client', 'Is your network still set up the way it should be?', """
Hello {name},

It has been a while since we last worked on your network.

New sites, new devices on the Wi-Fi and staff working from home can all leave gaps in rules that were right a year ago. If you would like us to take another look, reply and we will arrange a time.

{company}"""),
'thank_you_sms': ('Thank-you text', "{company}: thanks, {name}. Your network work is complete. Reply here if anything is not right."),
'first_touch': ('First touch to a lead', 'A quick idea for {lead_company}', """
Hello {name},

I noticed {reason}. {company} secures office and branch networks, from firewalls and Wi-Fi to remote access for staff.

Would a short call this week be useful to see whether it applies to you?

{company}"""),
'follow_up': ('Lead follow-up', 'Following up on your network', """
Hello {name},

Just following up on my last note about securing your network. If now is not the right time, reply and I will check back later.

{company}"""),
'arrived': ('Engineer arrived', "{company}: {technician} has arrived on site for your network work."),
'done': ('Job done, rate us', "{company}: the network work is finished. Thank you, {name}. How did we do? {link}"),
'on_way': ('Engineer on the way', "{company}: {technician} is on the way to your site and should arrive around {eta}."),
'newsletter': ('Monthly newsletter', 'Network security news from {company}', """
Hello {name},

Here is what is new at {company} this month: {news}.

We also mention any firewall or router updates that need attention, so you can check yours are current.

{company}"""),
'offer': ('Seasonal offer', '{offer_title} at {company}', """
Hello {name},

{offer_text}

This offer ends on {end_date}. Reply if you would like to book it for your network.

{company}"""),
'offer_sms': ('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
'quote_follow': ('Quote follow-up', 'Any questions about your network quote?', """
Hello {name},

I wanted to check whether you had any questions about quote {quote_no}.

We can change the number of sites, the scope or the equipment list if that suits you better. Just reply with what you need.

{company}"""),
'quote_sent': ('Quote sent', 'Your network security quote from {company}', """
Hello {name},

Thank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}.

Equipment is listed separately, so you can see what we reuse and what is new. Reply or click accept to go ahead.

{company}"""),
'confirmed': ('Booking confirmed', 'Your network visit is booked for {date}', """
Hello {name},

Your network visit is booked for {date} at {time}. Add it to your calendar with the link below, or use the same link to change it.

Please make sure someone can give our engineer access to the comms cabinet.

{company}"""),
'no_show': ('Missed booking', 'We missed you today', """
Hello {name},

We had your network visit booked for {time} today, but it did not go ahead.

Would you like to book another time? Reply and we will find one that works.

{company}"""),
'recall': ('Time to book again', 'Time to book your next {service}', """
Dear {name},

It is time to book your next {service}. Regular reviews keep firewall rules tidy and pick up changes nobody wrote down.

Book a time that suits you here: {link}

{company}"""),
'reminder': ('Appointment reminder email', 'Reminder: {service} on {date}', """
Dear {name},

This is a reminder of your {service} on {date} at {time}.

Please have someone available who can give access to the comms cabinet and the admin logins. If you need to change or cancel, reply to this email.

{company}"""),
'reminder_24h': ('Reminder 24 hours before', "{company}: your network visit is tomorrow at {time}. Reply C to confirm or R to rearrange."),
'reminder_2h': ('Reminder 2 hours before', "{company}: our engineer will see you at {time} today for your network visit."),
'cancel': ('Cancellation confirmed', 'Your network support plan has been cancelled', """
Hello {name},

Your {plan} plan ends on {end_date}. Until then your firewall support carries on as normal.

We are sorry to see you go. If you have a moment, reply and tell us why.

{company}"""),
'failed': ('Payment failed', 'We could not take your payment', """
Hello {name},

Your payment for {plan} did not go through. Please update your card here: {link}

{company}"""),
'plan_change': ('Plan changed', 'Your {company} plan has changed', """
Hi {name},

Your network support plan with {company} is now {plan} at {amount}.

Thank you for staying with us. Reply if you want to check what the new plan covers.

{company}"""),
'renewal': ('Renewal notice', 'Your plan renews on {renewal_date}', """
Hello {name},

Your {plan} plan renews on {renewal_date} for {amount}. You do not need to do anything. Your firewall support and monitoring carry on as they are.

{company}"""),
'trial_ending': ('Trial ending', 'Your trial ends on {end_date}', """
Hi {name},

Your trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep it.

If you would rather not continue, you can cancel before then.

{company}"""),
}
