D = {
'invoice_sent': ('Invoice sent', 'Invoice {invoice_no} from {company}', """
Hello {name},

Invoice {invoice_no} for {total} is attached, due on {due_date}. It covers cloud monitoring and response for the accounts and workloads listed.

You can pay online with the link below. If the accounts listed are not the ones we monitor for you, reply and we will check.

Thank you for choosing {company}."""),
'receipt': ('Payment receipt', 'Thank you, payment received', """
Hello {name},

We received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.

Thank you. Monitoring of your cloud accounts continues as normal.

{company}"""),
'reminder_1': ('Payment reminder (friendly)', 'Reminder: invoice {invoice_no} is due', """
Hello {name},

A quick reminder that invoice {invoice_no} for {total} is due on {due_date}.

If you have already paid, thank you and please ignore this.

{company}"""),
'reminder_2': ('Payment reminder (overdue)', 'Invoice {invoice_no} is now overdue', """
Hello {name},

Invoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.

Please pay today, or reply if there is a problem with the invoice so we can fix it.

{company}"""),
'reminder_final': ('Final notice', 'Final notice: invoice {invoice_no}', """
Hello {name},

We have not received payment for invoice {invoice_no} ({total}).

Unless it is paid within 7 days we will pause further work on your cloud accounts and may pass the debt to collection. Please pay or reply today.

{company}"""),
'common': ('Saved replies', [
    "Thanks, I am checking the alert in your cloud account now.",
    "Could you send the account ID or ticket number so I can look it up?",
    "Sorry for the trouble. Here is what we will do: ...",
    "Glad that is closed off. Anything else in the cloud we should look at?",
]),
'trade_faq': ('Answers to common questions', [
    "How is this different from a configuration check? A check looks at settings once. We watch activity all the time and respond to threats.",
    "Will the sensors slow our workloads? They are lightweight, and we test the impact during setup.",
    "What does it cost? It is priced by the workloads and accounts we monitor. [your pricing]",
    "Who acts during an incident? We follow the agreed playbooks and contact your named people. [your response times]",
    "Do you support Kubernetes? [your supported platforms].",
]),
'auto_reply': ('Out-of-hours reply', "Thanks for your message to {company}. Our office is closed. We will reply when we open at {open_time}."),
'incident': ('Incident update', "{company}: we are responding to activity affecting {service} in your cloud. Next update by {time}."),
'pack_message': ('Ticket resolved', "{company}: cloud ticket {ref} is resolved. Reply if you see it again."),
'renewal_due': ('Renewal coming up', 'Your cloud security agreement renews on {renewal_date}', """
Hello {name},

Your agreement with {company} renews on {renewal_date}.

If you have added accounts, regions or clusters since we started, reply before then so we can check they are covered.

{company}"""),
'birthday': ('Birthday greeting', 'Happy birthday from {company}', """
Hello {name},

Everyone at {company} wishes you a happy birthday. We hope the alerts stay quiet today.

{company}"""),
'review_ask': ('Ask for a review', 'How is cloud monitoring working for you?', """
Hello {name},

Would you take a minute to write a short review of {company}? A line on how we handled setup or an alert is plenty.

It helps other cloud teams decide who to trust.

Thank you,
{company}"""),
'send_cloud_security_service_contracts': ('Send: cloud security service contracts', 'Your cloud security contract details from {company}', """
Hello {name},

Here is a summary of your cloud security service contract with us:

Client: {f:party}
Agreement type: {f:agreement_type}
Contract value: {f:contract_value}
Commenced: {f:commenced}
Renewal date: {f:renewal_date}
Notice period: {f:notice_period}
Legal reviewed: {f:legal_reviewed}
SLA terms: {f:sla_terms}

If anything does not match your copy, reply and we will correct it.

{company}"""),
'send_cloud_workload_alerts': ('Send: cloud workload alerts', 'Cloud workload alerts from {company}', """
Hello {name},

Here is a summary of alerts on one of your cloud workloads:

Workload: {f:workload}
Category: {f:category}
Alert date: {f:alert_date}
Alerts: {f:alerts}

If this activity was expected, such as a planned deployment, reply and tell us so we can tune the alert.

{company}"""),
'send_compliance_benchmark_scores': ('Send: compliance benchmark scores', 'Your cloud benchmark score from {company}', """
Hello {name},

Here is the latest benchmark result for your cloud account:

Account: {f:account}
Benchmark: {f:benchmark}
Scan date: {f:scan_date}
Score (%): {f:score_pct}
Reported to client: {f:reported_to_client}

Reply if you would like us to walk through the failed checks.

{company}"""),
'send_cspm_findings': ('Send: CSPM findings', 'Cloud configuration findings from {company}', """
Hello {name},

Here is a cloud configuration finding from our posture checks:

Cloud account: {f:cloud_account}
Control: {f:control}
Framework: {f:framework}
Failed resources: {f:failed_resources}
Fixed: {f:fixed}

If these resources are being retired or are set up this way on purpose, reply and we will record it.

{company}"""),
'thank_you': ('Thank you after setup', 'Thank you from {company}', """
Hello {name},

Thank you for trusting us with your cloud. We hope setup went as you expected.

If an alert or report is unclear, reply and we will explain it.

{company}"""),
'trade_welcome': ('Welcome, in your words', 'Know the moment someone misuses your cloud', """
Hello {name},

We work with teams running production workloads, containers or Kubernetes in the cloud. We set up threat detection across your accounts and respond to suspicious activity with you.

What you get with us:
- Threat detection across accounts: logs and runtime signals watched for suspicious behaviour.
- Container and Kubernetes protection: images scanned, runtime watched, risky clusters hardened.
- Alerts checked by people: our analysts contact you only when action is needed.
- Response playbooks: agreed steps to isolate workloads and revoke keys quickly.
- Regular threat reports: a plain summary each [your reporting cycle] of what we saw and changed.

Reply any time with a question.

{company}"""),
'welcome': ('Welcome new client', 'Welcome to {company}', """
Hello {name},

Welcome to {company}. Your account is ready.

Attached is your onboarding plan, starting with read access to your cloud accounts and agreeing who we call during an incident. You will also find your support contact and our status page.

{company}"""),
'win_back': ('Win back a lapsed client', 'Is your cloud still watched?', """
Hello {name},

It has been a while since we monitored your cloud.

New accounts, services and access keys appear quickly, and each one can be missed. If you would like us to look at what is running today, reply and we will set it up.

{company}"""),
'thank_you_sms': ('Thank-you text', "{company}: thanks, {name}. Your cloud monitoring is set up. Reply here if you need anything."),
'first_touch': ('First touch to a lead', 'A quick idea for {lead_company}', """
Hello {name},

I noticed {reason}. {company} watches cloud accounts, containers and Kubernetes for misuse and responds with your team.

Would a short call this week be useful?

{company}"""),
'follow_up': ('Lead follow-up', 'Following up', """
Hello {name},

Just following up on my note about cloud security. If now is not the right time, reply and I will check back later.

{company}"""),
'arrived': ('Engineer arrived', "{company}: {technician} has arrived for today's session."),
'done': ('Job done, rate us', "{company}: today's cloud work is done. Thank you, {name}. How did we do? {link}"),
'on_way': ('Engineer on the way', "{company}: {technician} is on the way and should arrive around {eta}."),
'newsletter': ('Monthly newsletter', 'Cloud security news from {company}', """
Hello {name},

Here is what is new at {company} this month: {news}.

We also note any cloud provider changes that affect your security settings.

{company}"""),
'offer': ('Seasonal offer', '{offer_title} at {company}', """
Hello {name},

{offer_text}

Offer ends {end_date}. Reply if you would like it for your cloud accounts.

{company}"""),
'offer_sms': ('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
'quote_follow': ('Quote follow-up', 'Any questions about your quote?', """
Hello {name},

I wanted to check whether you had any questions about quote {quote_no}.

We can change the accounts or workloads covered. Reply with what you need.

{company}"""),
'quote_sent': ('Quote sent', 'Your cloud security quote from {company}', """
Hello {name},

Thank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}.

It lists the accounts and workloads we would monitor. Reply or click accept to go ahead.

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

It is time to book your next {service}. Cloud settings drift as teams ship, so a regular review catches what changed.

Book a time that suits you here: {link}

{company}"""),
'reminder': ('Appointment reminder email', 'Reminder: {service} on {date}', """
Dear {name},

This is a reminder of your {service} on {date} at {time}.

If you need to change or cancel, please reply to this email.

{company}"""),
'reminder_24h': ('Reminder 24 hours before', "{company}: your cloud session is tomorrow at {time}. Reply C to confirm or R to rearrange."),
'reminder_2h': ('Reminder 2 hours before', "{company}: speak to you at {time} today."),
'cancel': ('Cancellation confirmed', 'Your plan has been cancelled', """
Hello {name},

Your {plan} plan ends on {end_date}. We keep monitoring your accounts until then.

We are sorry to see you go. If you have a moment, reply and tell us why.

{company}"""),
'failed': ('Payment failed', 'We could not take your payment', """
Hello {name},

Your payment for {plan} did not go through. Please update your card here: {link}

{company}"""),
'plan_change': ('Plan changed', 'Your {company} plan has changed', """
Hi {name},

Your cloud security plan with {company} is now {plan} at {amount}.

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
