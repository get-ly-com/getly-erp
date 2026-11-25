D = {
'invoice_sent': ('Invoice sent', 'Invoice {invoice_no} from {company}', """
Hello {name},

Invoice {invoice_no} for {total} is attached, due on {due_date}. It covers the audit readiness work in the invoice lines, such as gap review, policy writing or evidence collection.

You can pay online with the link below. If a line does not match what we agreed, reply and we will check it.

{company}"""),
'receipt': ('Payment receipt', 'Payment received for invoice {invoice_no}', """
Hello {name},

We received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.

Thank you. Work towards your audit carries on as planned.

{company}"""),
'reminder_1': ('Payment reminder (friendly)', 'Invoice {invoice_no} falls due on {due_date}', """
Hello {name},

A quick reminder that invoice {invoice_no} for {total} is due on {due_date}.

If it is already paid, thank you, and please ignore this.

{company}"""),
'reminder_2': ('Payment reminder (overdue)', 'Invoice {invoice_no} is now overdue', """
Hello {name},

Invoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.

Please pay today, or reply if your accounts team needs a purchase order or a correction.

{company}"""),
'reminder_final': ('Final notice', 'Final notice: invoice {invoice_no}', """
Hello {name},

We have not received payment for invoice {invoice_no} ({total}).

Unless it is paid within 7 days we will pause further work on your audit preparation and may pass the debt to collection. Please pay or reply today.

{company}"""),
'common': ('Saved replies', [
    "Thanks, I will check that against the control and come back to you.",
    "Could you upload the evidence to the shared folder so I can review it?",
    "Good question for the auditor. I will add it to the list for your readiness call.",
    "That closes the gap. I have marked the control as ready in the tracker.",
]),
'trade_faq': ('Answers to common questions', [
    "Do you issue the certificate? No. Certification is done by an accredited audit body. We prepare you for it.",
    "How long does it take? It depends on your starting point. The gap review gives a timeline, often [your typical timeline].",
    "What does it cost? The gap review is [your price]. Implementation support is quoted after.",
    "Which standards do you cover? [your covered standards].",
    "Do we need special software? Not necessarily. We can work with tools you already use or recommend one.",
]),
'auto_reply': ('Out-of-hours reply', "Thanks for your message to {company}. We are closed and will reply when we open at {open_time}."),
'incident': ('Service update', "{company}: we are fixing an issue affecting {service}. Next update by {time}."),
'pack_message': ('Request closed', "{company}: request {ref} is closed. Reply if you need anything more on it."),
'renewal_due': ('Renewal coming up', 'Your compliance support renews on {renewal_date}', """
Hello {name},

Your agreement with {company} renews on {renewal_date}.

If your audit dates, scope or standards have changed, reply before then so we can plan the year around them.

{company}"""),
'birthday': ('Birthday greeting', 'Happy birthday from {company}', """
Hello {name},

All of us at {company} wish you a happy birthday. We hope the evidence requests can wait until tomorrow.

{company}"""),
'review_ask': ('Ask for a review', 'Did we help you get audit-ready?', """
Hello {name},

Would you write a short review of {company}? A line on how we helped you prepare for the audit is plenty.

It helps other companies facing their first ISO 27001 or SOC 2 audit.

Thank you,
{company}"""),
'send_control_testing': ('Send: control testing', 'Control test result: {f:control_id}', """
Hello {name},

Here is the result of our latest test on one of your controls:

Control ID: {f:control_id}
Framework: {f:framework}
Samples tested: {f:samples_tested}
Exceptions: {f:exceptions}

If there are exceptions, we will agree a fix with the control owner before the auditor tests it. Reply with any questions.

{company}"""),
'send_policy_and_monitoring_acknowledgements': ('Send: policy and monitoring acknowledgements', 'Staff acknowledgement record', """
Hello {name},

Here is a staff acknowledgement we have on file:

Employee: {f:subject_name}
What for: {f:request_type}
Date given: {f:given_on}
Status: {f:status}
Records covered: {f:records_covered}
Captured by: {f:captured_by}
Review by: {f:review_by}

Auditors often ask for these, so reply if anything is missing or wrong.

{company}"""),
'send_policy_attestations': ('Send: policy attestations', 'Policy sign-off status: {f:policy}', """
Hello {name},

Here is where staff sign-off stands for this policy:

Policy: {f:policy}
Due date: {f:due_date}
Staff: {f:staff}
Staff attested: {f:staff_attested}

If some staff have not signed yet, a reminder from their manager usually helps before the due date.

{company}"""),
'send_supplier_security_contracts': ('Send: supplier security contracts', 'Supplier contract on your register: {f:counterparty}', """
Hello {name},

Here is a supplier contract from your supplier security register:

Supplier: {f:counterparty}
Contract type: {f:contract_type}
Contract value: {f:contract_value}
Commenced: {f:commenced}
Expiry date: {f:expires_on}
Termination notice: {f:termination_notice}
Auto renews: {f:auto_renews}
Service levels: {f:service_levels}

If this does not match the signed contract, reply and we will update the register.

{company}"""),
'thank_you': ('Thank you after kick-off', 'Thank you from {company}', """
Hello {name},

Thank you for choosing {company} to help with your audit preparation.

If any part of the gap list or a policy draft is unclear, reply and we will go through it.

{company}"""),
'trade_welcome': ('Welcome, in your words', 'Get audit-ready and win the deals that need it', """
Hello {name},

We help companies asked by clients for ISO 27001, SOC 2 or similar before they sign. We find your gaps, write what is missing and prepare you for the auditor.

What you get with us:
- A clear gap list: each control in the standard checked against what you do today.
- Policies that fit your size: written for how your company works, not copied from a large enterprise.
- A simple risk register: risks rated and owned, with a light routine to keep it current.
- Evidence collected as you go: a tidy evidence pack so the audit is not a last-minute scramble.
- Questionnaires answered faster: a reusable answer library for client security questionnaires.

Reply any time with a question.

{company}"""),
'welcome': ('Welcome new client', 'Welcome to {company}', """
Hello {name},

Welcome to {company}. Your account is ready.

Here is your onboarding plan, your consultant contact and our status page. We start with the gap review, so please have your current policies to hand.

{company}"""),
'win_back': ('Win back a lapsed client', 'Is your next audit on the calendar?', """
Hello {name},

It has been a while since we worked on your compliance programme.

Surveillance audits and client questionnaires keep coming. If you would like a check on where your controls stand today, reply and we will set it up.

{company}"""),
'thank_you_sms': ('Thank-you text', "{company}: thanks, {name}. Your audit preparation is under way. Reply here with any questions."),
'first_touch': ('First touch to a lead', 'A quick idea for {lead_company}', """
Hello {name},

I noticed {reason}. {company} prepares companies for ISO 27001 and SOC 2 audits, from gap review to evidence pack.

Would a short call this week be useful?

{company}"""),
'follow_up': ('Lead follow-up', 'Following up on audit readiness', """
Hello {name},

I am following up on my note about ISO 27001 and SOC 2 preparation. If the timing is wrong, reply and I will check back later.

{company}"""),
'arrived': ('Consultant arrived', "{company}: {technician} has arrived for today's workshop."),
'done': ('Workshop done, rate us', "{company}: today's compliance workshop is done. Thank you, {name}. How did we do? {link}"),
'on_way': ('Consultant on the way', "{company}: {technician} is on the way and should arrive around {eta}."),
'newsletter': ('Monthly newsletter', 'Compliance notes from {company}', """
Hello {name},

Here is what is new at {company} this month: {news}.

If a change to a standard affects your controls, we will raise it at your next review.

{company}"""),
'offer': ('Seasonal offer', '{offer_title} at {company}', """
Hello {name},

{offer_text}

Available until {end_date}. Reply if you would like to discuss it.

{company}"""),
'offer_sms': ('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
'quote_follow': ('Quote follow-up', 'Questions on quote {quote_no}?', """
Hello {name},

I wanted to check whether you had any questions about quote {quote_no}.

We can change the standards or scope covered. Reply with what you need.

{company}"""),
'quote_sent': ('Quote sent', 'Your audit readiness quote from {company}', """
Hello {name},

Thank you for asking. Quote {quote_no} for {total} is attached and is valid until {valid_until}.

It sets out the standard, the scope and the work to get you ready. Reply or click accept to go ahead.

{company}"""),
'confirmed': ('Workshop confirmed', 'Your session is booked for {date}', """
Hello {name},

Your session with us is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.

{company}"""),
'no_show': ('Missed session', 'We missed each other today', """
Hello {name},

We had a session booked with you for {time} today. Would you like to book another time?

{company}"""),
'recall': ('Time to book again', 'Time to book your next {service}', """
Dear {name},

It is time to book your next {service}. A regular review keeps your risk register and evidence current between audits.

Book a time that suits you here: {link}

{company}"""),
'reminder': ('Appointment reminder email', 'Reminder: {service} on {date}', """
Dear {name},

This is a reminder of your {service} on {date} at {time}.

If you need to change or cancel, please reply to this email.

{company}"""),
'reminder_24h': ('Reminder 24 hours before', "{company}: your compliance session is tomorrow at {time}. Reply C to confirm or R to rearrange."),
'reminder_2h': ('Reminder 2 hours before', "{company}: speak at {time} today. Have any open evidence items to hand."),
'cancel': ('Cancellation confirmed', 'Your plan has been cancelled', """
Hello {name},

Your {plan} plan ends on {end_date}. We keep supporting you until then.

We are sorry to see you go. If you have a moment, reply and tell us why.

{company}"""),
'failed': ('Payment failed', 'We could not take your payment', """
Hello {name},

Your payment for {plan} did not go through. Please update your card here: {link}

{company}"""),
'plan_change': ('Plan changed', 'Your {company} plan has changed', """
Hi {name},

Your compliance support plan with {company} is now {plan} at {amount}.

Thank you for staying with us.

{company}"""),
'renewal': ('Renewal notice', 'Your plan renews on {renewal_date}', """
Hello {name},

Your {plan} plan renews on {renewal_date} for {amount}. Nothing is needed from you.

{company}"""),
'trial_ending': ('Trial ending', 'Your trial ends on {end_date}', """
Hi {name},

Your trial of {plan} with {company} ends on {end_date}. After that it continues at {amount}, with nothing for you to do.

If you would rather not continue, you can cancel before then.

{company}"""),
}
