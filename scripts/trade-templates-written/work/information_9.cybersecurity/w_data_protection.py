D = {
'invoice_sent': ('Invoice sent', 'Invoice {invoice_no} from {company}', """
Hello {name},

Invoice {invoice_no} for {total} is attached, due on {due_date}. It covers the data protection work shown in the invoice lines, such as data mapping, access reviews or privacy records.

You can pay online with the link below. If a line does not match the work agreed, reply and we will check it.

{company}"""),
'receipt': ('Payment receipt', 'Thank you, payment received', """
Hello {name},

We received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.

Thank you for paying.

{company}"""),
'reminder_1': ('Payment reminder (friendly)', 'Reminder: invoice {invoice_no}', """
Hello {name},

A friendly reminder that invoice {invoice_no} for {total} is due on {due_date}.

If you have already paid, thank you, and please ignore this.

{company}"""),
'reminder_2': ('Payment reminder (overdue)', 'Invoice {invoice_no} is past due', """
Hello {name},

Invoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.

Please pay when you can today, or reply if there is a problem with the invoice so we can put it right.

{company}"""),
'reminder_final': ('Final notice', 'Final notice: invoice {invoice_no}', """
Hello {name},

We have not received payment for invoice {invoice_no} ({total}).

Unless it is paid within 7 days we will pause further work and may pass the debt to collection. Please pay or reply today.

{company}"""),
'common': ('Saved replies', [
    "Thanks, I am looking at the request now and will reply shortly.",
    "Could you tell me which system or record this relates to?",
    "That question touches on the law itself, so please check it with your lawyer. I can give them the technical details they need.",
    "Thanks, I have updated your records. Is there anything else on your privacy list?",
]),
'trade_faq': ('Answers to common questions', [
    "Is this legal advice? No. We provide technical and compliance support and can work with your lawyer.",
    "Which privacy rules do you cover? [your covered regulations].",
    "What does a review cost? [your pricing] after a short scoping call.",
    "Will scanning expose our data to you? Scanning tools run in your environment, under NDA.",
    "How long does it take? Usually [your typical timeline].",
]),
'auto_reply': ('Out-of-hours reply', "Thanks for contacting {company}. Our office is closed and we will reply when we open at {open_time}."),
'incident': ('Service update', "{company}: we are fixing an issue affecting {service}. Next update by {time}."),
'pack_message': ('Request closed', "{company}: request {ref} is closed. Reply if you need anything more on it."),
'renewal_due': ('Renewal coming up', 'Your data protection support renews on {renewal_date}', """
Hello {name},

Your agreement with {company} renews on {renewal_date}.

If you have added systems, suppliers or new kinds of personal data since we started, reply before then so we can include them.

{company}"""),
'birthday': ('Birthday greeting', 'Happy birthday from {company}', """
Hello {name},

Everyone at {company} wishes you a very happy birthday.

{company}"""),
'review_ask': ('Ask for a review', 'How has our privacy work helped?', """
Hello {name},

Would you write a short review of {company}? A sentence on how we helped you get your data records in order is plenty.

It helps other companies find support they can trust.

Thank you,
{company}"""),
'send_breach_notifications': ('Send: breach notifications', 'Breach record {f:breach_id}', """
Hello {name},

Here is the record we hold for this breach:

Breach ID: {f:breach_id}
Records affected: {f:records_affected}
Hours to notify: {f:hours_to_notify}
Regulator notified: {f:regulator_notified}

Please check these details with your team and your lawyer. If anything is wrong or has changed, reply straight away so the record stays accurate.

{company}"""),
'send_data_inventory': ('Send: data inventory', 'Data inventory entry: {f:system}', """
Hello {name},

Here is an entry from your data inventory:

System: {f:system}
Data category: {f:data_category}
Owner: {f:owner}
Records: {f:records}

If the owner has changed or the system holds other kinds of data, reply and we will update the map.

{company}"""),
'send_data_processing_agreements': ('Send: data processing agreements', 'Your data processing agreement summary', """
Hello {name},

Here is a summary of a data processing agreement on your register:

Processor or controller: {f:party}
Contract type: {f:contract_type}
Annual value: {f:annual_value}
Start date: {f:starts_on}
Expiry date: {f:expires_on}
Notice period: {f:notice_period}
Signed copy held: {f:signed_copy}
Service levels: {f:service_levels}

If this does not match the signed agreement, reply and we will correct the register.

{company}"""),
'send_data_subject_requests': ('Send: data subject requests', 'Data subject request {f:request_id}', """
Hello {name},

Here is the status of a data subject request we are tracking for you:

Request ID: {f:request_id}
Type: {f:type}
Received: {f:received}
Days to close: {f:days_to_close}

Reply if you need help gathering the records for this request.

{company}"""),
'send_records_of_processing': ('Send: records of processing', 'Record of processing: {f:activity}', """
Hello {name},

Here is an entry from your record of processing activities:

Activity: {f:activity}
Lawful basis: {f:lawful_basis}
Reviewed on: {f:reviewed_on}
Data subjects: {f:data_subjects}
International transfer: {f:international_transfer}

If the activity has changed since the review, reply and we will update it. Questions on the lawful basis are best checked with your lawyer.

{company}"""),
'thank_you': ('Thank you after setup', 'Thank you from {company}', """
Hello {name},

Thank you for working with us on your data protection.

If any finding or record we send is unclear, reply and we will explain it.

{company}"""),
'trade_welcome': ('Welcome, in your words', 'Know where your personal data is and who can see it', """
Hello {name},

We work with companies that hold customer, patient or staff data across many systems. We find where sensitive data sits, cut back access and help you keep the records the privacy rules expect.

What you get with us:
- A map of sensitive data: personal and confidential data found across your systems and shared drives.
- Access cut back: permissions reviewed so only the right people see sensitive records.
- Encryption and leak controls: encryption at rest and rules that warn or block when data is sent out.
- Records for privacy rules: data registers and retention rules to support GDPR or [your local privacy law].
- Breach response plan: clear steps if data is lost, including who must be told and when.

We are not lawyers, and we work alongside yours. Reply any time with a question.

{company}"""),
'welcome': ('Welcome new client', 'Welcome to {company}', """
Hello {name},

Welcome to {company}. Your account is ready.

Here is your onboarding plan, your consultant contact and our status page. The first step is agreeing which systems we look at for personal data.

{company}"""),
'win_back': ('Win back a lapsed client', 'Are your data records still current?', """
Hello {name},

It has been a while since we reviewed your data protection records.

New systems and suppliers can bring in personal data nobody has mapped. If you would like a fresh look at what you hold today, reply and we will set it up.

{company}"""),
'thank_you_sms': ('Thank-you text', "{company}: thanks, {name}. Your data protection work is under way. Reply here with any questions."),
'first_touch': ('First touch to a lead', 'A quick idea for {lead_company}', """
Hello {name},

I noticed {reason}. {company} helps companies find where personal data sits, tighten who can see it and keep their privacy records in order.

Would a short call this week be useful?

{company}"""),
'follow_up': ('Lead follow-up', 'Following up on data protection', """
Hello {name},

I am following up on my note about data protection support. If now is not the right time, reply and I will check back later.

{company}"""),
'arrived': ('Consultant arrived', "{company}: {technician} has arrived for today's data protection session."),
'done': ('Session done, rate us', "{company}: today's privacy work is done. Thank you, {name}. How did we do? {link}"),
'on_way': ('Consultant on the way', "{company}: {technician} is on the way and should arrive around {eta}."),
'newsletter': ('Monthly newsletter', 'Privacy notes from {company}', """
Hello {name},

Here is what is new at {company} this month: {news}.

Where rules or guidance have changed, check with your lawyer how they apply to you. We can help with the records side.

{company}"""),
'offer': ('Seasonal offer', '{offer_title} at {company}', """
Hello {name},

{offer_text}

Ends {end_date}. Reply if you would like to know more.

{company}"""),
'offer_sms': ('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
'quote_follow': ('Quote follow-up', 'Any questions about quote {quote_no}?', """
Hello {name},

I wanted to check whether you had questions about quote {quote_no}.

We can change the systems or tasks in scope. Reply with what you need.

{company}"""),
'quote_sent': ('Quote sent', 'Your data protection quote from {company}', """
Hello {name},

Thank you for asking. Quote {quote_no} for {total} is attached and is valid until {valid_until}.

It sets out the systems we would review and the records we would produce. Reply or click accept to go ahead.

{company}"""),
'confirmed': ('Session confirmed', 'Your session is booked for {date}', """
Hello {name},

Your session with us is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.

{company}"""),
'no_show': ('Missed session', 'Shall we find another time?', """
Hello {name},

We had a session booked with you for {time} today. Would you like to book another time?

{company}"""),
'recall': ('Time to book again', 'Time to book your next {service}', """
Dear {name},

It is time to book your next {service}. Data spreads into new systems over time, so a regular review keeps your records true.

Book a time that suits you here: {link}

{company}"""),
'reminder': ('Appointment reminder email', 'Reminder: {service} on {date}', """
Dear {name},

This is a reminder of your {service} on {date} at {time}.

If you need to change or cancel, please reply to this email.

{company}"""),
'reminder_24h': ('Reminder 24 hours before', "{company}: your privacy session is tomorrow at {time}. Reply C to confirm or R to rearrange."),
'reminder_2h': ('Reminder 2 hours before', "{company}: see you at {time} today for your data protection session."),
'cancel': ('Cancellation confirmed', 'Your plan has been cancelled', """
Hello {name},

Your {plan} plan ends on {end_date}. We carry on supporting you until then.

We are sorry to see you go. If you have a moment, reply and tell us why.

{company}"""),
'failed': ('Payment failed', 'We could not take your payment', """
Hello {name},

Your payment for {plan} did not go through. Please update your card here: {link}

{company}"""),
'plan_change': ('Plan changed', 'Your {company} plan has changed', """
Hi {name},

Your data protection plan with {company} is now {plan} at {amount}.

Thank you for staying with us.

{company}"""),
'renewal': ('Renewal notice', 'Your plan renews on {renewal_date}', """
Hello {name},

Your {plan} plan renews on {renewal_date} for {amount}. No action is needed.

{company}"""),
'trial_ending': ('Trial ending', 'Your trial ends on {end_date}', """
Hi {name},

Your trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}, with nothing for you to do.

If you would rather not continue, you can cancel before then.

{company}"""),
}
