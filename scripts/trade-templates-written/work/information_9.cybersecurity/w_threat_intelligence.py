D = {
'invoice_sent': ('Invoice sent', 'Invoice {invoice_no} from {company}', """
Hello {name},

Invoice {invoice_no} for {total} is attached, due on {due_date}. It covers the threat intelligence service for the period shown: alerts, briefings and monitoring of your brand and domains.

You can pay online with the link below. If the period or service on it looks wrong, reply and we will check.

{company}"""),
'receipt': ('Payment receipt', 'Payment received, thank you', """
Hello {name},

We received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.

Thank you. Your alerts and briefings carry on as normal.

{company}"""),
'reminder_1': ('Payment reminder (friendly)', 'Invoice {invoice_no} is due soon', """
Hello {name},

Just a reminder that invoice {invoice_no} for {total} is due on {due_date}.

If your finance team has already paid it, thank you, and please ignore this.

{company}"""),
'reminder_2': ('Payment reminder (overdue)', 'Overdue: invoice {invoice_no}', """
Hello {name},

Invoice {invoice_no} for {total} was due on {due_date}. It is now {days_overdue} days overdue.

Please pay today, or reply if something on the invoice needs correcting and we will sort it.

{company}"""),
'reminder_final': ('Final notice', 'Final notice: invoice {invoice_no}', """
Hello {name},

Invoice {invoice_no} ({total}) remains unpaid.

Unless it is paid within 7 days we will pause further work, including alerts and briefings, and may pass the debt to collection. Please pay or reply today.

{company}"""),
'common': ('Saved replies', [
    "Thanks, I am looking into that indicator now and will come back to you.",
    "Could you send the alert reference so I can find it?",
    "Good question. I will check our sources and confirm in the next briefing, or sooner if it is urgent.",
    "Thanks for letting us know that was a false lead. I have noted it so we tune future alerts.",
]),
'trade_faq': ('Answers to common questions', [
    "Where does your intelligence come from? [your sources described in general terms].",
    "What does it cost? [your pricing].",
    "Can you take down fake domains? We can file takedown requests and support you. The outcome depends on the registrar and host.",
    "Is this useful for a smaller company? Yes. We focus on the few items that need action.",
    "How often do we hear from you? Urgent alerts as they happen, plus [your reporting cycle] briefings.",
]),
'auto_reply': ('Out-of-hours reply', "Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."),
'incident': ('Service update', "{company}: we are fixing an issue affecting {service}. Next update by {time}."),
'pack_message': ('Alert closed', "{company}: alert {ref} is closed. Reply if you see the same activity again."),
'renewal_due': ('Renewal coming up', 'Your intelligence service renews on {renewal_date}', """
Hello {name},

Your agreement with {company} renews on {renewal_date}.

If you have new brands, domains or executives you want watched, reply before then and we will add them to your requirements.

{company}"""),
'birthday': ('Birthday greeting', 'Happy birthday from {company}', """
Hello {name},

Happy birthday from all of us at {company}. We hope your inbox stays free of alerts today.

{company}"""),
'review_ask': ('Ask for a review', 'Have our alerts been useful?', """
Hello {name},

Would you write a short review of {company}? One line on whether our alerts and briefings helped your team act is plenty.

It helps other security teams choose a provider.

Thank you,
{company}"""),
'send_dark_web_mentions': ('Send: dark web mentions', 'Dark web mentions for week ending {f:week_ending}', """
Hello {name},

Here is this week's summary of mentions we found on dark web sources:

Client: {f:client}
Week ending: {f:week_ending}
Mentions: {f:mentions}
Credentials leaked: {f:credentials_leaked}

Where credentials are listed, we suggest resetting those passwords. Reply if you want the details for each account.

{company}"""),
'send_intel_reports_issued': ('Send: intel reports issued', 'New intelligence report: {f:report_title}', """
Hello {name},

We have issued a new intelligence report for you:

Client: {f:client}
Report title: {f:report_title}
Issued on: {f:issued_on}
Priority intel requirements: {f:priority_intel_requirements}

Reply if you want us to walk your team through the findings.

{company}"""),
'send_intel_requirements': ('Send: priority intelligence requirements', 'Your intelligence requirements on file', """
Hello {name},

Here is a requirement we have agreed with you, which shapes what we watch and report on:

Customer or team: {f:customer}
Requirement: {f:requirement}
Category: {f:category}
Date agreed: {f:agreed}
Reports delivered: {f:reports_delivered}
Review due: {f:review_due}

If your priorities have shifted, reply and we will update it before the review.

{company}"""),
'send_intel_sharing_and_tlp_records': ('Send: intel sharing and TLP records', 'Your intelligence sharing record', """
Hello {name},

Here is the sharing agreement we hold, including how shared information may be passed on under TLP:

Partner: {f:subject_name}
What for: {f:request_type}
Date signed: {f:signed_on}
Status: {f:status}
Forms signed: {f:forms_signed}
Channel: {f:channel}
Expires on: {f:expires_on}

If any detail is wrong, reply and we will correct the record.

{company}"""),
'thank_you': ('Thank you after setup', 'Thank you from {company}', """
Hello {name},

Thank you for choosing {company}. Your monitoring is running and your first briefing is on its way.

If an alert is unclear, reply and an analyst will explain what it means for you.

{company}"""),
'trade_welcome': ('Welcome, in your words', 'See the threats aimed at you before they land', """
Hello {name},

We work with security and IT leads who want to know what attackers are planning against their sector and brand. We watch for leaked logins, fake domains and campaigns, and tell you what to do.

What you get with us:
- Leaked credential alerts: staff email and password leaks found and flagged for reset.
- Lookalike domain watch: new domains imitating your brand spotted, with takedown steps advised.
- Sector threat summaries: campaigns targeting your industry, in plain language.
- Indicators for your tools: relevant threat data fed into your firewall or SIEM.
- Actions, not just data: each alert comes with a recommended next step.

Reply any time with a question.

{company}"""),
'welcome': ('Welcome new client', 'Welcome to {company}', """
Hello {name},

Welcome to {company}. Your account is ready.

Here is your onboarding plan, your analyst contact and our status page. First we will agree your intelligence requirements: the brands, domains and people you want watched.

{company}"""),
'win_back': ('Win back a lapsed client', 'Who is watching your brand now?', """
Hello {name},

It has been a while since we sent you an alert.

New lookalike domains and credential leaks appear all the time. If you would like us to look at what is out there about your company today, reply and we will set it up.

{company}"""),
'thank_you_sms': ('Thank-you text', "{company}: thanks, {name}. Your threat monitoring is live. Reply here with any questions."),
'first_touch': ('First touch to a lead', 'A quick idea for {lead_company}', """
Hello {name},

I noticed {reason}. {company} watches for leaked staff logins, fake domains and campaigns aimed at companies like yours, and tells you what to do about each one.

Would a short call this week be useful?

{company}"""),
'follow_up': ('Lead follow-up', 'Following up on threat intelligence', """
Hello {name},

I am following up on my note about threat monitoring for your brand. If now is not a good time, reply and I will check back later.

{company}"""),
'arrived': ('Analyst arrived', "{company}: {technician} has arrived for today's briefing session."),
'done': ('Session done, rate us', "{company}: today's briefing is done. Thank you, {name}. How did we do? {link}"),
'on_way': ('Analyst on the way', "{company}: {technician} is on the way for your briefing and should arrive around {eta}."),
'newsletter': ('Monthly newsletter', 'Threat notes from {company} this month', """
Hello {name},

Here is what is new at {company} this month: {news}.

If any campaign we mention looks like something you have seen, reply and we will check it for you.

{company}"""),
'offer': ('Seasonal offer', '{offer_title} at {company}', """
Hello {name},

{offer_text}

Available until {end_date}. Reply if you would like to add it to your service.

{company}"""),
'offer_sms': ('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
'quote_follow': ('Quote follow-up', 'Questions about quote {quote_no}?', """
Hello {name},

I wanted to check whether you had questions about quote {quote_no}.

We can change the brands, domains or reporting covered. Reply with what you need.

{company}"""),
'quote_sent': ('Quote sent', 'Your threat intelligence quote', """
Hello {name},

Thank you for asking. Quote {quote_no} for {total} is attached and is valid until {valid_until}.

It lists what we would monitor and how often you would hear from us. Reply or click accept to go ahead.

{company}"""),
'confirmed': ('Briefing confirmed', 'Your briefing is booked for {date}', """
Hello {name},

Your briefing with us is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.

{company}"""),
'no_show': ('Missed briefing', 'We did not catch you today', """
Hello {name},

We had a briefing booked with you for {time} today. Would you like to pick another time?

{company}"""),
'recall': ('Time to book again', 'Time to book your next {service}', """
Dear {name},

It is time to book your next {service}. Threats against your sector change, so a regular review keeps your requirements current.

Book a time that suits you here: {link}

{company}"""),
'reminder': ('Appointment reminder email', 'Reminder: {service} on {date}', """
Dear {name},

A reminder of your {service} on {date} at {time}.

If you need to change or cancel, please reply to this email.

{company}"""),
'reminder_24h': ('Reminder 24 hours before', "{company}: your threat briefing is tomorrow at {time}. Reply C to confirm or R to rearrange."),
'reminder_2h': ('Reminder 2 hours before', "{company}: your briefing is at {time} today. Speak soon."),
'cancel': ('Cancellation confirmed', 'Your plan has been cancelled', """
Hello {name},

Your {plan} plan ends on {end_date}. Alerts and briefings continue until then.

We are sorry to see you go. If you have a moment, reply and tell us why.

{company}"""),
'failed': ('Payment failed', 'We could not take your payment', """
Hello {name},

Your payment for {plan} did not go through. Please update your card here: {link}

{company}"""),
'plan_change': ('Plan changed', 'Your {company} plan has changed', """
Hi {name},

Your threat intelligence plan with {company} is now {plan} at {amount}.

Thank you for staying with us.

{company}"""),
'renewal': ('Renewal notice', 'Your plan renews on {renewal_date}', """
Hello {name},

Your {plan} plan renews on {renewal_date} for {amount}. You do not need to do anything.

{company}"""),
'trial_ending': ('Trial ending', 'Your trial ends on {end_date}', """
Hi {name},

Your trial of {plan} with {company} ends on {end_date}. After that it continues at {amount}, with nothing for you to do.

If you would rather stop, you can cancel before then.

{company}"""),
}
