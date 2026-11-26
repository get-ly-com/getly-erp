D = {
'invoice_sent': ('Invoice sent', 'Invoice {invoice_no} from {company}', """
Hello {name},

Invoice {invoice_no} for {total} is attached. It covers the single sign-on, MFA and access work set out on the invoice, and is due on {due_date}.

You can pay online with the link below. If a line does not match what we agreed, reply and we will look at it.

Thank you for choosing {company}."""),
'receipt': ('Payment receipt', 'Payment received for invoice {invoice_no}', """
Hello {name},

Thank you. We received {amount} on {date} for invoice {invoice_no}. Your balance with us is now {balance}.

Please keep this email with your identity project records.

{company}"""),
'reminder_1': ('Payment reminder (friendly)', 'Reminder: invoice {invoice_no} is due', """
Hello {name},

Just a reminder that invoice {invoice_no} for {total}, for your identity and access work, is due on {due_date}.

If it is already paid, thank you and please ignore this. If finance needs a PO number added, reply and we will reissue it.

{company}"""),
'reminder_2': ('Payment reminder (overdue)', 'Invoice {invoice_no} is overdue', """
Hello {name},

Invoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.

Please pay today with the link on the invoice. If it is held up because a sign-off on the rollout is still pending, or something on it looks wrong, reply and tell us.

{company}"""),
'reminder_final': ('Final notice', 'Final notice: invoice {invoice_no}', """
Hello {name},

We have still not received payment for invoice {invoice_no} ({total}).

Unless it is paid within 7 days, we will pause further work on your identity setup and may pass the debt to collection. We would much rather settle this with you, so please pay or reply today.

{company}"""),
'common': ('Saved replies', [
    "Thanks, I am checking the sign-in logs on our side now.",
    "Could you send the user's name and the app they are trying to reach, so I can find it?",
    "Sorry for the lockout. Here is what we will do next: ...",
    "Good to hear they can sign in again. Is anyone else having trouble?",
]),
'trade_faq': ('Answers to common questions', [
    "Which identity platforms do you work with? [your supported platforms, for example Microsoft Entra ID, Okta or Google].",
    "Will staff find the change hard? We roll out single sign-on and MFA in stages, with short guides, and most people find signing in easier afterwards.",
    "What does it cost? [your pricing]. Licences for the identity platform itself may be extra.",
    "Can you connect our older apps? Many can be. We check each app during the review and tell you which ones can join single sign-on.",
    "How long does a rollout take? Typically [your typical timeline].",
]),
'auto_reply': ('Out-of-hours reply', "Thanks for contacting {company}. We are closed right now and will reply when we open at {open_time}."),
'incident': ('Incident update', "{company}: we are working on a sign-in problem affecting {service}. Next update by {time}."),
'pack_message': ('Ticket resolved', "{company}: access ticket {ref} is sorted. Reply here if the user still cannot get in."),
'renewal_due': ('Renewal coming up', 'Your identity support renews on {renewal_date}', """
Hello {name},

Your identity and access support agreement with {company} renews on {renewal_date}.

If you have added new apps, taken on more staff or changed your identity platform, reply before then and we will check the agreement still fits.

{company}"""),
'birthday': ('Birthday greeting', 'Happy birthday from {company}', """
Hello {name},

Happy birthday from everyone at {company}. We hope the day brings no password resets.

{company}"""),
'review_ask': ('Ask for a review', 'How did the rollout go?', """
Hello {name},

Now your team is signing in through single sign-on, would you share a few words about working with {company}?

Other IT leads weighing up an identity project read these reviews, and an honest one from you helps a small firm like ours a lot.

Thank you."""),
'send_access_recertification': ('Send: access recertification', 'Access review results for {f:application}', """
Hello {name},

Here are the results of the access review for {f:application}:

Application: {f:application}
Campaign: {f:campaign}
Due date: {f:due_date}
Accounts reviewed: {f:accounts_reviewed}
Accounts revoked: {f:accounts_revoked}

The revoked accounts no longer have access. If a manager kept or removed someone by mistake, reply and we will correct it.

{company}"""),
'send_access_requests': ('Send: access requests', 'Access request for {f:user}', """
Hello {name},

Here is where the access request stands:

User: {f:user}
System: {f:system}
Role: {f:role}
Days requested: {f:days_requested}
Approved: {f:approved}

If the role or the number of days is wrong, reply before the access starts and we will change it.

{company}"""),
'send_biometric_and_identity_data_consents': ('Send: biometric and identity data consents', 'Identity data consent record for {f:subject_name}', """
Hello {name},

Here is the consent record we hold for biometric and identity data:

User: {f:subject_name}
Consent type: {f:consent_type}
Date given: {f:given_on}
Status: {f:status}
Records covered: {f:records_covered}
Captured by: {f:captured_by}
Renew by: {f:renew_by}

Please check it against your own records. If anything differs, reply and we will update it.

{company}"""),
'send_iam_service_contracts': ('Send: IAM service contracts', 'Your identity service contract: {f:contract}', """
Hello {name},

Here is a summary of the identity service contract on our file:

Client or vendor: {f:party}
Contract: {f:contract}
Annual value: {f:annual_value}
Start date: {f:starts_on}
End date: {f:ends_on}
Termination notice: {f:termination_notice}
Signed copy held: {f:signed_copy}
Key terms: {f:key_terms}

If any of this does not match your copy, reply and we will check it with you.

{company}"""),
'send_joiner_mover_leaver': ('Send: joiner, mover, leaver', 'Access change for {f:person}', """
Hello {name},

Here is the record of the access change we made:

Person: {f:person}
Event: {f:event}
Event date: {f:event_date}
Accounts changed: {f:accounts_changed}
Completed on time: {f:completed_on_time}

If an app was missed or the date was wrong, reply and we will sort it straight away.

{company}"""),
'send_mfa_enrolment': ('Send: MFA enrolment', 'MFA enrolment for {f:department}', """
Hello {name},

Here is the latest multi-factor sign-in enrolment for your team:

Department: {f:department}
Method: {f:method}
Users: {f:users}
Users enrolled: {f:users_enrolled}

Anyone not yet enrolled will be asked to set up MFA at their next sign-in. Reply if you want us to chase them directly.

{company}"""),
'send_orphaned_account_cleanups': ('Send: orphaned account cleanups', 'Orphaned accounts found on {f:system}', """
Hello {name},

We reviewed {f:system} for accounts with no current owner:

System: {f:system}
Type: {f:account_type}
Review date: {f:review_date}
Orphaned accounts: {f:orphaned_accounts}
Disabled: {f:disabled}

If any disabled account is still needed, for example a service account, reply and we will look at it with you.

{company}"""),
'thank_you': ('Thank you after a project', 'Thank you from {company}', """
Hello {name},

Thank you for trusting us with your sign-in and access setup. We hope the rollout went the way you expected.

If any user or app is still giving trouble, reply any time and we will pick it up.

{company}"""),
'trade_welcome': ('Welcome, in your words', 'One login for staff, and no old accounts left open', """
Hello {name},

We work with IT leads at companies running dozens of cloud apps. We set up single sign-on and multi-factor sign-in, and make sure leavers lose access the day they go.

What you get with us:
- Single sign-on: one secure login for the apps each person needs.
- MFA everywhere: phishing-resistant sign-in turned on across your apps.
- Joiners and leavers handled: access by role on day one, removed on the last day.
- Admin rights controlled: privileged access kept small, time-limited and logged.
- Regular access reviews: managers confirm who keeps access, on a schedule.

Reply any time with a question.

{company}"""),
'welcome': ('Welcome new client', 'Welcome to {company}', """
Hello {name},

Welcome to {company}. Your account with us is set up.

Next we will send your onboarding plan, starting with a review of your apps and current sign-in setup, along with your support contact and our status page.

Reply if there is an app or group of users you want us to look at first.

{company}"""),
'win_back': ('Win back a lapsed client', 'Checking in on your access setup', """
Hello {name},

It has been a while since we last worked on your sign-in and access setup at {company}.

New apps, new staff and leavers add up quickly. If you would like a fresh look at who has access to what, reply and we will arrange a time to talk.

{company}"""),
'thank_you_sms': ('Thank-you text', "Thanks for working with {company}, {name}. Reply here if any sign-in or access issue comes up."),
'first_touch': ('First touch to a lead', 'Sign-in and access at {lead_company}', """
Hello {name},

I noticed {reason}. {company} helps companies like yours put staff on one secure login, turn on MFA and close leavers' accounts on their last day.

Would a short call this week be useful to see where you stand?"""),
'follow_up': ('Lead follow-up', 'Following up on single sign-on', """
Hello {name},

Just following up on my last note about single sign-on and access reviews.

If now is not the right time, reply and I will check back later."""),
'arrived': ('Consultant arrived', "{company}: {technician} has arrived on site for your identity work."),
'done': ('Work done, rate us', "{company}: today's access work is done. Thank you, {name}. How did we do? {link}"),
'on_way': ('Consultant on the way', "{company}: {technician} is on the way and should arrive around {eta}."),
'newsletter': ('Monthly newsletter', 'Identity and access notes from {company}', """
Hello {name},

Here is what is new at {company} this month: {news}.

If any of it raises a question about your own sign-in setup, just reply.

{company}"""),
'offer': ('Seasonal offer', '{offer_title} at {company}', """
Hello {name},

{offer_text}

This runs until {end_date}. Reply if you would like to talk it through.

{company}"""),
'offer_sms': ('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
'quote_follow': ('Quote follow-up', 'Any questions about quote {quote_no}?', """
Hello {name},

I wanted to check whether you had any questions about quote {quote_no} for your identity work.

If the list of apps or the rollout stages needs changing, tell me and I will adjust the quote."""),
'quote_sent': ('Quote sent', 'Your identity and access quote from {company}', """
Hello {name},

Thank you for asking. Quote {quote_no} for {total} is attached. It sets out the apps, users and rollout stages we discussed, and is valid until {valid_until}.

Reply or click accept to go ahead, and we will book the first review.

{company}"""),
'confirmed': ('Session confirmed', 'Your session is booked for {date}', """
Hello {name},

Your session with us is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.

If you can, have an admin with rights to your identity platform join."""),
'no_show': ('Missed session', 'We missed you today', """
Hello {name},

We had a session booked with you at {time} today but could not connect.

Would you like to book another time? Reply and we will find one that suits."""),
'recall': ('Time to book again', 'Time for your next {service}', """
Dear {name},

It is time for your next {service}. Regular reviews catch leavers' accounts and admin rights that have crept back.

Book a time that suits you here: {link}

{company}"""),
'reminder': ('Session reminder email', 'Reminder: {service} on {date}', """
Dear {name},

This is a reminder of your {service} on {date} at {time}.

If you need to change or cancel, please reply to this email.

{company}"""),
'reminder_24h': ('Reminder 24 hours before', "{company}: reminder of your access session tomorrow at {time}. Reply C to confirm or R to rearrange."),
'reminder_2h': ('Reminder 2 hours before', "Speak to you at {time} today. {company}"),
'cancel': ('Cancellation confirmed', 'Your {plan} plan has been cancelled', """
Hello {name},

Your {plan} plan ends on {end_date}. Before then, make sure your own team has admin access to your identity platform.

If you have a moment, reply and tell us why you are leaving."""),
'failed': ('Payment failed', 'We could not take your payment', """
Hello {name},

Your payment for the {plan} plan did not go through. Please update your card here: {link}

Reply if you need a hand."""),
'plan_change': ('Plan changed', 'Your {company} plan has changed', """
Hi {name},

Your identity support plan with {company} is now {plan} at {amount}.

Thank you for staying with us. Reply if the users or apps covered need checking."""),
'renewal': ('Renewal notice', 'Your plan renews on {renewal_date}', """
Hello {name},

Your {plan} plan renews on {renewal_date} for {amount}. You do not need to do anything.

If your user count or apps have changed, reply before then."""),
'trial_ending': ('Trial ending', 'Your trial ends on {end_date}', """
Hi {name},

Your trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}, and you do not need to do anything to keep it.

If you would rather not continue, you can cancel before then."""),
}
