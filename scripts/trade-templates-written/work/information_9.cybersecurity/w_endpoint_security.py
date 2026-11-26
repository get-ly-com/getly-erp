D = {
'invoice_sent': ('Invoice sent', 'Invoice {invoice_no} from {company}', """
Hello {name},

Please find invoice {invoice_no} for {total}, due on {due_date}. It covers the device protection and support on your account for the period shown.

You can pay online with the link below. If the device count looks wrong, reply and we will check it against the console.

Thank you for choosing {company}."""),
'receipt': ('Payment receipt', 'Thank you, payment received', """
Hello {name},

We received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.

Thank you. Your devices stay covered as normal.

{company}"""),
'reminder_1': ('Payment reminder (friendly)', 'Reminder: invoice {invoice_no} is due', """
Hello {name},

A quick reminder that invoice {invoice_no} for {total}, for your endpoint protection, is due on {due_date}.

If you have already paid, thank you and please ignore this. If your accounts team needs anything from us to approve it, just reply.

{company}"""),
'reminder_2': ('Payment reminder (overdue)', 'Invoice {invoice_no} is now overdue', """
Hello {name},

Invoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.

Please pay today, or reply if there is a problem with the invoice, such as devices billed that you have since retired.

{company}"""),
'reminder_final': ('Final notice', 'Final notice: invoice {invoice_no}', """
Hello {name},

We have not received payment for invoice {invoice_no} ({total}), despite our earlier reminders.

Unless it is paid within 7 days we will pause further work on your devices and may pass the debt to collection. Please pay or reply today so we can settle it between us.

{company}"""),
'common': ('Saved replies', [
    "Thanks, I am looking at this device in our console now.",
    "Could you send the device name or ticket number so I can check?",
    "Sorry for the trouble. Here is what we will do: ...",
    "Glad the laptop is working again. Anything else?",
]),
'trade_faq': ('Answers to common questions', [
    "What does it cost per device? [your per-device pricing].",
    "Will it slow our laptops down? The agents are lightweight, and we tune them if staff notice any slowdown.",
    "Do you need to visit our office? No, we roll out remotely. Site visits are available in [your service area].",
    "What happens if a device is infected? We isolate it and contact you within [your response times], then help clean and restore it.",
    "Is there a minimum contract? [your contract terms].",
]),
'auto_reply': ('Out-of-hours reply', "Thanks for messaging {company}. We are closed now and will reply when we open at {open_time}."),
'incident': ('Incident update', "{company}: we are dealing with an issue affecting {service} on your devices. Next update by {time}."),
'pack_message': ('Ticket resolved', "{company}: device ticket {ref} is resolved. Reply if the problem comes back."),
'renewal_due': ('Renewal coming up', 'Your device protection renews on {renewal_date}', """
Hello {name},

Your endpoint protection agreement with {company} renews on {renewal_date}.

If your team has grown or shrunk, or you have added Macs or phones, reply before then so the device count is right.

{company}"""),
'birthday': ('Birthday greeting', 'Happy birthday from {company}', """
Hello {name},

Everyone at {company} wishes you a happy birthday. We hope your day is free of pop-ups and password prompts.

{company}"""),
'review_ask': ('Ask for a review', 'How has your device protection been?', """
Hello {name},

Would you take a minute to write a short review of {company}? A line on how the rollout went, or how we handled an alert, is enough.

It helps other businesses choose who protects their laptops.

Thank you,
{company}"""),
'send_edr_agent_coverage': ('Send: EDR agent coverage', 'Your EDR agent coverage from {company}', """
Hello {name},

Here is the latest coverage check for the protection agent on your devices:

Site: {f:site}
Check date: {f:check_date}
Endpoints: {f:endpoints}
Agents installed: {f:agents_installed}
Agents outdated: {f:agents_outdated}

Devices without a current agent are not protected. Reply if any of these numbers look wrong.

{company}"""),
'send_lost_or_stolen_devices': ('Send: lost or stolen devices', 'Lost or stolen device record from {company}', """
Hello {name},

Here is the record of the lost or stolen device we have on file:

Device tag: {f:device_tag}
Status: {f:status}
Reported on: {f:reported_on}
Devices: {f:devices}
Remote wiped: {f:remote_wiped}

If any of this is wrong, or the device turns up, reply to this email and we will update it.

{company}"""),
'send_patch_status_reviews': ('Send: endpoint patch status', 'Your endpoint patch status from {company}', """
Hello {name},

Here is the latest patch review for your devices:

Device group: {f:device_group}
OS: {f:os}
Review date: {f:review_date}
Missing patches: {f:missing_patches}
SLA met: {f:sla_met}

If anything here does not look right, reply and we will check it.

{company}"""),
'send_usb_and_device_control': ('Send: USB and device control', 'USB and device control report from {company}', """
Hello {name},

Here is the USB and device control summary for this machine:

Host name: {f:host_name}
Device class: {f:device_class}
Week ending: {f:week_ending}
Blocked attempts: {f:blocked_attempts}
Exceptions granted: {f:exceptions_granted}

If a blocked device should be allowed, reply and tell us who needs it and why.

{company}"""),
'thank_you': ('Thank you after a rollout', 'Thank you from {company}', """
Hello {name},

Thank you for choosing us to protect your team's devices. We hope the rollout went as you expected.

If a laptop is acting up or staff have questions, reply any time.

{company}"""),
'trade_welcome': ('Welcome, in your words', 'Stop ransomware at the device, before it spreads', """
Hello {name},

We protect businesses whose staff work on laptops at home, in the office and on the road. Every device is protected, kept patched and watched, and we act when something suspicious runs.

What you get with us:
- Detection and response: spots and stops suspicious behaviour, not just known viruses.
- Analysts on the alerts: our team reviews alerts and isolates infected devices when needed.
- Patching kept current: system and app updates applied on a schedule.
- Encryption and remote wipe: disks encrypted, with remote lock and wipe for lost devices.
- One service across [your supported platforms].

Reply any time with a question.

{company}"""),
'welcome': ('Welcome new client', 'Welcome to {company}', """
Hello {name},

Welcome to {company}. Your account is ready.

Your onboarding plan is attached. It sets out how we install the agent on each device. You will also find your support contact and our status page.

Reply if you have questions before we start.

{company}"""),
'win_back': ('Win back a lapsed client', 'Are your laptops still protected?', """
Hello {name},

It has been a while since we looked after your devices.

New starters, replacement laptops and phones used for work can all end up without protection. If you would like us to check what is covered today, reply and we will arrange it.

{company}"""),
'thank_you_sms': ('Thank-you text', "{company}: thanks, {name}. Your devices are set up and protected. Reply here if you need anything."),
'first_touch': ('First touch to a lead', 'A quick idea for {lead_company}', """
Hello {name},

I noticed {reason}. {company} protects staff laptops and phones, keeps them patched and responds when something suspicious runs.

Would a short call this week be useful?

{company}"""),
'follow_up': ('Lead follow-up', 'Following up on device protection', """
Hello {name},

Just following up on my last note about protecting your team's devices. If now is not the right time, reply and I will check back later.

{company}"""),
'arrived': ('Engineer arrived', "{company}: {technician} has arrived to work on your devices."),
'done': ('Job done, rate us', "{company}: the device work is done. Thank you, {name}. How did we do? {link}"),
'on_way': ('Engineer on the way', "{company}: {technician} is on the way and should arrive around {eta}."),
'newsletter': ('Monthly newsletter', 'Device security news from {company}', """
Hello {name},

Here is what is new at {company} this month: {news}.

We also flag any urgent system updates your devices should have.

{company}"""),
'offer': ('Seasonal offer', '{offer_title} at {company}', """
Hello {name},

{offer_text}

The offer ends on {end_date}. Reply if you would like it for your devices.

{company}"""),
'offer_sms': ('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
'quote_follow': ('Quote follow-up', 'Any questions about your quote?', """
Hello {name},

I wanted to check whether you had any questions about quote {quote_no}.

We can adjust the number of devices or the platforms covered. Reply with what you need.

{company}"""),
'quote_sent': ('Quote sent', 'Your device protection quote from {company}', """
Hello {name},

Thank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}.

It lists the devices and platforms included. Reply or click accept to go ahead.

{company}"""),
'confirmed': ('Booking confirmed', 'Your device session is booked for {date}', """
Hello {name},

Your session with us is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.

Please make sure the devices are switched on and connected.

{company}"""),
'no_show': ('Missed booking', 'We missed you today', """
Hello {name},

We had you booked for {time} today but could not get started.

Would you like to book another time? Reply and we will set one up.

{company}"""),
'recall': ('Time to book again', 'Time to book your next {service}', """
Dear {name},

It is time to book your next {service}. A regular check finds devices that have dropped out of protection or missed updates.

Book a time that suits you here: {link}

{company}"""),
'reminder': ('Appointment reminder email', 'Reminder: {service} on {date}', """
Dear {name},

This is a reminder of your {service} on {date} at {time}.

Please have the devices switched on and connected. If you need to change or cancel, reply to this email.

{company}"""),
'reminder_24h': ('Reminder 24 hours before', "{company}: your device session is tomorrow at {time}. Reply C to confirm or R to rearrange."),
'reminder_2h': ('Reminder 2 hours before', "{company}: see you at {time} today. Please have the devices on and connected."),
'cancel': ('Cancellation confirmed', 'Your plan has been cancelled', """
Hello {name},

Your {plan} plan ends on {end_date}. Your devices stay protected until then.

We are sorry to see you go. If you have a moment, reply and tell us why.

{company}"""),
'failed': ('Payment failed', 'We could not take your payment', """
Hello {name},

Your payment for {plan} did not go through. Please update your card here: {link}

{company}"""),
'plan_change': ('Plan changed', 'Your {company} plan has changed', """
Hi {name},

Your device protection plan with {company} is now {plan} at {amount}.

Thank you for staying with us.

{company}"""),
'renewal': ('Renewal notice', 'Your plan renews on {renewal_date}', """
Hello {name},

Your {plan} plan renews on {renewal_date} for {amount}. No action is needed, and your devices stay protected.

{company}"""),
'trial_ending': ('Trial ending', 'Your trial ends on {end_date}', """
Hi {name},

Your trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}, and you do not need to do anything to keep it.

If you would rather not continue, you can cancel before then.

{company}"""),
}
