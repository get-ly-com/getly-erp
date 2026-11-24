select 'charitable_organizations' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('nonprofit_24.charities_foundations.charitable_organizations')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
 {
  "key": "invoice_sent",
  "body": {
   "body": "Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.",
   "subject": "Invoice {invoice_no} from {company}"
  },
  "kind": "email",
  "title": "Invoice sent",
  "module_key": "accounting"
 },
 {
  "key": "receipt",
  "body": {
   "body": "Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.",
   "subject": "Thank you, payment received"
  },
  "kind": "email",
  "title": "Payment receipt",
  "module_key": "accounting"
 },
 {
  "key": "reminder_1",
  "body": {
   "body": "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.",
   "subject": "Reminder: invoice {invoice_no} is due"
  },
  "kind": "email",
  "title": "Payment reminder (friendly)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_2",
  "body": {
   "body": "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.",
   "subject": "Invoice {invoice_no} is now overdue"
  },
  "kind": "email",
  "title": "Payment reminder (overdue)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_final",
  "body": {
   "body": "Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.",
   "subject": "Final notice: invoice {invoice_no}"
  },
  "kind": "email",
  "title": "Final notice",
  "module_key": "accounting"
 },
 {
  "key": "common",
  "body": {
   "replies": [
    "Thanks, I am looking into this now.",
    "Could you send your donation number so I can check?",
    "Sorry for the trouble. Here is what we will do: ...",
    "Glad that is sorted. Anything else?"
   ]
  },
  "kind": "canned",
  "title": "Saved replies",
  "module_key": "chat"
 },
 {
  "key": "trade_faq",
  "body": {
   "replies": [
    "How much should I give? Any amount helps. Most people choose what they would not miss each month. You set it, and you can change it later.",
    "Can I stop at any time? Yes. Reply to any of our emails or use the link in your receipt. There is no notice period.",
    "How much of my gift reaches the work? We publish our accounts at [your link]. Ask us and we will tell you how [your charity] spends each donation.",
    "Can you claim tax relief on my gift? Depending on where you live, [your tax relief scheme] may apply. We will explain what you need to do when you set up your gift.",
    "Will you share my details? No. We use your details only to manage your gift and send updates you agreed to."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "auto_reply",
  "body": {
   "body": "Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."
  },
  "kind": "sms",
  "title": "Out-of-hours reply",
  "module_key": "chat"
 },
 {
  "key": "renewal_due",
  "body": {
   "body": "Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.",
   "subject": "Your agreement renews on {renewal_date}"
  },
  "kind": "email",
  "title": "Renewal coming up",
  "module_key": "contracts"
 },
 {
  "key": "birthday",
  "body": {
   "body": "Hello {name},\n\nEveryone at {company} wishes you a happy birthday.",
   "subject": "Happy birthday from {company}"
  },
  "kind": "email",
  "title": "Birthday greeting",
  "module_key": "crm"
 },
 {
  "key": "review_ask",
  "body": {
   "body": "Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot.",
   "subject": "How did we do?"
  },
  "kind": "email",
  "title": "Ask for a review",
  "module_key": "crm"
 },
 {
  "key": "send_aid_distributions",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your aid distributions with us:\n\nItem: {f:item}\nLocation: {f:location}\nDistribution date: {f:distribution_date}\nQuantity: {f:quantity}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your aid distributions details from {company}"
  },
  "kind": "email",
  "title": "Send: aid distributions",
  "module_key": "crm"
 },
 {
  "key": "send_donation_receipts",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your donation receipts with us:\n\nMethod: {f:method}\nCampaign: {f:campaign}\nDonation date: {f:donation_date}\nAmount: {f:amount}\nGift Aid eligible: {f:gift_aid_eligible}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your donation receipts details from {company}"
  },
  "kind": "email",
  "title": "Send: donation receipts",
  "module_key": "crm"
 },
 {
  "key": "send_donor_data_consents",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your donor data and marketing consent with us:\n\nSupporter: {f:supporter}\nChannel: {f:channel}\nSource (street fundraising, event, online form, legacy enqui: {f:source}\nConsented on: {f:consented_on}\nFundraising Preference Service suppression: {f:fps_suppressed}\nSupporters: {f:supporters}\nWithdrawn on: {f:withdrawn_on}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your donor data and marketing consent details from {company}"
  },
  "kind": "email",
  "title": "Send: donor data and marketing consent",
  "module_key": "crm"
 },
 {
  "key": "send_gift_aid_declarations",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your gift aid declarations with us:\n\nDonor name: {f:donor_name}\nDeclared on: {f:declared_on}\nClaimable amount: {f:claimable_amount}\nTaxpayer confirmed: {f:taxpayer_confirmed}\nClaimed: {f:claimed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your gift aid declarations details from {company}"
  },
  "kind": "email",
  "title": "Send: gift aid declarations",
  "module_key": "crm"
 },
 {
  "key": "send_grant_agreements",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your grant agreements with us:\n\nFunder (trust, lottery, local authority): {f:funder}\nGrant type: {f:grant_type}\nGrant value: {f:grant_value}\nNext report due: {f:reporting_due}\nConditions and outcomes: {f:conditions}\nGrant ends: {f:ends_on}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your grant agreements details from {company}"
  },
  "kind": "email",
  "title": "Send: grant agreements",
  "module_key": "crm"
 },
 {
  "key": "send_safeguarding_concerns",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your safeguarding concerns with us:\n\nConcern type: {f:concern_type}\nRaised on: {f:raised_on}\nPeople involved: {f:people_involved}\nReferred to authorities: {f:referred}\nReported to regulator: {f:serious_incident_reported}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your safeguarding concerns details from {company}"
  },
  "kind": "email",
  "title": "Send: safeguarding concerns",
  "module_key": "crm"
 },
 {
  "key": "thank_you",
  "body": {
   "body": "Hello {name},\n\nThank you for your donation. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Donation",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor people who want their giving to add up. Start with any amount, pause whenever you need to.\n\nWhat you get with us:\n- You see what your money did: Every [quarter] you get a short update from [your project]: what was done, where, and what is next.\n- You stay in control: Change your amount, skip a month or stop by replying to one email.\n- Steady gifts let us plan: Regular income lets [your charity] commit to [your programme] months ahead instead of chasing one-off appeals.\n- Fewer appeals in your inbox: Monthly donors get updates, not repeated asks for more.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Help [your cause] every month without thinking about it"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Dear {name},\n\nThank you for supporting {company}. Here is what your gift makes possible, and how to change how you hear from us.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Donor",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last donation. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Donor",
  "module_key": "crm"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: thanks to supporters like you, {impact} this month."
  },
  "kind": "sms",
  "title": "Impact update",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thank you {name} for your gift to {company}. It makes a real difference."
  },
  "kind": "sms",
  "title": "Donation thank you",
  "module_key": "crm"
 },
 {
  "key": "first_touch",
  "body": {
   "body": "Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?",
   "subject": "A quick idea for {lead_company}"
  },
  "kind": "email",
  "title": "First touch to a lead",
  "module_key": "discovery"
 },
 {
  "key": "follow_up",
  "body": {
   "body": "Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.",
   "subject": "Following up"
  },
  "kind": "email",
  "title": "Lead follow-up",
  "module_key": "discovery"
 },
 {
  "key": "newsletter",
  "body": {
   "body": "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon.",
   "subject": "News from {company} this month"
  },
  "kind": "email",
  "title": "Monthly newsletter",
  "module_key": "marketing"
 },
 {
  "key": "offer",
  "body": {
   "body": "Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}.",
   "subject": "{offer_title} at {company}"
  },
  "kind": "email",
  "title": "Seasonal offer",
  "module_key": "marketing"
 },
 {
  "key": "offer_sms",
  "body": {
   "body": "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."
  },
  "kind": "sms",
  "title": "Offer text",
  "module_key": "marketing"
 },
 {
  "key": "quote_follow",
  "body": {
   "body": "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need.",
   "subject": "Any questions about your quote?"
  },
  "kind": "email",
  "title": "Quote follow-up",
  "module_key": "revenue"
 },
 {
  "key": "quote_sent",
  "body": {
   "body": "Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead.",
   "subject": "Your quote from {company}"
  },
  "kind": "email",
  "title": "Quote sent",
  "module_key": "revenue"
 },
 {
  "key": "confirmed",
  "body": {
   "body": "Hello {name},\n\nYour donation is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your donation is booked for {date}"
  },
  "kind": "email",
  "title": "Booking confirmed",
  "module_key": "scheduler"
 },
 {
  "key": "no_show",
  "body": {
   "body": "Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?",
   "subject": "We missed you today"
  },
  "kind": "email",
  "title": "Missed booking",
  "module_key": "scheduler"
 },
 {
  "key": "recall",
  "body": {
   "body": "Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}",
   "subject": "Time to book your next {service}"
  },
  "kind": "email",
  "title": "Time to book again",
  "module_key": "scheduler"
 },
 {
  "key": "reminder",
  "body": {
   "body": "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}",
   "subject": "Reminder: {service} on {date}"
  },
  "kind": "email",
  "title": "Appointment reminder email",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_24h",
  "body": {
   "body": "Reminder: your donation with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
  },
  "kind": "sms",
  "title": "Reminder 24 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_2h",
  "body": {
   "body": "See you at {time} today at {company}."
  },
  "kind": "sms",
  "title": "Reminder 2 hours before",
  "module_key": "scheduler"
 }
]$tpl$::jsonb) e) ok
union all
select 'international_aid_organizations' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('nonprofit_24.charities_foundations.international_aid_organizations')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
 {
  "key": "invoice_sent",
  "body": {
   "body": "Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.",
   "subject": "Invoice {invoice_no} from {company}"
  },
  "kind": "email",
  "title": "Invoice sent",
  "module_key": "accounting"
 },
 {
  "key": "receipt",
  "body": {
   "body": "Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.",
   "subject": "Thank you, payment received"
  },
  "kind": "email",
  "title": "Payment receipt",
  "module_key": "accounting"
 },
 {
  "key": "reminder_1",
  "body": {
   "body": "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.",
   "subject": "Reminder: invoice {invoice_no} is due"
  },
  "kind": "email",
  "title": "Payment reminder (friendly)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_2",
  "body": {
   "body": "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.",
   "subject": "Invoice {invoice_no} is now overdue"
  },
  "kind": "email",
  "title": "Payment reminder (overdue)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_final",
  "body": {
   "body": "Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.",
   "subject": "Final notice: invoice {invoice_no}"
  },
  "kind": "email",
  "title": "Final notice",
  "module_key": "accounting"
 },
 {
  "key": "common",
  "body": {
   "replies": [
    "Thanks, I am looking into this now.",
    "Could you send your donation number so I can check?",
    "Sorry for the trouble. Here is what we will do: ...",
    "Glad that is sorted. Anything else?"
   ]
  },
  "kind": "canned",
  "title": "Saved replies",
  "module_key": "chat"
 },
 {
  "key": "trade_faq",
  "body": {
   "replies": [
    "Which countries do you work in? We have offices in [your countries] and partners in [other countries].",
    "Can you meet our donor rules? We work to [your donor standards]. Tell us yours and we will confirm before going further.",
    "What size of programme do you take on? Typically [your range], alone or in consortium.",
    "How do you manage security risk? We have a security plan for each country. We share it under confidentiality.",
    "How quickly can you start? It depends on the country and approvals. We will give an honest timeline on the call."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "auto_reply",
  "body": {
   "body": "Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."
  },
  "kind": "sms",
  "title": "Out-of-hours reply",
  "module_key": "chat"
 },
 {
  "key": "renewal_due",
  "body": {
   "body": "Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.",
   "subject": "Your agreement renews on {renewal_date}"
  },
  "kind": "email",
  "title": "Renewal coming up",
  "module_key": "contracts"
 },
 {
  "key": "birthday",
  "body": {
   "body": "Hello {name},\n\nEveryone at {company} wishes you a happy birthday.",
   "subject": "Happy birthday from {company}"
  },
  "kind": "email",
  "title": "Birthday greeting",
  "module_key": "crm"
 },
 {
  "key": "review_ask",
  "body": {
   "body": "Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot.",
   "subject": "How did we do?"
  },
  "kind": "email",
  "title": "Ask for a review",
  "module_key": "crm"
 },
 {
  "key": "thank_you",
  "body": {
   "body": "Hello {name},\n\nThank you for your donation. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Donation",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor donor agencies, foundations and companies funding work in [your countries]. Get our capability statement and a call with our team.\n\nWhat you get with us:\n- Country offices: Registered presence and local teams in [your countries], with access agreements in place.\n- Supply chain and logistics: Procurement, warehousing and last-mile delivery managed by our own staff.\n- Donor-grade compliance: Financial controls, audits and safeguarding aligned to [your donor standards].\n- Consortium experience: We can lead or join consortia and sub-grant to local partners.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Programmes delivered on time, on budget, in hard places"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Dear {name},\n\nThank you for supporting {company}. Here is what your gift makes possible, and how to change how you hear from us.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Donor",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last donation. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Donor",
  "module_key": "crm"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: thanks to supporters like you, {impact} this month."
  },
  "kind": "sms",
  "title": "Impact update",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thank you {name} for your gift to {company}. It makes a real difference."
  },
  "kind": "sms",
  "title": "Donation thank you",
  "module_key": "crm"
 },
 {
  "key": "first_touch",
  "body": {
   "body": "Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?",
   "subject": "A quick idea for {lead_company}"
  },
  "kind": "email",
  "title": "First touch to a lead",
  "module_key": "discovery"
 },
 {
  "key": "follow_up",
  "body": {
   "body": "Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.",
   "subject": "Following up"
  },
  "kind": "email",
  "title": "Lead follow-up",
  "module_key": "discovery"
 },
 {
  "key": "newsletter",
  "body": {
   "body": "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon.",
   "subject": "News from {company} this month"
  },
  "kind": "email",
  "title": "Monthly newsletter",
  "module_key": "marketing"
 },
 {
  "key": "offer",
  "body": {
   "body": "Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}.",
   "subject": "{offer_title} at {company}"
  },
  "kind": "email",
  "title": "Seasonal offer",
  "module_key": "marketing"
 },
 {
  "key": "offer_sms",
  "body": {
   "body": "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."
  },
  "kind": "sms",
  "title": "Offer text",
  "module_key": "marketing"
 },
 {
  "key": "quote_follow",
  "body": {
   "body": "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need.",
   "subject": "Any questions about your quote?"
  },
  "kind": "email",
  "title": "Quote follow-up",
  "module_key": "revenue"
 },
 {
  "key": "quote_sent",
  "body": {
   "body": "Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead.",
   "subject": "Your quote from {company}"
  },
  "kind": "email",
  "title": "Quote sent",
  "module_key": "revenue"
 },
 {
  "key": "confirmed",
  "body": {
   "body": "Hello {name},\n\nYour donation is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your donation is booked for {date}"
  },
  "kind": "email",
  "title": "Booking confirmed",
  "module_key": "scheduler"
 },
 {
  "key": "no_show",
  "body": {
   "body": "Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?",
   "subject": "We missed you today"
  },
  "kind": "email",
  "title": "Missed booking",
  "module_key": "scheduler"
 },
 {
  "key": "recall",
  "body": {
   "body": "Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}",
   "subject": "Time to book your next {service}"
  },
  "kind": "email",
  "title": "Time to book again",
  "module_key": "scheduler"
 },
 {
  "key": "reminder",
  "body": {
   "body": "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}",
   "subject": "Reminder: {service} on {date}"
  },
  "kind": "email",
  "title": "Appointment reminder email",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_24h",
  "body": {
   "body": "Reminder: your donation with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
  },
  "kind": "sms",
  "title": "Reminder 24 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_2h",
  "body": {
   "body": "See you at {time} today at {company}."
  },
  "kind": "sms",
  "title": "Reminder 2 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "send_beneficiary_data_protection",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your beneficiary data protection with us:\n\nProgramme: {f:programme}\nData type: {f:data_type}\nData sharing agreement in place: {f:sharing_agreement}\nRecords: {f:records}\nReviewed on: {f:reviewed_on}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your beneficiary data protection details from {company}"
  },
  "kind": "email",
  "title": "Send: beneficiary data protection",
  "module_key": "crm"
 },
 {
  "key": "send_donor_reports",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your donor reports with us:\n\nDonor: {f:donor}\nPeriod end: {f:period_end}\nFunds utilised: {f:funds_utilised}\nSubmitted: {f:submitted}\nNarrative: {f:narrative}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your donor reports details from {company}"
  },
  "kind": "email",
  "title": "Send: donor reports",
  "module_key": "crm"
 },
 {
  "key": "send_partner_grant_agreements",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your implementing partner agreements with us:\n\nPartner: {f:partner}\nAgreement type: {f:agreement_type}\nValue: {f:sub_grant_value}\nCapacity assessment done: {f:capacity_assessed}\nEnds on: {f:ends_on}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your implementing partner agreements details from {company}"
  },
  "kind": "email",
  "title": "Send: implementing partner agreements",
  "module_key": "crm"
 },
 {
  "key": "send_psea_cases",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your psea cases with us:\n\nCase type: {f:allegation_type}\nReported on: {f:reported_on}\nInvestigation days: {f:investigation_days}\nSurvivor referred: {f:survivor_referred}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your psea cases details from {company}"
  },
  "kind": "email",
  "title": "Send: psea cases",
  "module_key": "crm"
 },
 {
  "key": "send_sanctions_screening",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your sanctions and counter terrorism screenin with us:\n\nParty: {f:party}\nParty type: {f:party_type}\nScreened on: {f:screened_on}\nPotential matches: {f:matches}\nCleared: {f:cleared}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your sanctions and counter terrorism screenin details from {company}"
  },
  "kind": "email",
  "title": "Send: sanctions and counter terrorism screenin",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'healthcare_foundations' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('nonprofit_24.charities_foundations.healthcare_foundations')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
 {
  "key": "invoice_sent",
  "body": {
   "body": "Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.",
   "subject": "Invoice {invoice_no} from {company}"
  },
  "kind": "email",
  "title": "Invoice sent",
  "module_key": "accounting"
 },
 {
  "key": "receipt",
  "body": {
   "body": "Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.",
   "subject": "Thank you, payment received"
  },
  "kind": "email",
  "title": "Payment receipt",
  "module_key": "accounting"
 },
 {
  "key": "reminder_1",
  "body": {
   "body": "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.",
   "subject": "Reminder: invoice {invoice_no} is due"
  },
  "kind": "email",
  "title": "Payment reminder (friendly)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_2",
  "body": {
   "body": "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.",
   "subject": "Invoice {invoice_no} is now overdue"
  },
  "kind": "email",
  "title": "Payment reminder (overdue)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_final",
  "body": {
   "body": "Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.",
   "subject": "Final notice: invoice {invoice_no}"
  },
  "kind": "email",
  "title": "Final notice",
  "module_key": "accounting"
 },
 {
  "key": "common",
  "body": {
   "replies": [
    "Thanks, I am looking into this now.",
    "Could you send your donation number so I can check?",
    "Sorry for the trouble. Here is what we will do: ...",
    "Glad that is sorted. Anything else?"
   ]
  },
  "kind": "canned",
  "title": "Saved replies",
  "module_key": "chat"
 },
 {
  "key": "trade_faq",
  "body": {
   "replies": [
    "Do you give medical advice? No. We share information and support. Please speak to your doctor or care team about treatment.",
    "Who is eligible for grants? Grants are for [your criteria]. We will check this with you before you apply.",
    "Is there a cost? Our support services are free.",
    "Will my information be kept private? Yes. We use it only to support you and never share it without your permission.",
    "Can carers contact you too? Yes. Support is for anyone affected, including partners, parents and children."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "auto_reply",
  "body": {
   "body": "Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."
  },
  "kind": "sms",
  "title": "Out-of-hours reply",
  "module_key": "chat"
 },
 {
  "key": "renewal_due",
  "body": {
   "body": "Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.",
   "subject": "Your agreement renews on {renewal_date}"
  },
  "kind": "email",
  "title": "Renewal coming up",
  "module_key": "contracts"
 },
 {
  "key": "birthday",
  "body": {
   "body": "Hello {name},\n\nEveryone at {company} wishes you a happy birthday.",
   "subject": "Happy birthday from {company}"
  },
  "kind": "email",
  "title": "Birthday greeting",
  "module_key": "crm"
 },
 {
  "key": "review_ask",
  "body": {
   "body": "Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot.",
   "subject": "How did we do?"
  },
  "kind": "email",
  "title": "Ask for a review",
  "module_key": "crm"
 },
 {
  "key": "thank_you",
  "body": {
   "body": "Hello {name},\n\nThank you for your donation. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Donation",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor patients, carers and families. Ask about support services and hardship grants. A real person reads every message.\n\nWhat you get with us:\n- A named contact: One person from our team helps you find what is relevant, so you do not repeat your story.\n- Hardship grants: Help with costs linked to [your condition], such as [travel / equipment], for those who meet [your criteria].\n- Information you can trust: Plain-language guides reviewed by [your qualifications], to read alongside your care team's advice.\n- Peer support: Groups and online meetups with others affected by [your condition].\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Practical help when [your condition] changes your life"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Dear {name},\n\nThank you for supporting {company}. Here is what your gift makes possible, and how to change how you hear from us.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Donor",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last donation. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Donor",
  "module_key": "crm"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: thanks to supporters like you, {impact} this month."
  },
  "kind": "sms",
  "title": "Impact update",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thank you {name} for your gift to {company}. It makes a real difference."
  },
  "kind": "sms",
  "title": "Donation thank you",
  "module_key": "crm"
 },
 {
  "key": "first_touch",
  "body": {
   "body": "Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?",
   "subject": "A quick idea for {lead_company}"
  },
  "kind": "email",
  "title": "First touch to a lead",
  "module_key": "discovery"
 },
 {
  "key": "follow_up",
  "body": {
   "body": "Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.",
   "subject": "Following up"
  },
  "kind": "email",
  "title": "Lead follow-up",
  "module_key": "discovery"
 },
 {
  "key": "newsletter",
  "body": {
   "body": "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon.",
   "subject": "News from {company} this month"
  },
  "kind": "email",
  "title": "Monthly newsletter",
  "module_key": "marketing"
 },
 {
  "key": "offer",
  "body": {
   "body": "Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}.",
   "subject": "{offer_title} at {company}"
  },
  "kind": "email",
  "title": "Seasonal offer",
  "module_key": "marketing"
 },
 {
  "key": "offer_sms",
  "body": {
   "body": "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."
  },
  "kind": "sms",
  "title": "Offer text",
  "module_key": "marketing"
 },
 {
  "key": "quote_follow",
  "body": {
   "body": "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need.",
   "subject": "Any questions about your quote?"
  },
  "kind": "email",
  "title": "Quote follow-up",
  "module_key": "revenue"
 },
 {
  "key": "quote_sent",
  "body": {
   "body": "Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead.",
   "subject": "Your quote from {company}"
  },
  "kind": "email",
  "title": "Quote sent",
  "module_key": "revenue"
 },
 {
  "key": "confirmed",
  "body": {
   "body": "Hello {name},\n\nYour donation is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your donation is booked for {date}"
  },
  "kind": "email",
  "title": "Booking confirmed",
  "module_key": "scheduler"
 },
 {
  "key": "no_show",
  "body": {
   "body": "Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?",
   "subject": "We missed you today"
  },
  "kind": "email",
  "title": "Missed booking",
  "module_key": "scheduler"
 },
 {
  "key": "recall",
  "body": {
   "body": "Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}",
   "subject": "Time to book your next {service}"
  },
  "kind": "email",
  "title": "Time to book again",
  "module_key": "scheduler"
 },
 {
  "key": "reminder",
  "body": {
   "body": "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}",
   "subject": "Reminder: {service} on {date}"
  },
  "kind": "email",
  "title": "Appointment reminder email",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_24h",
  "body": {
   "body": "Reminder: your donation with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
  },
  "kind": "sms",
  "title": "Reminder 24 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_2h",
  "body": {
   "body": "See you at {time} today at {company}."
  },
  "kind": "sms",
  "title": "Reminder 2 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "send_donor_eligibility_screening",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your blood donor screening with us:\n\nDeferral reason: {f:deferral_reason}\nScreened on: {f:screened_on}\nHaemoglobin g per dL: {f:haemoglobin}\nDeferred: {f:deferred}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your blood donor screening details from {company}"
  },
  "kind": "email",
  "title": "Send: blood donor screening",
  "module_key": "crm"
 },
 {
  "key": "send_hospital_partner_agreements",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your hospital partner agreements with us:\n\nHospital: {f:hospital}\nAgreement type: {f:agreement_type}\nPatients covered: {f:patients_covered}\nRate terms: {f:rate_terms}\nEnds on: {f:ends_on}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your hospital partner agreements details from {company}"
  },
  "kind": "email",
  "title": "Send: hospital partner agreements",
  "module_key": "crm"
 },
 {
  "key": "send_medical_camp_records",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your medical camp records with us:\n\nCamp location: {f:camp_location}\nSpecialty: {f:specialty}\nCamp date: {f:camp_date}\nPatients seen: {f:patients_seen}\nReferrals: {f:referrals}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your medical camp records details from {company}"
  },
  "kind": "email",
  "title": "Send: medical camp records",
  "module_key": "crm"
 },
 {
  "key": "send_patient_assistance_grants",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your patient assistance grants with us:\n\nPatient: {f:patient}\nTreatment: {f:treatment}\nHospital: {f:hospital}\nApproved on: {f:approved_on}\nAmount approved: {f:amount_approved}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your patient assistance grants details from {company}"
  },
  "kind": "email",
  "title": "Send: patient assistance grants",
  "module_key": "crm"
 },
 {
  "key": "send_patient_consent_forms",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your patient consent forms with us:\n\nService: {f:service}\nSigned on: {f:signed_on}\nForms: {f:forms}\nPhoto consent: {f:photo_consent}\nMinor with guardian: {f:minor}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your patient consent forms details from {company}"
  },
  "kind": "email",
  "title": "Send: patient consent forms",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'development_ngos' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('nonprofit_24.charities_foundations.development_ngos')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
 {
  "key": "invoice_sent",
  "body": {
   "body": "Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.",
   "subject": "Invoice {invoice_no} from {company}"
  },
  "kind": "email",
  "title": "Invoice sent",
  "module_key": "accounting"
 },
 {
  "key": "receipt",
  "body": {
   "body": "Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.",
   "subject": "Thank you, payment received"
  },
  "kind": "email",
  "title": "Payment receipt",
  "module_key": "accounting"
 },
 {
  "key": "reminder_1",
  "body": {
   "body": "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.",
   "subject": "Reminder: invoice {invoice_no} is due"
  },
  "kind": "email",
  "title": "Payment reminder (friendly)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_2",
  "body": {
   "body": "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.",
   "subject": "Invoice {invoice_no} is now overdue"
  },
  "kind": "email",
  "title": "Payment reminder (overdue)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_final",
  "body": {
   "body": "Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.",
   "subject": "Final notice: invoice {invoice_no}"
  },
  "kind": "email",
  "title": "Final notice",
  "module_key": "accounting"
 },
 {
  "key": "common",
  "body": {
   "replies": [
    "Thanks, I am looking into this now.",
    "Could you send your donation number so I can check?",
    "Sorry for the trouble. Here is what we will do: ...",
    "Glad that is sorted. Anything else?"
   ]
  },
  "kind": "canned",
  "title": "Saved replies",
  "module_key": "chat"
 },
 {
  "key": "trade_faq",
  "body": {
   "replies": [
    "Which countries and themes do you work in? We work in [your countries] on [your themes]. If your interest is elsewhere we will tell you honestly and may suggest another partner.",
    "What is the minimum funding size? It depends on the project. Our typical range is [your range]. We also co-fund with other partners.",
    "How do you report? We agree the format with you: usually [quarterly] narrative and financial reports plus field visits on request.",
    "Can our staff visit? Yes. We arrange visits with community consent and in line with local safety advice.",
    "How do you handle safeguarding and fraud risk? Our policies are at [your link]. We share them and our audit reports before any agreement."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "auto_reply",
  "body": {
   "body": "Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."
  },
  "kind": "sms",
  "title": "Out-of-hours reply",
  "module_key": "chat"
 },
 {
  "key": "renewal_due",
  "body": {
   "body": "Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.",
   "subject": "Your agreement renews on {renewal_date}"
  },
  "kind": "email",
  "title": "Renewal coming up",
  "module_key": "contracts"
 },
 {
  "key": "birthday",
  "body": {
   "body": "Hello {name},\n\nEveryone at {company} wishes you a happy birthday.",
   "subject": "Happy birthday from {company}"
  },
  "kind": "email",
  "title": "Birthday greeting",
  "module_key": "crm"
 },
 {
  "key": "review_ask",
  "body": {
   "body": "Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot.",
   "subject": "How did we do?"
  },
  "kind": "email",
  "title": "Ask for a review",
  "module_key": "crm"
 },
 {
  "key": "thank_you",
  "body": {
   "body": "Hello {name},\n\nThank you for your donation. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Donation",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor funders and companies backing development work in [your region]. Get our project portfolio and a call with the team that runs it.\n\nWhat you get with us:\n- Communities own it from day one: Local committees in [your region] plan, co-fund and manage each project, so it does not depend on us to keep running.\n- Baselines before we start: We measure the starting point with the community, so later reports compare like with like.\n- Reports your board can use: Budget against spend, activities against plan, and what did not work, in the format and timing you need.\n- Local staff, local knowledge: Our field teams are from [your region] and work in [your languages].\n\nReply any time if you have a question.\n\n{company}",
   "subject": "A delivery partner that is still there after the funding ends"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Dear {name},\n\nThank you for supporting {company}. Here is what your gift makes possible, and how to change how you hear from us.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Donor",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last donation. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Donor",
  "module_key": "crm"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: thanks to supporters like you, {impact} this month."
  },
  "kind": "sms",
  "title": "Impact update",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thank you {name} for your gift to {company}. It makes a real difference."
  },
  "kind": "sms",
  "title": "Donation thank you",
  "module_key": "crm"
 },
 {
  "key": "first_touch",
  "body": {
   "body": "Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?",
   "subject": "A quick idea for {lead_company}"
  },
  "kind": "email",
  "title": "First touch to a lead",
  "module_key": "discovery"
 },
 {
  "key": "follow_up",
  "body": {
   "body": "Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.",
   "subject": "Following up"
  },
  "kind": "email",
  "title": "Lead follow-up",
  "module_key": "discovery"
 },
 {
  "key": "newsletter",
  "body": {
   "body": "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon.",
   "subject": "News from {company} this month"
  },
  "kind": "email",
  "title": "Monthly newsletter",
  "module_key": "marketing"
 },
 {
  "key": "offer",
  "body": {
   "body": "Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}.",
   "subject": "{offer_title} at {company}"
  },
  "kind": "email",
  "title": "Seasonal offer",
  "module_key": "marketing"
 },
 {
  "key": "offer_sms",
  "body": {
   "body": "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."
  },
  "kind": "sms",
  "title": "Offer text",
  "module_key": "marketing"
 },
 {
  "key": "quote_follow",
  "body": {
   "body": "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need.",
   "subject": "Any questions about your quote?"
  },
  "kind": "email",
  "title": "Quote follow-up",
  "module_key": "revenue"
 },
 {
  "key": "quote_sent",
  "body": {
   "body": "Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead.",
   "subject": "Your quote from {company}"
  },
  "kind": "email",
  "title": "Quote sent",
  "module_key": "revenue"
 },
 {
  "key": "confirmed",
  "body": {
   "body": "Hello {name},\n\nYour donation is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your donation is booked for {date}"
  },
  "kind": "email",
  "title": "Booking confirmed",
  "module_key": "scheduler"
 },
 {
  "key": "no_show",
  "body": {
   "body": "Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?",
   "subject": "We missed you today"
  },
  "kind": "email",
  "title": "Missed booking",
  "module_key": "scheduler"
 },
 {
  "key": "recall",
  "body": {
   "body": "Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}",
   "subject": "Time to book your next {service}"
  },
  "kind": "email",
  "title": "Time to book again",
  "module_key": "scheduler"
 },
 {
  "key": "reminder",
  "body": {
   "body": "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}",
   "subject": "Reminder: {service} on {date}"
  },
  "kind": "email",
  "title": "Appointment reminder email",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_24h",
  "body": {
   "body": "Reminder: your donation with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
  },
  "kind": "sms",
  "title": "Reminder 24 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_2h",
  "body": {
   "body": "See you at {time} today at {company}."
  },
  "kind": "sms",
  "title": "Reminder 2 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "send_beneficiary_consent_data",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your beneficiary consent and data with us:\n\nParticipant or group: {f:participant}\nPurpose: {f:purpose}\nConsent method: {f:consent_method}\nParticipants: {f:participants}\nConsented on: {f:consented_on}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your beneficiary consent and data details from {company}"
  },
  "kind": "email",
  "title": "Send: beneficiary consent and data",
  "module_key": "crm"
 },
 {
  "key": "send_field_monitoring_visits",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your field monitoring visits with us:\n\nVillage: {f:village}\nVisit date: {f:visit_date}\nActivities checked: {f:activities_checked}\nIssues: {f:issues}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your field monitoring visits details from {company}"
  },
  "kind": "email",
  "title": "Send: field monitoring visits",
  "module_key": "crm"
 },
 {
  "key": "send_implementing_partner_agreements",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your implementing partner agreements with us:\n\nPartner NGO: {f:partner}\nAgreement type: {f:agreement_type}\nSub grant value: {f:sub_grant_value}\nDue diligence done: {f:due_diligence_done}\nReport due: {f:reporting_due}\nEnds on: {f:ends_on}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your implementing partner agreements details from {company}"
  },
  "kind": "email",
  "title": "Send: implementing partner agreements",
  "module_key": "crm"
 },
 {
  "key": "send_safeguarding_concerns",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your safeguarding concerns with us:\n\nConcern type: {f:concern_type}\nRaised on: {f:raised_on}\nPeople involved: {f:people_involved}\nReferred: {f:referred}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your safeguarding concerns details from {company}"
  },
  "kind": "email",
  "title": "Send: safeguarding concerns",
  "module_key": "crm"
 },
 {
  "key": "send_village_savings_groups",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your village savings groups with us:\n\nGroup: {f:group}\nMeeting date: {f:meeting_date}\nMembers: {f:members}\nSavings balance: {f:savings_balance}\nLoans outstanding: {f:loans_outstanding}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your village savings groups details from {company}"
  },
  "kind": "email",
  "title": "Send: village savings groups",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'educational_foundations' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('nonprofit_24.charities_foundations.educational_foundations')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
 {
  "key": "invoice_sent",
  "body": {
   "body": "Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.",
   "subject": "Invoice {invoice_no} from {company}"
  },
  "kind": "email",
  "title": "Invoice sent",
  "module_key": "accounting"
 },
 {
  "key": "receipt",
  "body": {
   "body": "Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.",
   "subject": "Thank you, payment received"
  },
  "kind": "email",
  "title": "Payment receipt",
  "module_key": "accounting"
 },
 {
  "key": "reminder_1",
  "body": {
   "body": "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.",
   "subject": "Reminder: invoice {invoice_no} is due"
  },
  "kind": "email",
  "title": "Payment reminder (friendly)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_2",
  "body": {
   "body": "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.",
   "subject": "Invoice {invoice_no} is now overdue"
  },
  "kind": "email",
  "title": "Payment reminder (overdue)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_final",
  "body": {
   "body": "Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.",
   "subject": "Final notice: invoice {invoice_no}"
  },
  "kind": "email",
  "title": "Final notice",
  "module_key": "accounting"
 },
 {
  "key": "common",
  "body": {
   "replies": [
    "Thanks, I am looking into this now.",
    "Could you send your donation number so I can check?",
    "Sorry for the trouble. Here is what we will do: ...",
    "Glad that is sorted. Anything else?"
   ]
  },
  "kind": "canned",
  "title": "Saved replies",
  "module_key": "chat"
 },
 {
  "key": "trade_faq",
  "body": {
   "replies": [
    "Who can apply? Support is for [your eligibility: age, area, field of study]. The guide sets it out in full.",
    "How much funding is available? Awards depend on the round and need. See [your link] for current amounts.",
    "Do I have to pay anything back? Our scholarships are [grants / loans]. The guide explains any conditions.",
    "What if I miss the deadline? We run [your number of] rounds a year. We will email you the next one.",
    "Can schools apply for equipment or programmes? Yes, if they meet [your criteria]. Mention you are a school in the form and we send the school guide."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "auto_reply",
  "body": {
   "body": "Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."
  },
  "kind": "sms",
  "title": "Out-of-hours reply",
  "module_key": "chat"
 },
 {
  "key": "renewal_due",
  "body": {
   "body": "Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.",
   "subject": "Your agreement renews on {renewal_date}"
  },
  "kind": "email",
  "title": "Renewal coming up",
  "module_key": "contracts"
 },
 {
  "key": "birthday",
  "body": {
   "body": "Hello {name},\n\nEveryone at {company} wishes you a happy birthday.",
   "subject": "Happy birthday from {company}"
  },
  "kind": "email",
  "title": "Birthday greeting",
  "module_key": "crm"
 },
 {
  "key": "review_ask",
  "body": {
   "body": "Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot.",
   "subject": "How did we do?"
  },
  "kind": "email",
  "title": "Ask for a review",
  "module_key": "crm"
 },
 {
  "key": "thank_you",
  "body": {
   "body": "Hello {name},\n\nThank you for your donation. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Donation",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor students and schools in [your area]. Get the eligibility guide and deadlines before you spend hours on an application.\n\nWhat you get with us:\n- Know before you apply: A one-page eligibility check tells you in minutes whether to go ahead.\n- Clear deadlines: We email you the dates for the next round and remind you before they close.\n- A person to ask: Our grants team answers questions by email before you submit.\n- A decision date you can plan around: Every round has a published decision date, [your timeframe] after closing.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Pay for your education without guessing if you qualify"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Dear {name},\n\nThank you for supporting {company}. Here is what your gift makes possible, and how to change how you hear from us.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Donor",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last donation. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Donor",
  "module_key": "crm"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: thanks to supporters like you, {impact} this month."
  },
  "kind": "sms",
  "title": "Impact update",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thank you {name} for your gift to {company}. It makes a real difference."
  },
  "kind": "sms",
  "title": "Donation thank you",
  "module_key": "crm"
 },
 {
  "key": "first_touch",
  "body": {
   "body": "Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?",
   "subject": "A quick idea for {lead_company}"
  },
  "kind": "email",
  "title": "First touch to a lead",
  "module_key": "discovery"
 },
 {
  "key": "follow_up",
  "body": {
   "body": "Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.",
   "subject": "Following up"
  },
  "kind": "email",
  "title": "Lead follow-up",
  "module_key": "discovery"
 },
 {
  "key": "newsletter",
  "body": {
   "body": "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon.",
   "subject": "News from {company} this month"
  },
  "kind": "email",
  "title": "Monthly newsletter",
  "module_key": "marketing"
 },
 {
  "key": "offer",
  "body": {
   "body": "Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}.",
   "subject": "{offer_title} at {company}"
  },
  "kind": "email",
  "title": "Seasonal offer",
  "module_key": "marketing"
 },
 {
  "key": "offer_sms",
  "body": {
   "body": "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."
  },
  "kind": "sms",
  "title": "Offer text",
  "module_key": "marketing"
 },
 {
  "key": "quote_follow",
  "body": {
   "body": "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need.",
   "subject": "Any questions about your quote?"
  },
  "kind": "email",
  "title": "Quote follow-up",
  "module_key": "revenue"
 },
 {
  "key": "quote_sent",
  "body": {
   "body": "Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead.",
   "subject": "Your quote from {company}"
  },
  "kind": "email",
  "title": "Quote sent",
  "module_key": "revenue"
 },
 {
  "key": "confirmed",
  "body": {
   "body": "Hello {name},\n\nYour donation is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your donation is booked for {date}"
  },
  "kind": "email",
  "title": "Booking confirmed",
  "module_key": "scheduler"
 },
 {
  "key": "no_show",
  "body": {
   "body": "Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?",
   "subject": "We missed you today"
  },
  "kind": "email",
  "title": "Missed booking",
  "module_key": "scheduler"
 },
 {
  "key": "recall",
  "body": {
   "body": "Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}",
   "subject": "Time to book your next {service}"
  },
  "kind": "email",
  "title": "Time to book again",
  "module_key": "scheduler"
 },
 {
  "key": "reminder",
  "body": {
   "body": "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}",
   "subject": "Reminder: {service} on {date}"
  },
  "kind": "email",
  "title": "Appointment reminder email",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_24h",
  "body": {
   "body": "Reminder: your donation with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
  },
  "kind": "sms",
  "title": "Reminder 24 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_2h",
  "body": {
   "body": "See you at {time} today at {company}."
  },
  "kind": "sms",
  "title": "Reminder 2 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "send_scholar_data_photo_consent",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your scholar data and photo consent with us:\n\nScholar: {f:scholar}\nPurpose: {f:purpose}\nConsenter: {f:consenter}\nConsented on: {f:consented_on}\nScholars: {f:scholars}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your scholar data and photo consent details from {company}"
  },
  "kind": "email",
  "title": "Send: scholar data and photo consent",
  "module_key": "crm"
 },
 {
  "key": "send_scholar_disbursements",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your scholar disbursements with us:\n\nScholar: {f:scholar}\nTerm: {f:term}\nPaid to: {f:paid_to}\nPaid on: {f:paid_on}\nAmount: {f:amount}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your scholar disbursements details from {company}"
  },
  "kind": "email",
  "title": "Send: scholar disbursements",
  "module_key": "crm"
 },
 {
  "key": "send_scholar_interviews",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your scholarship interview bookings with us:\n\nApplicant: {f:applicant}\nInterview date: {f:interview}\nPanel: {f:panel}\nMode: {f:mode}\nPanel marks: {f:panel_marks}\nShortlisted: {f:shortlisted}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your scholarship interview bookings details from {company}"
  },
  "kind": "email",
  "title": "Send: scholarship interview bookings",
  "module_key": "crm"
 },
 {
  "key": "send_scholar_mentoring",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your scholar mentoring sessions with us:\n\nScholar: {f:scholar}\nMentor: {f:mentor}\nSession date: {f:session}\nMinutes: {f:minutes}\nTopic: {f:topic}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your scholar mentoring sessions details from {company}"
  },
  "kind": "email",
  "title": "Send: scholar mentoring sessions",
  "module_key": "crm"
 },
 {
  "key": "send_scholar_progress_reports",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your scholar progress reports with us:\n\nScholar: {f:scholar}\nTerm: {f:term}\nGPA: {f:gpa}\nAttendance (%): {f:attendance_percent}\nMentor notes: {f:mentor_notes}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your scholar progress reports details from {company}"
  },
  "kind": "email",
  "title": "Send: scholar progress reports",
  "module_key": "crm"
 },
 {
  "key": "send_scholarship_agreements",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your scholarship agreements with us:\n\nScholar: {f:scholar}\nAward type: {f:award_type}\nAward value: {f:award_value}\nConditions (grades, service bond): {f:conditions}\nSigned on: {f:signed_on}\nEnds on: {f:ends_on}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your scholarship agreements details from {company}"
  },
  "kind": "email",
  "title": "Send: scholarship agreements",
  "module_key": "crm"
 },
 {
  "key": "send_scholarship_applications",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your scholarship applications with us:\n\nApplicant: {f:applicant}\nInstitution: {f:institution}\nDecision: {f:decision}\nFamily income: {f:family_income}\nGrades (%): {f:grades_percent}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your scholarship applications details from {company}"
  },
  "kind": "email",
  "title": "Send: scholarship applications",
  "module_key": "crm"
 },
 {
  "key": "send_school_support_grants",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your school support grants with us:\n\nSchool: {f:school}\nGrant purpose: {f:grant_purpose}\nApproved on: {f:approved_on}\nAmount: {f:amount}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your school support grants details from {company}"
  },
  "kind": "email",
  "title": "Send: school support grants",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'humanitarian_organizations' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('nonprofit_24.charities_foundations.humanitarian_organizations')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
 {
  "key": "invoice_sent",
  "body": {
   "body": "Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.",
   "subject": "Invoice {invoice_no} from {company}"
  },
  "kind": "email",
  "title": "Invoice sent",
  "module_key": "accounting"
 },
 {
  "key": "receipt",
  "body": {
   "body": "Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.",
   "subject": "Thank you, payment received"
  },
  "kind": "email",
  "title": "Payment receipt",
  "module_key": "accounting"
 },
 {
  "key": "reminder_1",
  "body": {
   "body": "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.",
   "subject": "Reminder: invoice {invoice_no} is due"
  },
  "kind": "email",
  "title": "Payment reminder (friendly)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_2",
  "body": {
   "body": "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.",
   "subject": "Invoice {invoice_no} is now overdue"
  },
  "kind": "email",
  "title": "Payment reminder (overdue)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_final",
  "body": {
   "body": "Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.",
   "subject": "Final notice: invoice {invoice_no}"
  },
  "kind": "email",
  "title": "Final notice",
  "module_key": "accounting"
 },
 {
  "key": "common",
  "body": {
   "replies": [
    "Thanks, I am looking into this now.",
    "Could you send your donation number so I can check?",
    "Sorry for the trouble. Here is what we will do: ...",
    "Glad that is sorted. Anything else?"
   ]
  },
  "kind": "canned",
  "title": "Saved replies",
  "module_key": "chat"
 },
 {
  "key": "trade_faq",
  "body": {
   "replies": [
    "How quickly does money reach the field? Funds are released to the response [within your timeframe]. Our update emails show when supplies arrive.",
    "Can I choose where my gift goes? This appeal funds the [crisis] response. For other work, see [your link].",
    "Is my gift tax-deductible? It may be, depending on where you live. We send a receipt for [your tax scheme].",
    "Can I give supplies instead of money? Usually money is faster and cheaper to deliver. If we need specific items, we say so at [your link].",
    "Will you keep asking me for more? You will get updates. You can opt out of appeals at any time."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "auto_reply",
  "body": {
   "body": "Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."
  },
  "kind": "sms",
  "title": "Out-of-hours reply",
  "module_key": "chat"
 },
 {
  "key": "renewal_due",
  "body": {
   "body": "Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.",
   "subject": "Your agreement renews on {renewal_date}"
  },
  "kind": "email",
  "title": "Renewal coming up",
  "module_key": "contracts"
 },
 {
  "key": "birthday",
  "body": {
   "body": "Hello {name},\n\nEveryone at {company} wishes you a happy birthday.",
   "subject": "Happy birthday from {company}"
  },
  "kind": "email",
  "title": "Birthday greeting",
  "module_key": "crm"
 },
 {
  "key": "review_ask",
  "body": {
   "body": "Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot.",
   "subject": "How did we do?"
  },
  "kind": "email",
  "title": "Ask for a review",
  "module_key": "crm"
 },
 {
  "key": "thank_you",
  "body": {
   "body": "Hello {name},\n\nThank you for your donation. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Donation",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nYour gift goes to the [your organisation] response team already working there. You will hear back on what it delivered.\n\nWhat you get with us:\n- Teams already in place: Our staff and local partners in [crisis location] are distributing [your aid] now.\n- Updates from the field: You get short reports on what was delivered and where, as it happens.\n- Open accounts: Our spending on this response is published at [your link].\n- Unspent funds go to the next need: If this appeal is over-funded, we tell you and explain how the rest is used.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Get water, food and shelter to families in [crisis location]"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Dear {name},\n\nThank you for supporting {company}. Here is what your gift makes possible, and how to change how you hear from us.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Donor",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last donation. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Donor",
  "module_key": "crm"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: thanks to supporters like you, {impact} this month."
  },
  "kind": "sms",
  "title": "Impact update",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thank you {name} for your gift to {company}. It makes a real difference."
  },
  "kind": "sms",
  "title": "Donation thank you",
  "module_key": "crm"
 },
 {
  "key": "first_touch",
  "body": {
   "body": "Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?",
   "subject": "A quick idea for {lead_company}"
  },
  "kind": "email",
  "title": "First touch to a lead",
  "module_key": "discovery"
 },
 {
  "key": "follow_up",
  "body": {
   "body": "Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.",
   "subject": "Following up"
  },
  "kind": "email",
  "title": "Lead follow-up",
  "module_key": "discovery"
 },
 {
  "key": "newsletter",
  "body": {
   "body": "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon.",
   "subject": "News from {company} this month"
  },
  "kind": "email",
  "title": "Monthly newsletter",
  "module_key": "marketing"
 },
 {
  "key": "offer",
  "body": {
   "body": "Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}.",
   "subject": "{offer_title} at {company}"
  },
  "kind": "email",
  "title": "Seasonal offer",
  "module_key": "marketing"
 },
 {
  "key": "offer_sms",
  "body": {
   "body": "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."
  },
  "kind": "sms",
  "title": "Offer text",
  "module_key": "marketing"
 },
 {
  "key": "quote_follow",
  "body": {
   "body": "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need.",
   "subject": "Any questions about your quote?"
  },
  "kind": "email",
  "title": "Quote follow-up",
  "module_key": "revenue"
 },
 {
  "key": "quote_sent",
  "body": {
   "body": "Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead.",
   "subject": "Your quote from {company}"
  },
  "kind": "email",
  "title": "Quote sent",
  "module_key": "revenue"
 },
 {
  "key": "confirmed",
  "body": {
   "body": "Hello {name},\n\nYour donation is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your donation is booked for {date}"
  },
  "kind": "email",
  "title": "Booking confirmed",
  "module_key": "scheduler"
 },
 {
  "key": "no_show",
  "body": {
   "body": "Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?",
   "subject": "We missed you today"
  },
  "kind": "email",
  "title": "Missed booking",
  "module_key": "scheduler"
 },
 {
  "key": "recall",
  "body": {
   "body": "Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}",
   "subject": "Time to book your next {service}"
  },
  "kind": "email",
  "title": "Time to book again",
  "module_key": "scheduler"
 },
 {
  "key": "reminder",
  "body": {
   "body": "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}",
   "subject": "Reminder: {service} on {date}"
  },
  "kind": "email",
  "title": "Appointment reminder email",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_24h",
  "body": {
   "body": "Reminder: your donation with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
  },
  "kind": "sms",
  "title": "Reminder 24 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_2h",
  "body": {
   "body": "See you at {time} today at {company}."
  },
  "kind": "sms",
  "title": "Reminder 2 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "send_beneficiary_data_protection",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your beneficiary data and biometric consent with us:\n\nHousehold reference: {f:household}\nData collected: {f:data_collected}\nInformed consent given: {f:consent_given}\nShared with (cluster, UNHCR, cash provider): {f:shared_with}\nHousehold members: {f:households}\nConsented on: {f:consented_on}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your beneficiary data and biometric consent details from {company}"
  },
  "kind": "email",
  "title": "Send: beneficiary data and biometric consent",
  "module_key": "crm"
 },
 {
  "key": "send_cash_transfer_payments",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your cash transfer payments with us:\n\nHousehold ID: {f:household_id}\nDelivery: {f:delivery}\nPaid on: {f:paid_on}\nAmount: {f:amount}\nPost distribution verified: {f:verified}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your cash transfer payments details from {company}"
  },
  "kind": "email",
  "title": "Send: cash transfer payments",
  "module_key": "crm"
 },
 {
  "key": "send_donor_grant_agreements",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your donor grant agreements with us:\n\nDonor (ECHO, FCDO, USAID, OCHA pooled fund): {f:donor}\nAward reference: {f:award_reference}\nGrant value: {f:grant_value}\nModality: {f:modality}\nReport due: {f:reporting_due}\nEnd date: {f:ends_on}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your donor grant agreements details from {company}"
  },
  "kind": "email",
  "title": "Send: donor grant agreements",
  "module_key": "crm"
 },
 {
  "key": "send_needs_assessments",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your needs assessments with us:\n\nSite: {f:site}\nPriority need: {f:priority_need}\nAccess: {f:access}\nAssessed on: {f:assessed_on}\nHouseholds: {f:households}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your needs assessments details from {company}"
  },
  "kind": "email",
  "title": "Send: needs assessments",
  "module_key": "crm"
 },
 {
  "key": "send_psea_cases",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your psea cases with us:\n\nCase type: {f:allegation_type}\nReported on: {f:reported_on}\nInvestigation days: {f:investigation_days}\nSurvivor referred: {f:survivor_referred}\nDonor notified: {f:donor_notified}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your psea cases details from {company}"
  },
  "kind": "email",
  "title": "Send: psea cases",
  "module_key": "crm"
 },
 {
  "key": "send_relief_distributions",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your relief distributions with us:\n\nDistribution point: {f:distribution_point}\nKit type: {f:kit_type}\nDate: {f:date}\nKits distributed: {f:kits_distributed}\nBeneficiaries: {f:beneficiaries}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your relief distributions details from {company}"
  },
  "kind": "email",
  "title": "Send: relief distributions",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'environmental_ngos' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('nonprofit_24.charities_foundations.environmental_ngos')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
 {
  "key": "invoice_sent",
  "body": {
   "body": "Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.",
   "subject": "Invoice {invoice_no} from {company}"
  },
  "kind": "email",
  "title": "Invoice sent",
  "module_key": "accounting"
 },
 {
  "key": "receipt",
  "body": {
   "body": "Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.",
   "subject": "Thank you, payment received"
  },
  "kind": "email",
  "title": "Payment receipt",
  "module_key": "accounting"
 },
 {
  "key": "reminder_1",
  "body": {
   "body": "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.",
   "subject": "Reminder: invoice {invoice_no} is due"
  },
  "kind": "email",
  "title": "Payment reminder (friendly)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_2",
  "body": {
   "body": "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.",
   "subject": "Invoice {invoice_no} is now overdue"
  },
  "kind": "email",
  "title": "Payment reminder (overdue)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_final",
  "body": {
   "body": "Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.",
   "subject": "Final notice: invoice {invoice_no}"
  },
  "kind": "email",
  "title": "Final notice",
  "module_key": "accounting"
 },
 {
  "key": "common",
  "body": {
   "replies": [
    "Thanks, I am looking into this now.",
    "Could you send your donation number so I can check?",
    "Sorry for the trouble. Here is what we will do: ...",
    "Glad that is sorted. Anything else?"
   ]
  },
  "kind": "canned",
  "title": "Saved replies",
  "module_key": "chat"
 },
 {
  "key": "trade_faq",
  "body": {
   "replies": [
    "Do I need to be fit? Most tasks can be done at your own pace. Tell us any needs and we will suggest the right role.",
    "Can I bring my children? Yes, at family sessions. Children under [your age] must come with an adult.",
    "Is there a cost? Action days are free. Donations are welcome but never expected.",
    "What if the weather is bad? We go ahead in light rain. If we cancel, we email you by [your time] on the day.",
    "Can my company volunteer as a team? Yes. Mention it in the form and we will send team day options."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "auto_reply",
  "body": {
   "body": "Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."
  },
  "kind": "sms",
  "title": "Out-of-hours reply",
  "module_key": "chat"
 },
 {
  "key": "renewal_due",
  "body": {
   "body": "Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.",
   "subject": "Your agreement renews on {renewal_date}"
  },
  "kind": "email",
  "title": "Renewal coming up",
  "module_key": "contracts"
 },
 {
  "key": "birthday",
  "body": {
   "body": "Hello {name},\n\nEveryone at {company} wishes you a happy birthday.",
   "subject": "Happy birthday from {company}"
  },
  "kind": "email",
  "title": "Birthday greeting",
  "module_key": "crm"
 },
 {
  "key": "review_ask",
  "body": {
   "body": "Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot.",
   "subject": "How did we do?"
  },
  "kind": "email",
  "title": "Ask for a review",
  "module_key": "crm"
 },
 {
  "key": "thank_you",
  "body": {
   "body": "Hello {name},\n\nThank you for your donation. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Donation",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor people tired of only signing petitions. Join a local action day with [your NGO]. Tools and training provided.\n\nWhat you get with us:\n- Visible results: You leave with trees in the ground, a cleaner riverbank or wildlife records that feed into [your survey].\n- No experience needed: A team leader shows you what to do and why it matters on that site.\n- Kit provided: Gloves, tools and refreshments are there. Bring weather clothing and water.\n- Pick your level: Short family sessions, full days, or regular roles like site monitor.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Do something real for nature near you this month"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Dear {name},\n\nThank you for supporting {company}. Here is what your gift makes possible, and how to change how you hear from us.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Donor",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last donation. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Donor",
  "module_key": "crm"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: thanks to supporters like you, {impact} this month."
  },
  "kind": "sms",
  "title": "Impact update",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thank you {name} for your gift to {company}. It makes a real difference."
  },
  "kind": "sms",
  "title": "Donation thank you",
  "module_key": "crm"
 },
 {
  "key": "first_touch",
  "body": {
   "body": "Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?",
   "subject": "A quick idea for {lead_company}"
  },
  "kind": "email",
  "title": "First touch to a lead",
  "module_key": "discovery"
 },
 {
  "key": "follow_up",
  "body": {
   "body": "Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.",
   "subject": "Following up"
  },
  "kind": "email",
  "title": "Lead follow-up",
  "module_key": "discovery"
 },
 {
  "key": "newsletter",
  "body": {
   "body": "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon.",
   "subject": "News from {company} this month"
  },
  "kind": "email",
  "title": "Monthly newsletter",
  "module_key": "marketing"
 },
 {
  "key": "offer",
  "body": {
   "body": "Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}.",
   "subject": "{offer_title} at {company}"
  },
  "kind": "email",
  "title": "Seasonal offer",
  "module_key": "marketing"
 },
 {
  "key": "offer_sms",
  "body": {
   "body": "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."
  },
  "kind": "sms",
  "title": "Offer text",
  "module_key": "marketing"
 },
 {
  "key": "quote_follow",
  "body": {
   "body": "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need.",
   "subject": "Any questions about your quote?"
  },
  "kind": "email",
  "title": "Quote follow-up",
  "module_key": "revenue"
 },
 {
  "key": "quote_sent",
  "body": {
   "body": "Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead.",
   "subject": "Your quote from {company}"
  },
  "kind": "email",
  "title": "Quote sent",
  "module_key": "revenue"
 },
 {
  "key": "confirmed",
  "body": {
   "body": "Hello {name},\n\nYour donation is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your donation is booked for {date}"
  },
  "kind": "email",
  "title": "Booking confirmed",
  "module_key": "scheduler"
 },
 {
  "key": "no_show",
  "body": {
   "body": "Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?",
   "subject": "We missed you today"
  },
  "kind": "email",
  "title": "Missed booking",
  "module_key": "scheduler"
 },
 {
  "key": "recall",
  "body": {
   "body": "Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}",
   "subject": "Time to book your next {service}"
  },
  "kind": "email",
  "title": "Time to book again",
  "module_key": "scheduler"
 },
 {
  "key": "reminder",
  "body": {
   "body": "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}",
   "subject": "Reminder: {service} on {date}"
  },
  "kind": "email",
  "title": "Appointment reminder email",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_24h",
  "body": {
   "body": "Reminder: your donation with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
  },
  "kind": "sms",
  "title": "Reminder 24 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_2h",
  "body": {
   "body": "See you at {time} today at {company}."
  },
  "kind": "sms",
  "title": "Reminder 2 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "send_clean_up_drives",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your clean-up drives with us:\n\nLocation: {f:location}\nDate: {f:date}\nVolunteers: {f:volunteers}\nWaste collected (kg): {f:waste_collected_kg}\nPlastic (%): {f:plastic_percent}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your clean-up drives details from {company}"
  },
  "kind": "email",
  "title": "Send: clean-up drives",
  "module_key": "crm"
 },
 {
  "key": "send_land_access_grant_agreements",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your grant and land access agreements with us:\n\nFunder or landowner: {f:party}\nAgreement type: {f:agreement_type}\nHectares: {f:area_ha}\nValue: {f:grant_value}\nEnds on: {f:ends_on}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your grant and land access agreements details from {company}"
  },
  "kind": "email",
  "title": "Send: grant and land access agreements",
  "module_key": "crm"
 },
 {
  "key": "send_supporter_data_consent",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your supporter data and marketing consent with us:\n\nSupporter: {f:supporter}\nSource: {f:source}\nChannel: {f:channel}\nConsented on: {f:consented_on}\nSupporters: {f:supporters}\nWithdrawn on: {f:withdrawn_on}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your supporter data and marketing consent details from {company}"
  },
  "kind": "email",
  "title": "Send: supporter data and marketing consent",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'foundations' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('nonprofit_24.charities_foundations.foundations')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
 {
  "key": "invoice_sent",
  "body": {
   "body": "Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.",
   "subject": "Invoice {invoice_no} from {company}"
  },
  "kind": "email",
  "title": "Invoice sent",
  "module_key": "accounting"
 },
 {
  "key": "receipt",
  "body": {
   "body": "Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.",
   "subject": "Thank you, payment received"
  },
  "kind": "email",
  "title": "Payment receipt",
  "module_key": "accounting"
 },
 {
  "key": "reminder_1",
  "body": {
   "body": "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.",
   "subject": "Reminder: invoice {invoice_no} is due"
  },
  "kind": "email",
  "title": "Payment reminder (friendly)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_2",
  "body": {
   "body": "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.",
   "subject": "Invoice {invoice_no} is now overdue"
  },
  "kind": "email",
  "title": "Payment reminder (overdue)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_final",
  "body": {
   "body": "Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.",
   "subject": "Final notice: invoice {invoice_no}"
  },
  "kind": "email",
  "title": "Final notice",
  "module_key": "accounting"
 },
 {
  "key": "common",
  "body": {
   "replies": [
    "Thanks, I am looking into this now.",
    "Could you send your donation number so I can check?",
    "Sorry for the trouble. Here is what we will do: ...",
    "Glad that is sorted. Anything else?"
   ]
  },
  "kind": "canned",
  "title": "Saved replies",
  "module_key": "chat"
 },
 {
  "key": "trade_faq",
  "body": {
   "replies": [
    "Who can apply? Registered charities and community groups in [your area] working on [your focus]. See [your link] for full criteria.",
    "How big are the grants? Grant sizes vary by round. Current ranges are at [your link].",
    "Do you fund core costs? [Yes / In some cases]. Tell us in the summary what you need funding for.",
    "How long does a decision take? Usually [your timeframe] after the round closes.",
    "Can we apply again if refused? Yes. We will tell you whether to wait a round."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "auto_reply",
  "body": {
   "body": "Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."
  },
  "kind": "sms",
  "title": "Out-of-hours reply",
  "module_key": "chat"
 },
 {
  "key": "renewal_due",
  "body": {
   "body": "Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.",
   "subject": "Your agreement renews on {renewal_date}"
  },
  "kind": "email",
  "title": "Renewal coming up",
  "module_key": "contracts"
 },
 {
  "key": "birthday",
  "body": {
   "body": "Hello {name},\n\nEveryone at {company} wishes you a happy birthday.",
   "subject": "Happy birthday from {company}"
  },
  "kind": "email",
  "title": "Birthday greeting",
  "module_key": "crm"
 },
 {
  "key": "review_ask",
  "body": {
   "body": "Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot.",
   "subject": "How did we do?"
  },
  "kind": "email",
  "title": "Ask for a review",
  "module_key": "crm"
 },
 {
  "key": "thank_you",
  "body": {
   "body": "Hello {name},\n\nThank you for your donation. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Donation",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor charities and community groups working on [your focus]. Send a short summary and we will tell you honestly if it fits.\n\nWhat you get with us:\n- A quick fit check first: Send a short summary. We tell you whether to apply before you write anything long.\n- Clear priorities: Our priorities for this round are [your focus areas], written in plain language.\n- Feedback when we say no: Unsuccessful applicants get a short reason so the next bid is easier.\n- Proportionate reporting: Light reporting for small grants, agreed at the start.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Find out if your project fits before you write the bid"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Dear {name},\n\nThank you for supporting {company}. Here is what your gift makes possible, and how to change how you hear from us.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Donor",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last donation. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Donor",
  "module_key": "crm"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: thanks to supporters like you, {impact} this month."
  },
  "kind": "sms",
  "title": "Impact update",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thank you {name} for your gift to {company}. It makes a real difference."
  },
  "kind": "sms",
  "title": "Donation thank you",
  "module_key": "crm"
 },
 {
  "key": "first_touch",
  "body": {
   "body": "Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?",
   "subject": "A quick idea for {lead_company}"
  },
  "kind": "email",
  "title": "First touch to a lead",
  "module_key": "discovery"
 },
 {
  "key": "follow_up",
  "body": {
   "body": "Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.",
   "subject": "Following up"
  },
  "kind": "email",
  "title": "Lead follow-up",
  "module_key": "discovery"
 },
 {
  "key": "newsletter",
  "body": {
   "body": "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon.",
   "subject": "News from {company} this month"
  },
  "kind": "email",
  "title": "Monthly newsletter",
  "module_key": "marketing"
 },
 {
  "key": "offer",
  "body": {
   "body": "Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}.",
   "subject": "{offer_title} at {company}"
  },
  "kind": "email",
  "title": "Seasonal offer",
  "module_key": "marketing"
 },
 {
  "key": "offer_sms",
  "body": {
   "body": "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."
  },
  "kind": "sms",
  "title": "Offer text",
  "module_key": "marketing"
 },
 {
  "key": "quote_follow",
  "body": {
   "body": "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need.",
   "subject": "Any questions about your quote?"
  },
  "kind": "email",
  "title": "Quote follow-up",
  "module_key": "revenue"
 },
 {
  "key": "quote_sent",
  "body": {
   "body": "Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead.",
   "subject": "Your quote from {company}"
  },
  "kind": "email",
  "title": "Quote sent",
  "module_key": "revenue"
 },
 {
  "key": "confirmed",
  "body": {
   "body": "Hello {name},\n\nYour donation is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your donation is booked for {date}"
  },
  "kind": "email",
  "title": "Booking confirmed",
  "module_key": "scheduler"
 },
 {
  "key": "no_show",
  "body": {
   "body": "Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?",
   "subject": "We missed you today"
  },
  "kind": "email",
  "title": "Missed booking",
  "module_key": "scheduler"
 },
 {
  "key": "recall",
  "body": {
   "body": "Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}",
   "subject": "Time to book your next {service}"
  },
  "kind": "email",
  "title": "Time to book again",
  "module_key": "scheduler"
 },
 {
  "key": "reminder",
  "body": {
   "body": "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}",
   "subject": "Reminder: {service} on {date}"
  },
  "kind": "email",
  "title": "Appointment reminder email",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_24h",
  "body": {
   "body": "Reminder: your donation with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
  },
  "kind": "sms",
  "title": "Reminder 24 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_2h",
  "body": {
   "body": "See you at {time} today at {company}."
  },
  "kind": "sms",
  "title": "Reminder 2 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "send_applicant_data_requests",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your applicant data protection requests with us:\n\nApplicant: {f:applicant}\nRequest: {f:request}\nReceived on: {f:received_on}\nRequests: {f:requests}\nCompleted on: {f:completed_on}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your applicant data protection requests details from {company}"
  },
  "kind": "email",
  "title": "Send: applicant data protection requests",
  "module_key": "crm"
 },
 {
  "key": "send_due_diligence_checks",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your grantee due diligence with us:\n\nOrganisation: {f:organisation}\nCheck: {f:check_type}\nChecked on: {f:checked_on}\nRisk score: {f:risk_score}\nCleared: {f:cleared}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your grantee due diligence details from {company}"
  },
  "kind": "email",
  "title": "Send: grantee due diligence",
  "module_key": "crm"
 },
 {
  "key": "send_grant_agreement_conditions",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your grant agreements and conditions with us:\n\nGrantee: {f:grantee}\nGrant type: {f:grant_type}\nGrant value: {f:grant_value}\nSpecial conditions: {f:conditions}\nSigned on: {f:signed_on}\nEnds on: {f:ends_on}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your grant agreements and conditions details from {company}"
  },
  "kind": "email",
  "title": "Send: grant agreements and conditions",
  "module_key": "crm"
 },
 {
  "key": "send_grant_applications_pipeline",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your grant applications pipeline with us:\n\nApplicant organisation: {f:applicant_organisation}\nProgramme area: {f:programme_area}\nStage: {f:stage}\nAmount requested: {f:amount_requested}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your grant applications pipeline details from {company}"
  },
  "kind": "email",
  "title": "Send: grant applications pipeline",
  "module_key": "crm"
 },
 {
  "key": "send_grant_payments",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your grant payments with us:\n\nGrantee: {f:grantee}\nPaid on: {f:paid_on}\nTranche: {f:tranche}\nAmount: {f:amount}\nConditions met: {f:conditions_met}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your grant payments details from {company}"
  },
  "kind": "email",
  "title": "Send: grant payments",
  "module_key": "crm"
 },
 {
  "key": "send_grantee_reporting",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your grantee reporting with us:\n\nGrantee: {f:grantee}\nReport due: {f:report_due}\nBeneficiaries reached: {f:beneficiaries_reached}\nReceived: {f:received}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your grantee reporting details from {company}"
  },
  "kind": "email",
  "title": "Send: grantee reporting",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'research_foundations' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('nonprofit_24.charities_foundations.research_foundations')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
 {
  "key": "invoice_sent",
  "body": {
   "body": "Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.",
   "subject": "Invoice {invoice_no} from {company}"
  },
  "kind": "email",
  "title": "Invoice sent",
  "module_key": "accounting"
 },
 {
  "key": "receipt",
  "body": {
   "body": "Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.",
   "subject": "Thank you, payment received"
  },
  "kind": "email",
  "title": "Payment receipt",
  "module_key": "accounting"
 },
 {
  "key": "reminder_1",
  "body": {
   "body": "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.",
   "subject": "Reminder: invoice {invoice_no} is due"
  },
  "kind": "email",
  "title": "Payment reminder (friendly)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_2",
  "body": {
   "body": "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.",
   "subject": "Invoice {invoice_no} is now overdue"
  },
  "kind": "email",
  "title": "Payment reminder (overdue)",
  "module_key": "accounting"
 },
 {
  "key": "reminder_final",
  "body": {
   "body": "Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.",
   "subject": "Final notice: invoice {invoice_no}"
  },
  "kind": "email",
  "title": "Final notice",
  "module_key": "accounting"
 },
 {
  "key": "common",
  "body": {
   "replies": [
    "Thanks, I am looking into this now.",
    "Could you send your donation number so I can check?",
    "Sorry for the trouble. Here is what we will do: ...",
    "Glad that is sorted. Anything else?"
   ]
  },
  "kind": "canned",
  "title": "Saved replies",
  "module_key": "chat"
 },
 {
  "key": "trade_faq",
  "body": {
   "replies": [
    "Who can apply? Researchers at [your eligible institutions / countries]. Full rules are in each call.",
    "Do you fund early-career researchers? [Yes, through your scheme]. See the call for details.",
    "Can you fund overheads? Our policy on indirect costs is at [your link].",
    "How is review done? Proposals go to [your review process]. Conflicts of interest are declared.",
    "Who owns the results? Our terms on data and publication are at [your link]. We support open publication where possible."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "auto_reply",
  "body": {
   "body": "Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."
  },
  "kind": "sms",
  "title": "Out-of-hours reply",
  "module_key": "chat"
 },
 {
  "key": "renewal_due",
  "body": {
   "body": "Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.",
   "subject": "Your agreement renews on {renewal_date}"
  },
  "kind": "email",
  "title": "Renewal coming up",
  "module_key": "contracts"
 },
 {
  "key": "birthday",
  "body": {
   "body": "Hello {name},\n\nEveryone at {company} wishes you a happy birthday.",
   "subject": "Happy birthday from {company}"
  },
  "kind": "email",
  "title": "Birthday greeting",
  "module_key": "crm"
 },
 {
  "key": "review_ask",
  "body": {
   "body": "Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot.",
   "subject": "How did we do?"
  },
  "kind": "email",
  "title": "Ask for a review",
  "module_key": "crm"
 },
 {
  "key": "thank_you",
  "body": {
   "body": "Hello {name},\n\nThank you for your donation. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Donation",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor academic and independent researchers. Get open calls, eligibility and deadlines in one email, and ask about fit before you apply.\n\nWhat you get with us:\n- Focused calls: Each call states the questions we want answered in [your research area].\n- Early fit check: Send a short abstract and we tell you if it fits before you write the full proposal.\n- Published review timelines: Decision dates are set at launch so you can plan your project.\n- Reviewer feedback: Unsuccessful applicants get review comments.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Fund your next study in [your research area]"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Dear {name},\n\nThank you for supporting {company}. Here is what your gift makes possible, and how to change how you hear from us.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Donor",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last donation. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Donor",
  "module_key": "crm"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: thanks to supporters like you, {impact} this month."
  },
  "kind": "sms",
  "title": "Impact update",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thank you {name} for your gift to {company}. It makes a real difference."
  },
  "kind": "sms",
  "title": "Donation thank you",
  "module_key": "crm"
 },
 {
  "key": "first_touch",
  "body": {
   "body": "Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?",
   "subject": "A quick idea for {lead_company}"
  },
  "kind": "email",
  "title": "First touch to a lead",
  "module_key": "discovery"
 },
 {
  "key": "follow_up",
  "body": {
   "body": "Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.",
   "subject": "Following up"
  },
  "kind": "email",
  "title": "Lead follow-up",
  "module_key": "discovery"
 },
 {
  "key": "newsletter",
  "body": {
   "body": "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon.",
   "subject": "News from {company} this month"
  },
  "kind": "email",
  "title": "Monthly newsletter",
  "module_key": "marketing"
 },
 {
  "key": "offer",
  "body": {
   "body": "Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}.",
   "subject": "{offer_title} at {company}"
  },
  "kind": "email",
  "title": "Seasonal offer",
  "module_key": "marketing"
 },
 {
  "key": "offer_sms",
  "body": {
   "body": "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."
  },
  "kind": "sms",
  "title": "Offer text",
  "module_key": "marketing"
 },
 {
  "key": "quote_follow",
  "body": {
   "body": "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need.",
   "subject": "Any questions about your quote?"
  },
  "kind": "email",
  "title": "Quote follow-up",
  "module_key": "revenue"
 },
 {
  "key": "quote_sent",
  "body": {
   "body": "Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead.",
   "subject": "Your quote from {company}"
  },
  "kind": "email",
  "title": "Quote sent",
  "module_key": "revenue"
 },
 {
  "key": "confirmed",
  "body": {
   "body": "Hello {name},\n\nYour donation is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your donation is booked for {date}"
  },
  "kind": "email",
  "title": "Booking confirmed",
  "module_key": "scheduler"
 },
 {
  "key": "no_show",
  "body": {
   "body": "Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?",
   "subject": "We missed you today"
  },
  "kind": "email",
  "title": "Missed booking",
  "module_key": "scheduler"
 },
 {
  "key": "recall",
  "body": {
   "body": "Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}",
   "subject": "Time to book your next {service}"
  },
  "kind": "email",
  "title": "Time to book again",
  "module_key": "scheduler"
 },
 {
  "key": "reminder",
  "body": {
   "body": "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}",
   "subject": "Reminder: {service} on {date}"
  },
  "kind": "email",
  "title": "Appointment reminder email",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_24h",
  "body": {
   "body": "Reminder: your donation with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
  },
  "kind": "sms",
  "title": "Reminder 24 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_2h",
  "body": {
   "body": "See you at {time} today at {company}."
  },
  "kind": "sms",
  "title": "Reminder 2 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "send_funded_studies",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your funded studies with us:\n\nStudy: {f:study}\nInstitution: {f:institution}\nStart date: {f:start_date}\nAward amount: {f:award_amount}\nDuration months: {f:duration_months}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your funded studies details from {company}"
  },
  "kind": "email",
  "title": "Send: funded studies",
  "module_key": "crm"
 },
 {
  "key": "send_milestone_reports",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your milestone reports with us:\n\nStudy: {f:study}\nMilestone: {f:milestone}\nDue date: {f:due_date}\nPercent complete: {f:percent_complete}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your milestone reports details from {company}"
  },
  "kind": "email",
  "title": "Send: milestone reports",
  "module_key": "crm"
 },
 {
  "key": "send_misconduct_allegations",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your research misconduct allegations with us:\n\nGrantee: {f:grantee}\nAllegation: {f:allegation}\nReceived: {f:received}\nFunds at risk: {f:funds_at_risk}\nSubstantiated: {f:substantiated}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your research misconduct allegations details from {company}"
  },
  "kind": "email",
  "title": "Send: research misconduct allegations",
  "module_key": "crm"
 },
 {
  "key": "send_research_grant_agreements",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your research grant agreements with us:\n\nInstitution: {f:institution}\nAward type: {f:award_type}\nAward value: {f:award_value}\nOpen access condition: {f:open_access_condition}\nStart date: {f:starts_on}\nEnd date: {f:ends_on}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your research grant agreements details from {company}"
  },
  "kind": "email",
  "title": "Send: research grant agreements",
  "module_key": "crm"
 },
 {
  "key": "send_research_proposals",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your research proposals with us:\n\nPrincipal investigator: {f:principal_investigator}\nTitle: {f:title}\nPanel date: {f:panel_date}\nBudget requested: {f:budget_requested}\nPeer review score: {f:peer_review_score}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your research proposals details from {company}"
  },
  "kind": "email",
  "title": "Send: research proposals",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok