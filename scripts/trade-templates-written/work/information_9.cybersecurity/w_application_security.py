D = {
'invoice_sent': ('Invoice sent', 'Invoice {invoice_no} from {company}', """
Hello {name},

Invoice {invoice_no} for {total} is attached and due on {due_date}. It covers the code review and application security work set out on it.

You can pay online with the link below. If your finance team needs the statement of work or a PO number referenced, reply and we will reissue it.

Thank you for choosing {company}."""),
'receipt': ('Payment receipt', 'Thank you, payment received', """
Hello {name},

We received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.

Thank you.

{company}"""),
'reminder_1': ('Payment reminder (friendly)', 'Reminder: invoice {invoice_no} is due', """
Hello {name},

A quick reminder that invoice {invoice_no} for {total} is due on {due_date}.

If you have already paid, thank you and please ignore this.

{company}"""),
'reminder_2': ('Payment reminder (overdue)', 'Invoice {invoice_no} is now overdue', """
Hello {name},

Invoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.

Please pay today, or reply if something on the invoice does not match the review we carried out.

{company}"""),
'reminder_final': ('Final notice', 'Final notice: invoice {invoice_no}', """
Hello {name},

We have not received payment for invoice {invoice_no} ({total}).

Unless it is paid within 7 days we will pause further work, including reviews and pipeline support, and may pass the debt to collection. Please pay or reply today.

{company}"""),
'common': ('Saved replies', [
    "Thanks, I am looking into this now.",
    "Could you send the repo name, finding ID or ticket number so I can check?",
    "Sorry for the trouble. Here is what we will do: ...",
    "Glad the fix is in. Anything else your developers need from us?",
]),
'trade_faq': ('Answers to common questions', [
    "Will this slow our releases? Checks are tuned to block only serious issues. The aim is fewer surprises later.",
    "Which languages do you cover? [your supported languages and frameworks].",
    "Do you need access to our repositories? Read access to the agreed repos only, under NDA.",
    "What does it cost? It is priced by app size and depth of review. [your pricing]",
    "Can this support our client audits? Yes, our report can be referenced as evidence of testing.",
]),
'auto_reply': ('Out-of-hours reply', "Thanks for your message to {company}. We are offline now and will reply when we open at {open_time}."),
'incident': ('Incident update', "{company}: we are working on an issue affecting {service}. Next update by {time}."),
'pack_message': ('Ticket resolved', "{company}: ticket {ref} is closed and the fix is verified. Reply if it shows up again."),
'renewal_due': ('Renewal coming up', 'Your application security agreement renews on {renewal_date}', """
Hello {name},

Your agreement with {company} renews on {renewal_date}.

If you have new apps, new repos or a change in release pace, reply before then and we will check the scope still fits.

{company}"""),
'birthday': ('Birthday greeting', 'Happy birthday from {company}', """
Hello {name},

Everyone at {company} wishes you a happy birthday. May your builds stay green today.

{company}"""),
'review_ask': ('Ask for a review', 'How did our review help your team?', """
Hello {name},

Would you take a minute to write a short review of {company}? A line on how the findings landed with your developers is plenty.

It helps other software teams decide who to work with.

Thank you,
{company}"""),
'send_appsec_service_and_bounty_contracts': ('Send: appsec service and bounty contracts', 'Your appsec and bounty contract details from {company}', """
Hello {name},

Here is a summary of your application security or bug bounty contract with us:

Client or platform: {f:counterparty}
Agreement type: {f:agreement_type}
Contract value: {f:contract_value}
Effective from: {f:effective_from}
End date: {f:ends_on}
Break notice: {f:break_notice}
Legal reviewed: {f:legal_reviewed}
Service levels: {f:service_levels}

If anything does not match your signed copy, reply and we will correct it.

{company}"""),
'send_bug_bounty_reports': ('Send: bug bounty reports', 'Bug bounty report {f:report_id} from {company}', """
Hello {name},

Here is where this bug bounty report stands:

Report ID: {f:report_id}
Severity: {f:severity}
Received on: {f:received_on}
Bounty paid: {f:bounty_paid}
Fixed: {f:fixed}

If any of this is out of date, reply and we will update it.

{company}"""),
'send_threat_models': ('Send: threat models', 'Your threat model from {company}', """
Hello {name},

Here is a summary of the threat model we built for your application:

Application: {f:application}
Method: {f:method}
Modelled on: {f:modelled_on}
Threats identified: {f:threats}
Mitigations agreed: {f:mitigations_agreed}

If your team sees a threat we missed, or a mitigation has changed, reply and we will update the model.

{company}"""),
'thank_you': ('Thank you after a review', 'Thank you from {company}', """
Hello {name},

Thank you for having us review your application. We hope the findings were clear and your developers found them useful.

If a fix needs a second look, reply and we will check it.

{company}"""),
'trade_welcome': ('Welcome, in your words', 'Catch security bugs before your customers do', """
Hello {name},

We work with software teams shipping web and mobile apps. We review your code and pipeline, find the flaws that matter and help your developers fix them without slowing releases.

What you get with us:
- Code review that finds real issues: manual and automated review focused on flaws attackers use.
- Noise filtered out: scanner findings checked and ranked so developers fix what matters.
- Safer dependencies: third-party libraries scanned, with update paths suggested.
- Checks in your pipeline: security tests in CI, so issues block a merge, not a release.
- Developer training: short sessions using examples from your own code.

Reply any time with a question.

{company}"""),
'welcome': ('Welcome new client', 'Welcome to {company}', """
Hello {name},

Welcome to {company}. Your account is ready.

Attached is your onboarding plan. It starts with agreeing which apps and repos are in scope and who on your team receives findings. You will also find your support contact and our status page.

{company}"""),
'win_back': ('Win back a lapsed client', 'Has your code changed since our last review?', """
Hello {name},

It has been a while since we last reviewed your application.

New features, new libraries and new developers all change the risk. If you would like a fresh look before your next big release, reply and we will scope it.

{company}"""),
'thank_you_sms': ('Thank-you text', "{company}: thanks, {name}. Your review is complete and the report is with you. Reply here with any questions."),
'first_touch': ('First touch to a lead', 'A quick idea for {lead_company}', """
Hello {name},

I noticed {reason}. {company} helps software teams find and fix security flaws in their code and pipeline before release.

Would a short call this week be useful?

{company}"""),
'follow_up': ('Lead follow-up', 'Following up', """
Hello {name},

Just following up on my last note about application security. If now is not the right time, reply and I will check back after your next release.

{company}"""),
'arrived': ('Consultant arrived', "{company}: {technician} has arrived for today's session."),
'done': ('Job done, rate us', "{company}: today's review work is done. Thank you, {name}. How did we do? {link}"),
'on_way': ('Consultant on the way', "{company}: {technician} is on the way and should arrive around {eta}."),
'newsletter': ('Monthly newsletter', 'Application security notes from {company}', """
Hello {name},

Here is what is new at {company} this month: {news}.

If a library you use has a serious new flaw, we will say so here too.

{company}"""),
'offer': ('Seasonal offer', '{offer_title} at {company}', """
Hello {name},

{offer_text}

Offer ends {end_date}. Reply if you would like to use it for one of your apps.

{company}"""),
'offer_sms': ('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
'quote_follow': ('Quote follow-up', 'Any questions about your quote?', """
Hello {name},

I wanted to check whether you had any questions about quote {quote_no}.

We can change which apps are in scope or how deep the review goes. Reply with what you need.

{company}"""),
'quote_sent': ('Quote sent', 'Your application security quote from {company}', """
Hello {name},

Thank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}.

It lists the apps and repos in scope. Reply or click accept to go ahead.

{company}"""),
'confirmed': ('Booking confirmed', 'Your session is booked for {date}', """
Hello {name},

Your session with us is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.

{company}"""),
'no_show': ('Missed session', 'We missed you today', """
Hello {name},

We had a session booked with you for {time} today. Would you like to book another time?

{company}"""),
'recall': ('Time to book again', 'Time to book your next {service}', """
Dear {name},

It is time to book your next {service}. Code that has shipped since your last review has not been checked yet.

Book a time that suits you here: {link}

{company}"""),
'reminder': ('Appointment reminder email', 'Reminder: {service} on {date}', """
Dear {name},

This is a reminder of your {service} on {date} at {time}.

Please make sure the agreed repo access is in place. If you need to change or cancel, reply to this email.

{company}"""),
'reminder_24h': ('Reminder 24 hours before', "{company}: your session is tomorrow at {time}. Reply C to confirm or R to rearrange."),
'reminder_2h': ('Reminder 2 hours before', "{company}: speak to you at {time} today."),
'cancel': ('Cancellation confirmed', 'Your plan has been cancelled', """
Hello {name},

Your {plan} plan ends on {end_date}.

We are sorry to see you go. If you have a moment, reply and tell us why.

{company}"""),
'failed': ('Payment failed', 'We could not take your payment', """
Hello {name},

Your payment for {plan} did not go through. Please update your card here: {link}

{company}"""),
'plan_change': ('Plan changed', 'Your {company} plan has changed', """
Hi {name},

Your application security plan with {company} is now {plan} at {amount}.

Thank you for staying with us.

{company}"""),
'renewal': ('Renewal notice', 'Your plan renews on {renewal_date}', """
Hello {name},

Your {plan} plan renews on {renewal_date} for {amount}. You do not need to do anything.

{company}"""),
'trial_ending': ('Trial ending', 'Your trial ends on {end_date}', """
Hi {name},

Your trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep it.

If you would rather not continue, you can cancel before then.

{company}"""),
}
