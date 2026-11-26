D = {
'invoice_sent': ('Invoice sent', 'Invoice {invoice_no} from {company}', """
Hello {name},

Invoice {invoice_no} for {total} is attached, due on {due_date}. It covers the examiner time and case work set out in the invoice lines.

You can pay online with the link below. If a case reference on it looks wrong, reply and we will check it against our case file.

{company}"""),
'receipt': ('Payment receipt', 'Payment received for invoice {invoice_no}', """
Hello {name},

Thank you. We received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.

Please keep this receipt with your case papers.

{company}"""),
'reminder_1': ('Payment reminder (friendly)', 'Reminder: invoice {invoice_no} due {due_date}', """
Hello {name},

This is a short reminder that invoice {invoice_no} for {total} is due on {due_date}.

If it has already been paid, or your solicitor is settling it, thank you and please ignore this note.

{company}"""),
'reminder_2': ('Payment reminder (overdue)', 'Invoice {invoice_no} is {days_overdue} days overdue', """
Hello {name},

Invoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.

Please arrange payment, or reply if you have a query on the hours or work billed so we can go through it with you.

{company}"""),
'reminder_final': ('Final notice', 'Final notice: invoice {invoice_no}', """
Hello {name},

We still have not received payment for invoice {invoice_no} ({total}).

Unless it is paid within 7 days we will pause further work on the case and may pass the debt to collection. Please pay or contact us today.

{company}"""),
'common': ('Saved replies', [
    "Thanks for getting in touch. Please do not use the device any further until we have spoken.",
    "Could you send me the case number so I can pull up the file?",
    "I have logged that against the case. I will come back to you once the examiner has looked at it.",
    "Understood. I have noted it in the case record and will update you when there is something to report.",
]),
'trade_faq': ('Answers to common questions', [
    "How fast can you respond? [your response times, including out of hours].",
    "Should we turn the computers off? Not without advice. Disconnect them from the network if you can, and call us before changing anything.",
    "Is this confidential? Yes. We can work under your lawyer's instruction where you want legal privilege.",
    "What does an investigation cost? It depends on how many devices and accounts are involved. [your pricing model]",
    "Can your findings be used in court? We follow recognised evidence handling practice. Whether evidence is admissible is for the court to decide.",
]),
'auto_reply': ('Out-of-hours reply', "Thanks for contacting {company}. Our office is closed. We will reply when we open at {open_time}. Please leave any affected devices as they are."),
'incident': ('Service update', "{company}: we are working on an issue affecting {service}. Next update by {time}."),
'pack_message': ('Request closed', "{company}: request {ref} is closed. Reply if you need anything more on it."),
'renewal_due': ('Retainer renewal coming up', 'Your forensic retainer renews on {renewal_date}', """
Hello {name},

Your agreement with {company} renews on {renewal_date}.

If your sites, systems or named contacts have changed, reply before then so we have the right details on file when you next call us.

{company}"""),
'birthday': ('Birthday greeting', 'Happy birthday from {company}', """
Hello {name},

Everyone at {company} wishes you a happy birthday. We hope it is a quiet, uneventful day.

{company}"""),
'review_ask': ('Ask for a review', 'Would you review our work for you?', """
Hello {name},

Now that your case is finished, would you write a short review of {company}?

A line on how we kept you informed is plenty. Please leave out any case details. It helps others who need an investigator choose with confidence.

Thank you,
{company}"""),
'send_device_owner_consents': ('Send: device owner consents', 'Device owner consent record from {company}', """
Hello {name},

Here is the consent we hold from the device owner for this examination:

Device owner: {f:full_name}
What for: {f:request_type}
Date signed: {f:signed_on}
Consent status: {f:consent_status}
People covered: {f:people_covered}
Method: {f:method}
Renew by: {f:renew_by}

Please check it against your copy. If anything is wrong, reply before we go further so we can correct it.

{company}"""),
'send_evidence_intake': ('Send: evidence intake', 'Exhibit {f:exhibit_number} booked in', """
Hello {name},

We have booked the following item into evidence:

Case number: {f:case_number}
Exhibit number: {f:exhibit_number}
Device: {f:device}
Storage GB: {f:storage_gb}
Hash recorded: {f:hash_recorded}

The item is logged on our chain of custody record. If the device description does not match what you handed over, reply and tell us.

{company}"""),
'send_expert_reports_issued': ('Send: expert reports issued', 'Expert report issued for case {f:case_ref}', """
Hello {name},

The expert report for your case has been issued:

Case reference: {f:case_ref}
Court: {f:court}
Issued on: {f:issued_on}
Pages: {f:pages}
Peer reviewed: {f:peer_reviewed}

If any of these details differ from your court papers, reply and we will check them.

{company}"""),
'send_forensic_examiner_hours': ('Send: forensic examiner hours', 'Examiner hours for case {f:case_number}', """
Hello {name},

Here are the examiner hours recorded on your case:

Case number: {f:case_number}
Examiner: {f:examiner}
Week ending: {f:week_ending}
Hours: {f:hours}

If something looks off, reply and we will go through the work log with you.

{company}"""),
'send_instruction_and_authority': ('Send: instructions and legal authority', 'Authority on file for your case', """
Hello {name},

Here is the authority we hold for this case:

Client: {f:holder_name}
Document type: {f:document_type}
Issued on: {f:issued_on}
Expires on: {f:expires_on}
Copies held: {f:copies_held}
Verified: {f:verified}

If the authority is due to expire or has been replaced, please send us the new copy.

{company}"""),
'send_instruction_and_engagement_letters': ('Send: instruction and engagement letters', 'Your letter of instruction with {company}', """
Hello {name},

Here is a summary of the letter of instruction we hold:

Client or solicitor: {f:counterparty}
Agreement type: {f:agreement_type}
Contract value: {f:contract_value}
Effective from: {f:effective_from}
Renewal date: {f:renewal_date}
Break notice: {f:break_notice}
Legal reviewed: {f:legal_reviewed}
Service levels: {f:service_levels}

If this does not match your signed copy, reply and we will correct our record.

{company}"""),
'thank_you': ('Thank you after a case', 'Thank you from {company}', """
Hello {name},

Thank you for trusting us with your case. We know these matters can be stressful.

If anything in our findings needs explaining, or your lawyer has questions, reply and we will help.

{company}"""),
'trade_welcome': ('Welcome, in your words', 'Clear answers after a breach or suspicious incident', """
Hello {name},

We help businesses facing a hacked account, data theft, staff misconduct or ransomware. Our investigators preserve the evidence, work out what happened and explain it in plain words.

What you get with us:
- Evidence preserved properly: devices, cloud accounts and logs captured with a documented chain of custody.
- What happened, step by step: a timeline of how access was gained and what was viewed or taken.
- Insider and HR cases: discreet examination of staff devices and accounts within the law.
- Reports for insurers and lawyers: clear findings written for non-technical readers and legal teams.
- Help to close the gap: advice on stopping the same thing happening again.

Reply any time with a question.

{company}"""),
'welcome': ('Welcome new client', 'Welcome to {company}', """
Hello {name},

Welcome to {company}. Your account is set up.

Here is your onboarding plan, your examiner contact and our status page. Until we have spoken, please leave any affected devices as they are and keep a note of who has handled them.

{company}"""),
'win_back': ('Check in with a past client', 'If you ever need an investigator again', """
Hello {name},

It has been some time since we worked on a case for you.

If something new comes up, such as a suspicious login or a staff matter, reply here and we will talk it through before anything is touched.

{company}"""),
'thank_you_sms': ('Thank-you text', "{company}: thank you, {name}. Your case is in hand. Reply here if you have any questions."),
'first_touch': ('First touch to a lead', 'A quick note for {lead_company}', """
Hello {name},

I noticed {reason}. {company} investigates incidents such as hacked accounts, data theft and insider cases, and preserves the evidence along the way.

Would a short call this week be useful, so you know who to ring if something happens?

{company}"""),
'follow_up': ('Lead follow-up', 'Following up on forensic support', """
Hello {name},

I am following up on my note about forensic investigation support. If the timing is wrong, reply and I will check back later.

{company}"""),
'arrived': ('Examiner arrived', "{company}: {technician} has arrived on site to collect or image the devices."),
'done': ('Site visit done, rate us', "{company}: today's evidence collection is done. Thank you, {name}. How did we do? {link}"),
'on_way': ('Examiner on the way', "{company}: {technician} is on the way and should arrive around {eta}. Please leave the devices untouched."),
'newsletter': ('Monthly newsletter', 'Forensics notes from {company}', """
Hello {name},

Here is what is new at {company} this month: {news}.

A standing reminder: if you suspect an incident, disconnect from the network, avoid switching devices off, and call us first.

{company}"""),
'offer': ('Seasonal offer', '{offer_title} at {company}', """
Hello {name},

{offer_text}

This runs until {end_date}. Reply if you would like to talk it through.

{company}"""),
'offer_sms': ('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
'quote_follow': ('Quote follow-up', 'Any questions on quote {quote_no}?', """
Hello {name},

I wanted to check whether you had questions about quote {quote_no}.

If the number of devices or accounts in scope has changed, tell us and we will revise it.

{company}"""),
'quote_sent': ('Quote sent', 'Your investigation quote from {company}', """
Hello {name},

Thank you for asking. Quote {quote_no} for {total} is attached and is valid until {valid_until}.

It sets out the devices and accounts we would examine and what the report will cover. Reply or click accept to go ahead.

{company}"""),
'confirmed': ('Meeting confirmed', 'Your case meeting is booked for {date}', """
Hello {name},

Your meeting with us is booked for {date} at {time}. Add it to your calendar with the link below, and use the same link if you need to change it.

{company}"""),
'no_show': ('Missed meeting', 'Sorry we did not connect today', """
Hello {name},

We had a meeting booked with you for {time} today. Would you like to arrange another time to go through the case?

{company}"""),
'recall': ('Time to book again', 'Time to book your next {service}', """
Dear {name},

It is time to book your next {service}. A regular check keeps your incident contacts and readiness steps up to date.

Book a time that suits you here: {link}

{company}"""),
'reminder': ('Appointment reminder email', 'Reminder: {service} on {date}', """
Dear {name},

This is a reminder of your {service} with us on {date} at {time}.

If you need to change or cancel, please reply to this email.

{company}"""),
'reminder_24h': ('Reminder 24 hours before', "{company}: your case meeting is tomorrow at {time}. Reply C to confirm or R to rearrange."),
'reminder_2h': ('Reminder 2 hours before', "{company}: speak to you at {time} today about your case."),
'cancel': ('Plan cancelled', 'Your plan has been cancelled', """
Hello {name},

Your {plan} plan ends on {end_date}. You can still call on us under it until then.

We are sorry to see you go. If you have a moment, reply and tell us why.

{company}"""),
'failed': ('Payment failed', 'We could not take your payment', """
Hello {name},

Your payment for {plan} did not go through. Please update your card here: {link}

{company}"""),
'plan_change': ('Plan changed', 'Your {company} plan has changed', """
Hello {name},

Your forensic support plan with {company} is now {plan} at {amount}.

Thank you for staying with us.

{company}"""),
'renewal': ('Renewal notice', 'Your plan renews on {renewal_date}', """
Hello {name},

Your {plan} plan renews on {renewal_date} for {amount}. There is nothing you need to do.

{company}"""),
'trial_ending': ('Trial ending', 'Your trial ends on {end_date}', """
Hello {name},

Your trial of {plan} with {company} ends on {end_date}. After that it continues at {amount}, with nothing for you to do.

If you would rather not continue, you can cancel before then.

{company}"""),
}
