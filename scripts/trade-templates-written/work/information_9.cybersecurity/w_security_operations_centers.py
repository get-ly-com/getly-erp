D = {
'invoice_sent': ('Invoice sent', 'Invoice {invoice_no} from {company}', """
Hello {name},

Invoice {invoice_no} for {total} is attached. It covers the security monitoring and response service shown on the invoice, and is due on {due_date}.

You can pay online with the link below. If the data sources or devices billed do not match what we monitor for you, reply and we will check.

Thank you for choosing {company}."""),
'receipt': ('Payment receipt', 'Payment received, thank you', """
Hello {name},

We received {amount} on {date} for invoice {invoice_no}. Your balance with us is now {balance}.

Monitoring carries on as normal. Thank you.

{company}"""),
'reminder_1': ('Payment reminder (friendly)', 'Reminder: invoice {invoice_no} is due', """
Hello {name},

A quick reminder that invoice {invoice_no} for {total}, for your SOC monitoring service, is due on {due_date}.

If you have already paid, thank you and please ignore this. If your accounts team needs anything added to the invoice, just reply.

{company}"""),
'reminder_2': ('Payment reminder (overdue)', 'Invoice {invoice_no} is now overdue', """
Hello {name},

Invoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.

Please pay today using the link on the invoice. If there is a query about the service or the devices counted, reply and we will work through it with you.

{company}"""),
'reminder_final': ('Final notice', 'Final notice: invoice {invoice_no}', """
Hello {name},

We have still not received payment for invoice {invoice_no} ({total}).

Unless it is paid within 7 days, we will pause further work and may pass the debt to collection. Please pay or reply today so we can settle it together.

{company}"""),
'common': ('Saved replies', [
    "Thanks, an analyst is looking into this now.",
    "Could you send the alert or ticket number so I can pull up the details?",
    "Sorry for the worry. Here is what our analysts will do next: ...",
    "Glad that one turned out to be harmless. Anything else you want us to look at?",
]),
'trade_faq': ('Answers to common questions', [
    "What does a managed SOC cost? A monthly fee based on your size and data sources. [your pricing]",
    "How quickly do you respond? [your response times by severity].",
    "Do we need to buy new tools? Not always. We work with many of the tools you already have.",
    "Who do you contact during an incident? Your named contacts, by phone and email, following the playbook we agree with you.",
    "How long is the contract? [your contract terms].",
]),
'auto_reply': ('Out-of-hours reply', "Thanks for messaging {company}. The office is closed and we will reply to this message when we open at {open_time}."),
'incident': ('Incident update', "{company}: our analysts are handling a security incident affecting {service}. Next update by {time}."),
'pack_message': ('Ticket resolved', "{company}: alert ticket {ref} is closed. Reply if you see the same activity again."),
'renewal_due': ('Renewal coming up', 'Your SOC service renews on {renewal_date}', """
Hello {name},

Your security monitoring agreement with {company} renews on {renewal_date}.

If you have added offices, cloud accounts or new systems we should be watching, reply before then and we will check they are covered.

{company}"""),
'birthday': ('Birthday greeting', 'Happy birthday from {company}', """
Hello {name},

Happy birthday from the whole team at {company}. We hope it is a quiet day on every front.

{company}"""),
'review_ask': ('Ask for a review', 'How is the monitoring working for you?', """
Hello {name},

Would you take a minute to say how working with {company} has been?

Companies without their own security team often read reviews before choosing who watches their systems. A few honest words from you help a small SOC like ours a lot.

Thank you."""),
'send_evidence_preservation': ('Send: evidence preservation', 'Evidence preserved for case {f:case_ref}', """
Hello {name},

We have preserved evidence for this case:

Case reference: {f:case_ref}
Source: {f:source}
Preserved on: {f:preserved_on}
Artefacts: {f:artefacts}
Hash recorded: {f:hash_recorded}

Please keep this email with the case file. If anything listed looks wrong, reply and we will check it.

{company}"""),
'send_playbook_runs': ('Send: playbook runs', 'Playbook run: {f:playbook}', """
Hello {name},

Here is a record of a response playbook we ran for you:

Playbook: {f:playbook}
Run date: {f:run_date}
Steps automated: {f:steps_automated}
Manual steps: {f:manual_steps}

If any step should work differently next time, reply and we will update the playbook with you.

{company}"""),
'send_sla_breach_log': ('Send: client SLA breaches', 'Service level missed on {f:breach_date}', """
Hello {name},

We missed an agreed service level, and here are the details:

Client: {f:client}
SLA: {f:sla}
Breach date: {f:breach_date}
Minutes late: {f:minutes_late}
Credit due: {f:credit_due}

We are sorry about this. Reply if you would like to go through what happened.

{company}"""),
'thank_you': ('Thank you after onboarding', 'Thank you from {company}', """
Hello {name},

Thank you for trusting our analysts to watch your systems. We hope getting set up went as you expected.

If an alert or report is unclear, reply any time.

{company}"""),
'trade_welcome': ('Welcome, in your words', 'Someone watching for attacks while you sleep', """
Hello {name},

We work with companies that have no security team of their own. Our analysts monitor your devices, cloud and email, investigate alerts and act fast when something is wrong.

What you get with us:
- Monitoring: analysts watch your systems [your coverage hours].
- Alerts investigated, not forwarded: we confirm what is real before we contact you.
- Action when it counts: devices isolated and accounts locked under agreed playbooks.
- Works with your tools: we connect to [your supported tools].
- Monthly reporting: what we saw, what we did and what to improve.

Reply any time with a question.

{company}"""),
'welcome': ('Welcome new client', 'Welcome to {company}', """
Hello {name},

Welcome to {company}. Your account is ready.

Next we will send your onboarding plan for connecting your log sources, your list of named contacts to confirm, and our status page.

Reply if there is a system you want monitored first.

{company}"""),
'win_back': ('Win back a lapsed client', 'Who is watching your alerts now?', """
Hello {name},

It has been a while since {company} monitored your systems.

If alerts are piling up again or you want a second look at your setup, reply and we can arrange a short call.

{company}"""),
'thank_you_sms': ('Thank-you text', "Thanks for choosing {company}, {name}. Reply here if any alert or report needs explaining."),
'first_touch': ('First touch to a lead', 'Security monitoring for {lead_company}', """
Hello {name},

I noticed {reason}. {company} monitors systems for companies without their own security team, and investigates alerts before they become incidents.

Would a short call this week be useful?"""),
'follow_up': ('Lead follow-up', 'Following up on security monitoring', """
Hello {name},

Just following up on my note about monitoring your systems.

If now is not a good time, reply and I will check back later."""),
'arrived': ('Engineer arrived', "{company}: {technician} has arrived to set up your monitoring."),
'done': ('Setup done, rate us', "{company}: the setup work is finished. Thank you, {name}. How did we do? {link}"),
'on_way': ('Engineer on the way', "{company}: {technician} is on the way and should arrive around {eta}."),
'newsletter': ('Monthly newsletter', 'This month from the {company} SOC', """
Hello {name},

Here is what is new at {company} this month: {news}.

If you want to know whether any of it affects your systems, reply and an analyst will check.

{company}"""),
'offer': ('Seasonal offer', '{offer_title} at {company}', """
Hello {name},

{offer_text}

This is available until {end_date}. Reply with any questions.

{company}"""),
'offer_sms': ('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
'quote_follow': ('Quote follow-up', 'Questions about quote {quote_no}?', """
Hello {name},

I wanted to check whether you had questions about quote {quote_no} for security monitoring.

If the data sources or coverage need to change, tell me and I will update it."""),
'quote_sent': ('Quote sent', 'Your SOC monitoring quote from {company}', """
Hello {name},

Thank you for asking. Quote {quote_no} for {total} is attached. It lists the systems and data sources we would monitor, and is valid until {valid_until}.

Reply or click accept to go ahead, and we will start onboarding.

{company}"""),
'confirmed': ('Call confirmed', 'Your call is booked for {date}', """
Hello {name},

Your call with us is booked for {date} at {time}. Add it to your calendar with the link below, and use the same link to change it.

Please bring a list of the systems you want monitored."""),
'no_show': ('Missed call', 'We missed you today', """
Hello {name},

We had a call booked with you for {time} today but could not reach you.

Would you like to book another time?"""),
'recall': ('Time to book again', 'Time for your next {service}', """
Dear {name},

It is time for your next {service}. It is a good moment to check our playbooks and named contacts are still right.

Book a time that suits you here: {link}

{company}"""),
'reminder': ('Meeting reminder email', 'Reminder: {service} on {date}', """
Dear {name},

This is a reminder of your {service} on {date} at {time}.

If you need to change or cancel, please reply to this email.

{company}"""),
'reminder_24h': ('Reminder 24 hours before', "{company}: reminder of your call with our SOC team tomorrow at {time}. Reply C to confirm or R to rearrange."),
'reminder_2h': ('Reminder 2 hours before', "Talk to you at {time} today. {company}"),
'cancel': ('Cancellation confirmed', 'Your {plan} plan has been cancelled', """
Hello {name},

Your {plan} plan ends on {end_date}, and monitoring stops then. Please make sure someone on your side will be watching alerts after that date.

If you have a moment, reply and tell us why you are leaving."""),
'failed': ('Payment failed', 'We could not take your payment', """
Hello {name},

Your payment for the {plan} plan did not go through. Please update your card here: {link}

Reply if you have any trouble."""),
'plan_change': ('Plan changed', 'Your {company} plan has changed', """
Hi {name},

Your monitoring plan with {company} is now {plan} at {amount}.

Thank you for staying with us."""),
'renewal': ('Renewal notice', 'Your plan renews on {renewal_date}', """
Hello {name},

Your {plan} plan renews on {renewal_date} for {amount}. No action is needed.

If the systems we monitor have changed, reply before then."""),
'trial_ending': ('Trial ending', 'Your trial ends on {end_date}', """
Hi {name},

Your trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}, and you do not need to do anything to keep monitoring running.

If you would rather not continue, you can cancel before then."""),
}
