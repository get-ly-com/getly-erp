D = {
'invoice_sent': ('Invoice sent', 'Invoice {invoice_no} from {company}', """
Hello {name},

Invoice {invoice_no} for {total} is attached for the penetration test set out on the invoice. Payment is due on {due_date}.

You can pay online with the link below. If the scope or testing days on it do not match what we agreed, reply and we will check.

Thank you for choosing {company}."""),
'receipt': ('Payment receipt', 'Payment received for invoice {invoice_no}', """
Hello {name},

We received {amount} on {date} for invoice {invoice_no}. Your balance with us is now {balance}.

Thank you. Keep this email with your test report.

{company}"""),
'reminder_1': ('Payment reminder (friendly)', 'Reminder: invoice {invoice_no} is due', """
Hello {name},

A reminder that invoice {invoice_no} for {total}, for your penetration test, is due on {due_date}.

If you have already paid, thank you and please ignore this. If you need a PO number on it, reply and we will reissue it.

{company}"""),
'reminder_2': ('Payment reminder (overdue)', 'Invoice {invoice_no} is now overdue', """
Hello {name},

Invoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.

Please pay today using the link on the invoice. If you have a question about the report or the invoice, reply and we will sort it out.

{company}"""),
'reminder_final': ('Final notice', 'Final notice: invoice {invoice_no}', """
Hello {name},

We have still not received payment for invoice {invoice_no} ({total}).

Unless it is paid within 7 days, we will pause further work and may pass the debt to collection. Please pay or reply today.

{company}"""),
'common': ('Saved replies', [
    "Thanks, I am checking with the tester now.",
    "Could you send the engagement name or finding number so I can find it?",
    "Sorry for the disruption. Here is what we will do next: ...",
    "Good to hear the fix is in. Would you like us to book the retest?",
]),
'trade_faq': ('Answers to common questions', [
    "Will testing break anything? We agree limits in advance and avoid destructive tests unless you approve them.",
    "What does a test cost? It depends on scope. You get a fixed quote after scoping. [your typical range]",
    "How soon can you start? Usually within [your typical lead time].",
    "Can we share the report with our clients? Yes, the summary is written for that purpose.",
    "Can you test at night or at weekends? Yes, on request.",
]),
'auto_reply': ('Out-of-hours reply', "Thanks for contacting {company}. We are closed now and will reply when we open at {open_time}."),
'incident': ('Incident update', "{company}: we have paused testing on {service} while we look into an issue. Next update by {time}."),
'pack_message': ('Ticket resolved', "{company}: ticket {ref} is closed. Reply here if you have more questions on it."),
'renewal_due': ('Renewal coming up', 'Your testing agreement renews on {renewal_date}', """
Hello {name},

Your penetration testing agreement with {company} renews on {renewal_date}.

If you have launched new apps or changed your network since the last test, reply before then and we will look at the scope with you.

{company}"""),
'birthday': ('Birthday greeting', 'Happy birthday from {company}', """
Hello {name},

Happy birthday from all the testers at {company}. We hope you have a good day.

{company}"""),
'review_ask': ('Ask for a review', 'How was your penetration test?', """
Hello {name},

Now the report is with you, would you take a minute to review your test with {company}?

Others choosing a tester read these, and a few honest words help a small firm like ours a lot.

Thank you."""),
'send_critical_finding_notifications': ('Send: critical finding notifications', 'Critical finding on {f:engagement}', """
Hello {name},

During testing we found an issue serious enough to tell you now, before the report:

Engagement: {f:engagement}
Channel: {f:channel}
Notified on: {f:notified_on}
Critical findings: {f:critical_findings}
Client acknowledged: {f:acknowledged}

Please reply to confirm you have this, and tell us if you want testing paused while you act on it.

{company}"""),
'send_engagement_scoping': ('Send: engagement scoping', 'Scope for your {f:test_type} test', """
Hello {name},

Here is the scope we have agreed for your test:

Client: {f:client}
Test type: {f:test_type}
Targets: {f:targets}
Days: {f:days}
Rules of engagement signed: {f:rules_of_engagement_signed}

Please check the targets carefully. We only test what is listed here, so reply if anything is missing or should be removed.

{company}"""),
'send_pentest_contracts_and_sows': ('Send: contracts and SOWs', 'Your testing contract summary', """
Hello {name},

Here is a summary of the testing contract we hold for you:

Client: {f:counterparty}
Contract type: {f:contract_type}
Annual value: {f:annual_value}
Commenced: {f:commenced}
Expiry date: {f:expires_on}
Termination notice: {f:termination_notice}
Auto renews: {f:auto_renews}
Service levels: {f:service_levels}

If anything differs from your signed copy, reply and we will check.

{company}"""),
'send_pentest_findings': ('Send: pentest findings', 'Finding: {f:finding}', """
Hello {name},

Here is a finding from your penetration test:

Client: {f:client}
Finding: {f:finding}
Risk: {f:risk}
CVSS score: {f:cvss_score}
Exploited: {f:exploited}

Steps to fix it are in the full report. Reply if your team wants to talk it through with the tester.

{company}"""),
'send_retest_verification': ('Send: retest verification', 'Retest results from {f:retest_date}', """
Hello {name},

We have retested the issues your team fixed:

Client: {f:client}
Finding: {f:finding}
Retest date: {f:retest_date}
Findings closed: {f:findings_closed}
Still open: {f:still_open}

For anything still open, the report explains what we saw. Reply when it is fixed and we will look again.

{company}"""),
'send_rules_of_engagement': ('Send: rules of engagement', 'Rules of engagement and authorisation', """
Hello {name},

Here is the record of the authorisation we hold for testing:

Client: {f:holder_name}
Document type: {f:document_type}
Issued on: {f:issued_on}
Expires on: {f:expires_on}
Copies held: {f:copies_held}
Verified: {f:verified}

We will not test outside these dates. Reply if anything needs changing before we start.

{company}"""),
'send_test_data_destruction': ('Send: test data destruction', 'Test data destroyed for {f:engagement}', """
Hello {name},

The data we gathered during testing has been destroyed:

Engagement: {f:engagement}
Data: {f:data}
Destroyed on: {f:destroyed_on}
Items destroyed: {f:items_destroyed}
Certificate issued: {f:certificate_issued}

Please keep this email for your audit records.

{company}"""),
'thank_you': ('Thank you after a test', 'Thank you from {company}', """
Hello {name},

Thank you for having us test your systems. We hope the report gives your team a clear list of what to fix first.

If a finding needs more explanation, reply any time.

{company}"""),
'trade_welcome': ('Welcome, in your words', 'Find your weak points before an attacker does', """
Hello {name},

We work with companies that need a test for a client, an audit or their own peace of mind. Our testers attack your apps and network within agreed rules and show you how to fix what they find.

What you get with us:
- Manual testing by people: testers chain flaws together the way real attackers do.
- Scope that fits: web apps, APIs, internal and external networks, cloud or social engineering.
- Findings ranked by risk: each one rated, with proof and steps to fix.
- Summary for leadership: a short version for managers and clients.
- Retest included: we retest fixed issues within [your retest window].

Reply any time with a question.

{company}"""),
'welcome': ('Welcome new client', 'Welcome to {company}', """
Hello {name},

Welcome to {company}. Your account is ready.

Next we will send the scoping questions and the rules of engagement for you to sign. Testing starts only once those are agreed.

Reply with the name of the person we should contact during the test.

{company}"""),
'win_back': ('Win back a lapsed client', 'Time for a fresh test?', """
Hello {name},

It has been a while since {company} last tested your systems.

If you have shipped new features or changed your network since then, a new test may be worth it. Reply and we can talk about scope.

{company}"""),
'thank_you_sms': ('Thank-you text', "Thanks for testing with {company}, {name}. Reply here if any finding needs explaining."),
'first_touch': ('First touch to a lead', 'A penetration test for {lead_company}', """
Hello {name},

I noticed {reason}. {company} runs manual penetration tests and gives you a ranked list of fixes.

Would a short call this week to talk about scope be useful?"""),
'follow_up': ('Lead follow-up', 'Following up on a penetration test', """
Hello {name},

Just following up on my note about testing your systems.

If now is not the right time, reply and I will check back later."""),
'arrived': ('Tester arrived', "{company}: {technician} has arrived on site for your test."),
'done': ('Testing done, rate us', "{company}: testing is finished and the report is on its way. Thank you, {name}. How did we do? {link}"),
'on_way': ('Tester on the way', "{company}: {technician} is on the way and should arrive around {eta}."),
'newsletter': ('Monthly newsletter', 'Testing notes from {company}', """
Hello {name},

Here is what is new at {company} this month: {news}.

Reply if you want to know whether any of it applies to your systems.

{company}"""),
'offer': ('Seasonal offer', '{offer_title} at {company}', """
Hello {name},

{offer_text}

This runs until {end_date}. Reply if you would like to discuss scope.

{company}"""),
'offer_sms': ('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
'quote_follow': ('Quote follow-up', 'Questions about quote {quote_no}?', """
Hello {name},

I wanted to check whether you had any questions about quote {quote_no} for your penetration test.

If the targets or testing days need changing, tell me and I will adjust it."""),
'quote_sent': ('Quote sent', 'Your penetration test quote from {company}', """
Hello {name},

Thank you for asking. Quote {quote_no} for {total} is attached. It sets out the scope and testing days we discussed, and is valid until {valid_until}.

Reply or click accept to go ahead, and we will send the rules of engagement.

{company}"""),
'confirmed': ('Test booked', 'Your test is booked for {date}', """
Hello {name},

Your test is booked to start on {date} at {time}. Add it to your calendar with the link below, and use the same link to change it.

Please make sure the rules of engagement are signed before then."""),
'no_show': ('Missed kick-off', 'We missed you today', """
Hello {name},

We had the kick-off booked with you for {time} today but could not reach you. Testing has not started.

Would you like to book another time?"""),
'recall': ('Time to book again', 'Time for your next {service}', """
Dear {name},

It is time for your next {service}. Regular testing catches new weak points as your systems change.

Book a time that suits you here: {link}

{company}"""),
'reminder': ('Test reminder email', 'Reminder: {service} on {date}', """
Dear {name},

This is a reminder of your {service} on {date} at {time}.

If you need to change or cancel, please reply to this email.

{company}"""),
'reminder_24h': ('Reminder 24 hours before', "{company}: your test starts tomorrow at {time}. Reply C to confirm or R to rearrange."),
'reminder_2h': ('Reminder 2 hours before', "Testing starts at {time} today. {company}"),
'cancel': ('Cancellation confirmed', 'Your {plan} plan has been cancelled', """
Hello {name},

Your {plan} plan ends on {end_date}.

If you have a moment, reply and tell us why you are leaving."""),
'failed': ('Payment failed', 'We could not take your payment', """
Hello {name},

Your payment for the {plan} plan did not go through. Please update your card here: {link}

Reply if you need help."""),
'plan_change': ('Plan changed', 'Your {company} plan has changed', """
Hi {name},

Your testing plan with {company} is now {plan} at {amount}.

Thank you for staying with us."""),
'renewal': ('Renewal notice', 'Your plan renews on {renewal_date}', """
Hello {name},

Your {plan} plan renews on {renewal_date} for {amount}. No action needed.

Reply before then if your scope has changed."""),
'trial_ending': ('Trial ending', 'Your trial ends on {end_date}', """
Hi {name},

Your trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}, and you do not need to do anything to keep it.

If you would rather not continue, you can cancel before then."""),
}
