select 'corporate_pr' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('marketing_17.public_relations.corporate_pr')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "Could you send your order number so I can check?",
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
    "Can you guarantee coverage? No. Journalists decide what to run. We improve the odds with good stories and the right contacts.",
    "Do we need big news? No. Expertise and useful comment often get coverage too.",
    "How do you charge? [Your fee model].",
    "How fast can you start? Usually within [your typical start time]."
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
  "key": "send_awards_entries",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your awards entries with us:\n\nAward: {f:award}\nDeadline: {f:deadline}\nEntry fee: {f:entry_fee}\nCategory: {f:category}\nShortlisted: {f:shortlisted}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your awards entries details from {company}"
  },
  "kind": "email",
  "title": "Send: awards entries",
  "module_key": "crm"
 },
 {
  "key": "send_case_study_photo_consent",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your case study and photo consent with us:\n\nPerson: {f:person}\nOrganisation: {f:organisation}\nConsent for: {f:consent_for}\nSigned on: {f:signed_on}\nExpires on: {f:expires_on}\nUses so far: {f:uses}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your case study and photo consent details from {company}"
  },
  "kind": "email",
  "title": "Send: case study and photo consent",
  "module_key": "crm"
 },
 {
  "key": "send_coverage_reports",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your coverage reports with us:\n\nPeriod: {f:period}\nSent on: {f:sent_on}\nSpend reported: {f:spend}\nClient feedback: {f:feedback}\nKPI hit: {f:kpi_hit}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your coverage reports details from {company}"
  },
  "kind": "email",
  "title": "Send: coverage reports",
  "module_key": "crm"
 },
 {
  "key": "send_pr_retainer_agreements",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your pr retainer agreements with us:\n\nClient: {f:client}\nScope: {f:scope}\nHours per month: {f:hours_per_month}\nNotice (months): {f:notice_months}\nRenewal date: {f:renewal_date}\nMonthly fee: {f:monthly_fee}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your pr retainer agreements details from {company}"
  },
  "kind": "email",
  "title": "Send: pr retainer agreements",
  "module_key": "crm"
 },
 {
  "key": "send_press_releases",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your press releases with us:\n\nHeadline: {f:headline}\nRelease date: {f:release_date}\nOutlets sent: {f:outlets_sent}\nEmbargo: {f:embargo}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your press releases details from {company}"
  },
  "kind": "email",
  "title": "Send: press releases",
  "module_key": "crm"
 },
 {
  "key": "send_release_approvals",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your release approvals with us:\n\nRelease: {f:release}\nEmbargo date: {f:embargo}\nApprovers: {f:approvers}\nLegal signed off: {f:legal_signed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your release approvals details from {company}"
  },
  "kind": "email",
  "title": "Send: release approvals",
  "module_key": "crm"
 },
 {
  "key": "send_spokesperson_briefings",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your spokesperson briefings with us:\n\nSpokesperson: {f:spokesperson}\nOutlet: {f:outlet}\nInterview date: {f:interview_date}\nKey messages: {f:key_messages}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your spokesperson briefings details from {company}"
  },
  "kind": "email",
  "title": "Send: spokesperson briefings",
  "module_key": "crm"
 },
 {
  "key": "thank_you",
  "body": {
   "body": "Hello {name},\n\nThank you for your order. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Order",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor businesses with a story to tell and nobody telling it. Book a consultation and leave with story ideas you can use.\n\nWhat you get with us:\n- Stories found inside your business: We look for news in hires, contracts, milestones and expertise.\n- Leaders made visible: Profiles, comment pieces and speaking slots for your senior team.\n- Announcements handled: Releases, media lists and follow-up for company news.\n- Staff kept in the loop: Internal messages aligned with what you say outside.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Get your company known for what it actually does well"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Hello {name},\n\nThank you for choosing {company}. Our kick-off agenda, the brief template and your project lead are attached.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Client",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last order. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Client",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thanks for your order with {company}, {name}. Reply here if you need anything."
  },
  "kind": "sms",
  "title": "Thank-you text",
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
  "key": "approval",
  "body": {
   "body": "{company}: {deliverable} is ready for your approval. Please reply by {date}."
  },
  "kind": "sms",
  "title": "Approval needed",
  "module_key": "projects"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: round {round} of {deliverable} is ready. Please send comments by {date}."
  },
  "kind": "sms",
  "title": "Feedback round",
  "module_key": "projects"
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
   "body": "Hello {name},\n\nYour order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your order is booked for {date}"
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
   "body": "Reminder: your order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "cancel",
  "body": {
   "body": "Hello {name},\n\nYour {plan} plan ends on {end_date}. We are sorry to see you go; reply to tell us why if you have a moment.",
   "subject": "Your plan has been cancelled"
  },
  "kind": "email",
  "title": "Cancellation confirmed",
  "module_key": "subscriptions"
 },
 {
  "key": "failed",
  "body": {
   "body": "Hello {name},\n\nYour payment for {plan} did not go through. Please update your card here: {link}",
   "subject": "We could not take your payment"
  },
  "kind": "email",
  "title": "Payment failed",
  "module_key": "subscriptions"
 },
 {
  "key": "plan_change",
  "body": {
   "body": "Hi {name},\n\nYour plan with {company} is now {plan} at {amount}.\n\nThank you for staying with us.",
   "subject": "Your {company} plan has changed"
  },
  "kind": "email",
  "title": "Plan changed",
  "module_key": "subscriptions"
 },
 {
  "key": "renewal",
  "body": {
   "body": "Hello {name},\n\nYour {plan} plan renews on {renewal_date} for {amount}. No action needed.",
   "subject": "Your plan renews on {renewal_date}"
  },
  "kind": "email",
  "title": "Renewal notice",
  "module_key": "subscriptions"
 },
 {
  "key": "trial_ending",
  "body": {
   "body": "Hi {name},\n\nYour trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep it.\n\nIf you would rather not continue, you can cancel before then.",
   "subject": "Your trial ends on {end_date}"
  },
  "kind": "email",
  "title": "Trial ending",
  "module_key": "subscriptions"
 }
]$tpl$::jsonb) e) ok
union all
select 'government_relations' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('marketing_17.public_relations.government_relations')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "Could you send your order number so I can check?",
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
    "Is this lobbying? It can be. We follow [your lobbying register and disclosure rules] and are open about who we represent.",
    "Can you guarantee an outcome? No. Decisions rest with officials. We make sure your case is heard clearly.",
    "Do you work with associations? Yes, and with single businesses.",
    "Is the briefing confidential? Yes."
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
   "body": "Hello {name},\n\nThank you for your order. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Order",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor businesses and associations affected by new rules, planning or public spending. Book a confidential briefing on how to engage officials properly.\n\nWhat you get with us:\n- Policy monitoring: Consultations, bills and rule changes that affect your sector, tracked and summarised.\n- Who decides, mapped: Officials, committees and advisers relevant to your issue.\n- Evidence-based submissions: Consultation responses and briefings built on your data and real impact.\n- Engagement within the rules: All contact follows [your lobbying register and disclosure rules].\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Get your voice heard before decisions are made"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Hello {name},\n\nThank you for choosing {company}. Our kick-off agenda, the brief template and your project lead are attached.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Client",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last order. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Client",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thanks for your order with {company}, {name}. Reply here if you need anything."
  },
  "kind": "sms",
  "title": "Thank-you text",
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
  "key": "approval",
  "body": {
   "body": "{company}: {deliverable} is ready for your approval. Please reply by {date}."
  },
  "kind": "sms",
  "title": "Approval needed",
  "module_key": "projects"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: round {round} of {deliverable} is ready. Please send comments by {date}."
  },
  "kind": "sms",
  "title": "Feedback round",
  "module_key": "projects"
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
   "body": "Hello {name},\n\nYour order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your order is booked for {date}"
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
   "body": "Reminder: your order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "cancel",
  "body": {
   "body": "Hello {name},\n\nYour {plan} plan ends on {end_date}. We are sorry to see you go; reply to tell us why if you have a moment.",
   "subject": "Your plan has been cancelled"
  },
  "kind": "email",
  "title": "Cancellation confirmed",
  "module_key": "subscriptions"
 },
 {
  "key": "failed",
  "body": {
   "body": "Hello {name},\n\nYour payment for {plan} did not go through. Please update your card here: {link}",
   "subject": "We could not take your payment"
  },
  "kind": "email",
  "title": "Payment failed",
  "module_key": "subscriptions"
 },
 {
  "key": "plan_change",
  "body": {
   "body": "Hi {name},\n\nYour plan with {company} is now {plan} at {amount}.\n\nThank you for staying with us.",
   "subject": "Your {company} plan has changed"
  },
  "kind": "email",
  "title": "Plan changed",
  "module_key": "subscriptions"
 },
 {
  "key": "renewal",
  "body": {
   "body": "Hello {name},\n\nYour {plan} plan renews on {renewal_date} for {amount}. No action needed.",
   "subject": "Your plan renews on {renewal_date}"
  },
  "kind": "email",
  "title": "Renewal notice",
  "module_key": "subscriptions"
 },
 {
  "key": "trial_ending",
  "body": {
   "body": "Hi {name},\n\nYour trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep it.\n\nIf you would rather not continue, you can cancel before then.",
   "subject": "Your trial ends on {end_date}"
  },
  "kind": "email",
  "title": "Trial ending",
  "module_key": "subscriptions"
 },
 {
  "key": "send_bill_tracker",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your bill tracker with us:\n\nBill name: {f:bill_name}\nStage: {f:stage}\nImpact score: {f:impact_score}\nPosition: {f:position}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your bill tracker details from {company}"
  },
  "kind": "email",
  "title": "Send: bill tracker",
  "module_key": "crm"
 },
 {
  "key": "send_gifts_and_hospitality",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your gifts and hospitality with us:\n\nOfficial: {f:official}\nDescription: {f:description}\nValue: {f:value}\nApproved: {f:approved}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your gifts and hospitality details from {company}"
  },
  "kind": "email",
  "title": "Send: gifts and hospitality",
  "module_key": "crm"
 },
 {
  "key": "send_lobbying_disclosures",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your lobbying disclosures with us:\n\nPeriod: {f:period}\nSpend reported: {f:spend_reported}\nRegister: {f:register}\nFiled: {f:filed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your lobbying disclosures details from {company}"
  },
  "kind": "email",
  "title": "Send: lobbying disclosures",
  "module_key": "crm"
 },
 {
  "key": "send_lobbying_engagement_letters",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your client lobbying engagement letters with us:\n\nClient: {f:client}\nIssues covered: {f:issues}\nClient disclosed on register: {f:register_disclosure}\nNo success fee clause: {f:success_fee_banned}\nSigned on: {f:signed_on}\nMonthly fee: {f:monthly_fee}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your client lobbying engagement letters details from {company}"
  },
  "kind": "email",
  "title": "Send: client lobbying engagement letters",
  "module_key": "crm"
 },
 {
  "key": "send_lobbyist_registrations",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your lobbyist registrations with us:\n\nLobbyist: {f:lobbyist}\nRegister: {f:register}\nRenewal due: {f:renewal_due}\nCode of conduct signed: {f:code_signed}\nFee: {f:fee}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your lobbyist registrations details from {company}"
  },
  "kind": "email",
  "title": "Send: lobbyist registrations",
  "module_key": "crm"
 },
 {
  "key": "send_political_contributions",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your political contributions with us:\n\nRecipient: {f:recipient}\nGiven on: {f:given_on}\nAmount: {f:amount}\nDeclared: {f:declared}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your political contributions details from {company}"
  },
  "kind": "email",
  "title": "Send: political contributions",
  "module_key": "crm"
 },
 {
  "key": "send_revolving_door_checks",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your revolving door checks with us:\n\nPerson: {f:person}\nFormer role: {f:former_role}\nCooling off (months): {f:cooling_months}\nCleared: {f:cleared}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your revolving door checks details from {company}"
  },
  "kind": "email",
  "title": "Send: revolving door checks",
  "module_key": "crm"
 },
 {
  "key": "send_stakeholder_map",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your stakeholder map with us:\n\nOfficial: {f:official}\nOffice: {f:office}\nInfluence score: {f:influence_score}\nStance: {f:stance}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your stakeholder map details from {company}"
  },
  "kind": "email",
  "title": "Send: stakeholder map",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'reputation_management' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('marketing_17.public_relations.reputation_management')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "Could you send your order number so I can check?",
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
    "Can you delete bad reviews? Only platforms can remove reviews, and only if they break the platform's rules. We never post fake reviews.",
    "Is buying reviews allowed? No, and we never do it.",
    "How long does it take? Usually [your typical timeframe] to see a change.",
    "How do you charge? [Your fee model]."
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
   "body": "Hello {name},\n\nThank you for your order. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Order",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor businesses losing customers to a few bad reviews or old search results. Get an audit of what buyers see when they search you.\n\nWhat you get with us:\n- More reviews from happy customers: A simple, compliant request process after each job or order.\n- Replies that show you care: Calm, professional responses to every review, good or bad.\n- Search results improved: Strong profiles and fresh content so accurate results rank higher.\n- Mentions monitored: Alerts when you are mentioned so you can respond quickly.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Make your reviews and search results match your real work"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Hello {name},\n\nThank you for choosing {company}. Our kick-off agenda, the brief template and your project lead are attached.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Client",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last order. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Client",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thanks for your order with {company}, {name}. Reply here if you need anything."
  },
  "kind": "sms",
  "title": "Thank-you text",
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
  "key": "approval",
  "body": {
   "body": "{company}: {deliverable} is ready for your approval. Please reply by {date}."
  },
  "kind": "sms",
  "title": "Approval needed",
  "module_key": "projects"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: round {round} of {deliverable} is ready. Please send comments by {date}."
  },
  "kind": "sms",
  "title": "Feedback round",
  "module_key": "projects"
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
   "body": "Hello {name},\n\nYour order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your order is booked for {date}"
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
   "body": "Reminder: your order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "cancel",
  "body": {
   "body": "Hello {name},\n\nYour {plan} plan ends on {end_date}. We are sorry to see you go; reply to tell us why if you have a moment.",
   "subject": "Your plan has been cancelled"
  },
  "kind": "email",
  "title": "Cancellation confirmed",
  "module_key": "subscriptions"
 },
 {
  "key": "failed",
  "body": {
   "body": "Hello {name},\n\nYour payment for {plan} did not go through. Please update your card here: {link}",
   "subject": "We could not take your payment"
  },
  "kind": "email",
  "title": "Payment failed",
  "module_key": "subscriptions"
 },
 {
  "key": "plan_change",
  "body": {
   "body": "Hi {name},\n\nYour plan with {company} is now {plan} at {amount}.\n\nThank you for staying with us.",
   "subject": "Your {company} plan has changed"
  },
  "kind": "email",
  "title": "Plan changed",
  "module_key": "subscriptions"
 },
 {
  "key": "renewal",
  "body": {
   "body": "Hello {name},\n\nYour {plan} plan renews on {renewal_date} for {amount}. No action needed.",
   "subject": "Your plan renews on {renewal_date}"
  },
  "kind": "email",
  "title": "Renewal notice",
  "module_key": "subscriptions"
 },
 {
  "key": "trial_ending",
  "body": {
   "body": "Hi {name},\n\nYour trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep it.\n\nIf you would rather not continue, you can cancel before then.",
   "subject": "Your trial ends on {end_date}"
  },
  "kind": "email",
  "title": "Trial ending",
  "module_key": "subscriptions"
 },
 {
  "key": "send_reputation_score",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your reputation score with us:\n\nMonth: {f:month}\nScore: {f:score}\nPositive sentiment (%): {f:sentiment_positive_pct}\nDrivers: {f:drivers}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your reputation score details from {company}"
  },
  "kind": "email",
  "title": "Send: reputation score",
  "module_key": "crm"
 },
 {
  "key": "send_takedown_and_removal_requests",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your takedown and removal requests with us:\n\nURL: {f:url}\nBasis: {f:basis}\nDays to outcome: {f:days}\nRemoved: {f:removed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your takedown and removal requests details from {company}"
  },
  "kind": "email",
  "title": "Send: takedown and removal requests",
  "module_key": "crm"
 },
 {
  "key": "send_takedown_authority_agreements",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your client agreements and takedown authority with us:\n\nClient: {f:client}\nScope: {f:scope}\nWritten authority to act: {f:authority_to_act}\nSigned on: {f:signed_on}\nMonthly fee: {f:monthly_fee}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your client agreements and takedown authority details from {company}"
  },
  "kind": "email",
  "title": "Send: client agreements and takedown authority",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'media_relations' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('marketing_17.public_relations.media_relations')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "Could you send your order number so I can check?",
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
    "Can you promise coverage? No. Journalists choose. We give your story the best chance.",
    "What makes a good story? Something new, useful or surprising for that outlet's readers. The review tells you if yours fits.",
    "Local or national? Both, depending on the story.",
    "How do you charge? [Your fee model, for example per campaign or a monthly retainer]."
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
   "body": "Hello {name},\n\nThank you for your order. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Order",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor businesses with news, expertise or a story that deserves coverage. Send your idea and get an honest review of its press chances, free.\n\nWhat you get with us:\n- Story sharpened first: We find the angle a journalist would care about, not the one the business likes.\n- Pitched to the right person: Targeted to journalists who cover your topic, not a mass list.\n- Ready for comment requests: We set you up to respond quickly to journalists seeking expert comment.\n- Coverage tracked: Every piece logged with links and reach.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Press coverage that makes buyers trust you"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Hello {name},\n\nThank you for choosing {company}. Our kick-off agenda, the brief template and your project lead are attached.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Client",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last order. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Client",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thanks for your order with {company}, {name}. Reply here if you need anything."
  },
  "kind": "sms",
  "title": "Thank-you text",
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
  "key": "approval",
  "body": {
   "body": "{company}: {deliverable} is ready for your approval. Please reply by {date}."
  },
  "kind": "sms",
  "title": "Approval needed",
  "module_key": "projects"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: round {round} of {deliverable} is ready. Please send comments by {date}."
  },
  "kind": "sms",
  "title": "Feedback round",
  "module_key": "projects"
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
   "body": "Hello {name},\n\nYour order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your order is booked for {date}"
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
   "body": "Reminder: your order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "cancel",
  "body": {
   "body": "Hello {name},\n\nYour {plan} plan ends on {end_date}. We are sorry to see you go; reply to tell us why if you have a moment.",
   "subject": "Your plan has been cancelled"
  },
  "kind": "email",
  "title": "Cancellation confirmed",
  "module_key": "subscriptions"
 },
 {
  "key": "failed",
  "body": {
   "body": "Hello {name},\n\nYour payment for {plan} did not go through. Please update your card here: {link}",
   "subject": "We could not take your payment"
  },
  "kind": "email",
  "title": "Payment failed",
  "module_key": "subscriptions"
 },
 {
  "key": "plan_change",
  "body": {
   "body": "Hi {name},\n\nYour plan with {company} is now {plan} at {amount}.\n\nThank you for staying with us.",
   "subject": "Your {company} plan has changed"
  },
  "kind": "email",
  "title": "Plan changed",
  "module_key": "subscriptions"
 },
 {
  "key": "renewal",
  "body": {
   "body": "Hello {name},\n\nYour {plan} plan renews on {renewal_date} for {amount}. No action needed.",
   "subject": "Your plan renews on {renewal_date}"
  },
  "kind": "email",
  "title": "Renewal notice",
  "module_key": "subscriptions"
 },
 {
  "key": "trial_ending",
  "body": {
   "body": "Hi {name},\n\nYour trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep it.\n\nIf you would rather not continue, you can cancel before then.",
   "subject": "Your trial ends on {end_date}"
  },
  "kind": "email",
  "title": "Trial ending",
  "module_key": "subscriptions"
 },
 {
  "key": "send_corrections_requests",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your corrections requests with us:\n\nOutlet: {f:outlet}\nError: {f:error}\nDays to correct: {f:days_to_correct}\nCorrected: {f:corrected}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your corrections requests details from {company}"
  },
  "kind": "email",
  "title": "Send: corrections requests",
  "module_key": "crm"
 },
 {
  "key": "send_interview_requests",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your interview requests with us:\n\nOutlet: {f:outlet}\nFormat: {f:format}\nRequested for: {f:requested_for}\nLength (minutes): {f:length_minutes}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your interview requests details from {company}"
  },
  "kind": "email",
  "title": "Send: interview requests",
  "module_key": "crm"
 },
 {
  "key": "send_journalist_data",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your journalist data with us:\n\nDataset: {f:dataset}\nLawful basis: {f:lawful_basis}\nRecords held: {f:records_held}\nRetention (months): {f:retention_months}\nDPIA done: {f:dpia_done}\nBreach reported: {f:breach_reported}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your journalist data details from {company}"
  },
  "kind": "email",
  "title": "Send: journalist data",
  "module_key": "crm"
 },
 {
  "key": "send_media_list",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your media list with us:\n\nJournalist: {f:journalist}\nOutlet: {f:outlet}\nArticles written: {f:articles_written}\nRelationship: {f:relationship}\nBeat: {f:beat}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your media list details from {company}"
  },
  "kind": "email",
  "title": "Send: media list",
  "module_key": "crm"
 },
 {
  "key": "send_media_relations_retainers",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your agency retainer agreements with us:\n\nClient: {f:client}\nModel: {f:model}\nCoverage target per month: {f:coverage_target}\nRenewal date: {f:renewal_date}\nMonthly fee: {f:monthly_fee}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your agency retainer agreements details from {company}"
  },
  "kind": "email",
  "title": "Send: agency retainer agreements",
  "module_key": "crm"
 },
 {
  "key": "send_pitch_tracker",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your pitch tracker with us:\n\nStory angle: {f:story_angle}\nJournalists pitched: {f:journalists_pitched}\nResponses: {f:responses}\nCoverage won: {f:coverage_won}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your pitch tracker details from {company}"
  },
  "kind": "email",
  "title": "Send: pitch tracker",
  "module_key": "crm"
 },
 {
  "key": "send_press_events",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your press events with us:\n\nEvent name: {f:event_name}\nEvent date: {f:event_date}\nJournalists attended: {f:journalists_attended}\nCoverage pieces: {f:coverage_pieces}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your press events details from {company}"
  },
  "kind": "email",
  "title": "Send: press events",
  "module_key": "crm"
 },
 {
  "key": "send_spokesperson_releases",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your spokesperson and case study releases with us:\n\nPerson: {f:person}\nRelease: {f:release}\nSigned on: {f:signed_on}\nJournalists may contact directly: {f:may_be_contacted}\nOutlets used: {f:outlets}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your spokesperson and case study releases details from {company}"
  },
  "kind": "email",
  "title": "Send: spokesperson and case study releases",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'crisis_communications' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('marketing_17.public_relations.crisis_communications')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "Could you send your order number so I can check?",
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
    "Is this confidential? Yes. What you tell us stays private under [your confidentiality terms].",
    "Do you give legal advice? No. We work alongside your lawyer on anything legal.",
    "What if it is out of hours? [Your out-of-hours arrangements].",
    "Can we prepare before a crisis? Yes. A preparedness plan and drills are the best time to start."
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
   "body": "Hello {name},\n\nThank you for your order. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Order",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor businesses facing an incident, viral complaint or press enquiry, or planning for one. Request a callback and speak to someone [within your urgent response time].\n\nWhat you get with us:\n- A holding statement fast: We help you say something accurate and human quickly, without admitting what is not yet known.\n- One spokesperson, one message: We prepare your spokesperson and keep staff messages consistent.\n- Media and social handled: Press enquiries and online comments managed and logged.\n- Plans for next time: Afterwards we build a crisis plan and run practice drills.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Calm, clear help when your business is in the spotlight"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Hello {name},\n\nThank you for choosing {company}. Our kick-off agenda, the brief template and your project lead are attached.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Client",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last order. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Client",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thanks for your order with {company}, {name}. Reply here if you need anything."
  },
  "kind": "sms",
  "title": "Thank-you text",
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
  "key": "approval",
  "body": {
   "body": "{company}: {deliverable} is ready for your approval. Please reply by {date}."
  },
  "kind": "sms",
  "title": "Approval needed",
  "module_key": "projects"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: round {round} of {deliverable} is ready. Please send comments by {date}."
  },
  "kind": "sms",
  "title": "Feedback round",
  "module_key": "projects"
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
   "body": "Hello {name},\n\nYour order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your order is booked for {date}"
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
   "body": "Reminder: your order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "cancel",
  "body": {
   "body": "Hello {name},\n\nYour {plan} plan ends on {end_date}. We are sorry to see you go; reply to tell us why if you have a moment.",
   "subject": "Your plan has been cancelled"
  },
  "kind": "email",
  "title": "Cancellation confirmed",
  "module_key": "subscriptions"
 },
 {
  "key": "failed",
  "body": {
   "body": "Hello {name},\n\nYour payment for {plan} did not go through. Please update your card here: {link}",
   "subject": "We could not take your payment"
  },
  "kind": "email",
  "title": "Payment failed",
  "module_key": "subscriptions"
 },
 {
  "key": "plan_change",
  "body": {
   "body": "Hi {name},\n\nYour plan with {company} is now {plan} at {amount}.\n\nThank you for staying with us.",
   "subject": "Your {company} plan has changed"
  },
  "kind": "email",
  "title": "Plan changed",
  "module_key": "subscriptions"
 },
 {
  "key": "renewal",
  "body": {
   "body": "Hello {name},\n\nYour {plan} plan renews on {renewal_date} for {amount}. No action needed.",
   "subject": "Your plan renews on {renewal_date}"
  },
  "kind": "email",
  "title": "Renewal notice",
  "module_key": "subscriptions"
 },
 {
  "key": "trial_ending",
  "body": {
   "body": "Hi {name},\n\nYour trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep it.\n\nIf you would rather not continue, you can cancel before then.",
   "subject": "Your trial ends on {end_date}"
  },
  "kind": "email",
  "title": "Trial ending",
  "module_key": "subscriptions"
 },
 {
  "key": "send_crisis_on_call_retainers",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your crisis retainers and on call slas with us:\n\nClient: {f:client}\nResponse time (minutes): {f:response_minutes}\nCover: {f:cover}\nActivation day rate: {f:day_rate}\nRenewal date: {f:renewal_date}\nAnnual retainer: {f:annual_retainer}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your crisis retainers and on call slas details from {company}"
  },
  "kind": "email",
  "title": "Send: crisis retainers and on call slas",
  "module_key": "crm"
 },
 {
  "key": "send_crisis_simulations",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your crisis simulations with us:\n\nScenario: {f:scenario}\nRun on: {f:run_on}\nParticipants: {f:participants}\nGaps found: {f:gaps}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your crisis simulations details from {company}"
  },
  "kind": "email",
  "title": "Send: crisis simulations",
  "module_key": "crm"
 },
 {
  "key": "send_holding_statements",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your holding statements with us:\n\nStatement title: {f:statement_title}\nIssued at: {f:issued_at}\nVersion: {f:version}\nLegal approved: {f:legal_approved}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your holding statements details from {company}"
  },
  "kind": "email",
  "title": "Send: holding statements",
  "module_key": "crm"
 },
 {
  "key": "send_social_sentiment_monitoring",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your social sentiment monitoring with us:\n\nTop theme: {f:top_theme}\nDate: {f:date}\nMentions: {f:mentions}\nNegative mentions: {f:negative_mentions}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your social sentiment monitoring details from {company}"
  },
  "kind": "email",
  "title": "Send: social sentiment monitoring",
  "module_key": "crm"
 },
 {
  "key": "send_stakeholder_notifications",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your stakeholder notifications with us:\n\nMethod: {f:method}\nStakeholder: {f:stakeholder}\nNotified on: {f:notified_on}\nNotified count: {f:notified}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your stakeholder notifications details from {company}"
  },
  "kind": "email",
  "title": "Send: stakeholder notifications",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'public_affairs' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('marketing_17.public_relations.public_affairs')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "Could you send your order number so I can check?",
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
    "Is this the same as lobbying? It overlaps. All contact follows [your lobbying and disclosure rules].",
    "Can you guarantee approval? No. We help make your case and respond to concerns.",
    "How early should we start? As early as possible, ideally before plans are final.",
    "Is it confidential? Yes."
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
   "body": "Hello {name},\n\nThank you for your order. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Order",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor businesses facing a planning decision, local opposition or a public issue. Get a confidential assessment of stakeholders and options.\n\nWhat you get with us:\n- Stakeholders mapped: Residents, groups, councillors and officials who influence the decision.\n- Consultation run properly: Public events, letters and feedback that show you listened.\n- Local benefit made clear: Jobs, investment and community effects explained with your real figures.\n- Coalitions built: Supporters identified and given a way to speak up.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Win support from the community and officials who decide"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Hello {name},\n\nThank you for choosing {company}. Our kick-off agenda, the brief template and your project lead are attached.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Client",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last order. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Client",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thanks for your order with {company}, {name}. Reply here if you need anything."
  },
  "kind": "sms",
  "title": "Thank-you text",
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
  "key": "approval",
  "body": {
   "body": "{company}: {deliverable} is ready for your approval. Please reply by {date}."
  },
  "kind": "sms",
  "title": "Approval needed",
  "module_key": "projects"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: round {round} of {deliverable} is ready. Please send comments by {date}."
  },
  "kind": "sms",
  "title": "Feedback round",
  "module_key": "projects"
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
   "body": "Hello {name},\n\nYour order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your order is booked for {date}"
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
   "body": "Reminder: your order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "cancel",
  "body": {
   "body": "Hello {name},\n\nYour {plan} plan ends on {end_date}. We are sorry to see you go; reply to tell us why if you have a moment.",
   "subject": "Your plan has been cancelled"
  },
  "kind": "email",
  "title": "Cancellation confirmed",
  "module_key": "subscriptions"
 },
 {
  "key": "failed",
  "body": {
   "body": "Hello {name},\n\nYour payment for {plan} did not go through. Please update your card here: {link}",
   "subject": "We could not take your payment"
  },
  "kind": "email",
  "title": "Payment failed",
  "module_key": "subscriptions"
 },
 {
  "key": "plan_change",
  "body": {
   "body": "Hi {name},\n\nYour plan with {company} is now {plan} at {amount}.\n\nThank you for staying with us.",
   "subject": "Your {company} plan has changed"
  },
  "kind": "email",
  "title": "Plan changed",
  "module_key": "subscriptions"
 },
 {
  "key": "renewal",
  "body": {
   "body": "Hello {name},\n\nYour {plan} plan renews on {renewal_date} for {amount}. No action needed.",
   "subject": "Your plan renews on {renewal_date}"
  },
  "kind": "email",
  "title": "Renewal notice",
  "module_key": "subscriptions"
 },
 {
  "key": "trial_ending",
  "body": {
   "body": "Hi {name},\n\nYour trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep it.\n\nIf you would rather not continue, you can cancel before then.",
   "subject": "Your trial ends on {end_date}"
  },
  "kind": "email",
  "title": "Trial ending",
  "module_key": "subscriptions"
 },
 {
  "key": "send_campaign_spend",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your campaign spend with us:\n\nCampaign: {f:campaign}\nSpend: {f:spend}\nPeriod: {f:period}\nDeclared: {f:declared}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your campaign spend details from {company}"
  },
  "kind": "email",
  "title": "Send: campaign spend",
  "module_key": "crm"
 },
 {
  "key": "send_coalition_partners",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your coalition partners with us:\n\nOrganisation: {f:organisation}\nJoined on: {f:joined_on}\nMembers: {f:members}\nAligned: {f:aligned}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your coalition partners details from {company}"
  },
  "kind": "email",
  "title": "Send: coalition partners",
  "module_key": "crm"
 },
 {
  "key": "send_consultation_responses",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your consultation responses with us:\n\nConsultation: {f:consultation}\nBody: {f:body}\nDeadline: {f:deadline}\nPages: {f:pages}\nSubmitted: {f:submitted}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your consultation responses details from {company}"
  },
  "kind": "email",
  "title": "Send: consultation responses",
  "module_key": "crm"
 },
 {
  "key": "send_gifts_and_hospitality",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your gifts and hospitality with us:\n\nOfficial: {f:official}\nDescription: {f:description}\nValue: {f:value}\nApproved: {f:approved}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your gifts and hospitality details from {company}"
  },
  "kind": "email",
  "title": "Send: gifts and hospitality",
  "module_key": "crm"
 },
 {
  "key": "send_grassroots_campaigns",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your grassroots campaigns with us:\n\nCampaign: {f:campaign}\nSupporters signed: {f:supporters_signed}\nLetters sent: {f:letters_sent}\nTarget official: {f:target_official}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your grassroots campaigns details from {company}"
  },
  "kind": "email",
  "title": "Send: grassroots campaigns",
  "module_key": "crm"
 },
 {
  "key": "send_issue_tracker",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your issue tracker with us:\n\nIssue: {f:issue}\nPriority: {f:priority}\nStakeholders: {f:stakeholders}\nOwner: {f:owner}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your issue tracker details from {company}"
  },
  "kind": "email",
  "title": "Send: issue tracker",
  "module_key": "crm"
 },
 {
  "key": "send_public_affairs_engagements",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your client engagement agreements with us:\n\nClient: {f:client}\nScope: {f:scope}\nSigned on: {f:signed_on}\nRenewal date: {f:renewal_date}\nAnnual fee: {f:annual_fee}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your client engagement agreements details from {company}"
  },
  "kind": "email",
  "title": "Send: client engagement agreements",
  "module_key": "crm"
 },
 {
  "key": "send_supporter_data_consent",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your campaign supporter data consent with us:\n\nCampaign: {f:campaign}\nCapture: {f:capture}\nConsent wording version: {f:consent_wording}\nShared with client: {f:shared_with_client}\nSupporters: {f:supporters}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your campaign supporter data consent details from {company}"
  },
  "kind": "email",
  "title": "Send: campaign supporter data consent",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'investor_relations' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('marketing_17.public_relations.investor_relations')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "Could you send your order number so I can check?",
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
    "Do you give financial advice? No. We help communicate; financial and legal advice comes from your advisers.",
    "Do you work with private companies? Yes, for fundraising and shareholder updates.",
    "Is this confidential? Yes, under [your confidentiality terms].",
    "How do you charge? [Your fee model]."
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
   "body": "Hello {name},\n\nThank you for your order. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Order",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor founders, CFOs and boards raising money or reporting to shareholders. Book a confidential consultation on your investor communication.\n\nWhat you get with us:\n- A clear equity story: One narrative about strategy and progress, used in every update.\n- Results and update materials: Decks, letters and Q&A prepared on a set calendar.\n- Meetings organised: Investor meetings, roadshows and shareholder events planned and briefed.\n- Disclosure discipline: Materials checked against [your disclosure and market rules] with your advisers.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Clear, consistent updates your investors trust"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Hello {name},\n\nThank you for choosing {company}. Our kick-off agenda, the brief template and your project lead are attached.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Client",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last order. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Client",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thanks for your order with {company}, {name}. Reply here if you need anything."
  },
  "kind": "sms",
  "title": "Thank-you text",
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
  "key": "approval",
  "body": {
   "body": "{company}: {deliverable} is ready for your approval. Please reply by {date}."
  },
  "kind": "sms",
  "title": "Approval needed",
  "module_key": "projects"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: round {round} of {deliverable} is ready. Please send comments by {date}."
  },
  "kind": "sms",
  "title": "Feedback round",
  "module_key": "projects"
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
   "body": "Hello {name},\n\nYour order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your order is booked for {date}"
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
   "body": "Reminder: your order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "cancel",
  "body": {
   "body": "Hello {name},\n\nYour {plan} plan ends on {end_date}. We are sorry to see you go; reply to tell us why if you have a moment.",
   "subject": "Your plan has been cancelled"
  },
  "kind": "email",
  "title": "Cancellation confirmed",
  "module_key": "subscriptions"
 },
 {
  "key": "failed",
  "body": {
   "body": "Hello {name},\n\nYour payment for {plan} did not go through. Please update your card here: {link}",
   "subject": "We could not take your payment"
  },
  "kind": "email",
  "title": "Payment failed",
  "module_key": "subscriptions"
 },
 {
  "key": "plan_change",
  "body": {
   "body": "Hi {name},\n\nYour plan with {company} is now {plan} at {amount}.\n\nThank you for staying with us.",
   "subject": "Your {company} plan has changed"
  },
  "kind": "email",
  "title": "Plan changed",
  "module_key": "subscriptions"
 },
 {
  "key": "renewal",
  "body": {
   "body": "Hello {name},\n\nYour {plan} plan renews on {renewal_date} for {amount}. No action needed.",
   "subject": "Your plan renews on {renewal_date}"
  },
  "kind": "email",
  "title": "Renewal notice",
  "module_key": "subscriptions"
 },
 {
  "key": "trial_ending",
  "body": {
   "body": "Hi {name},\n\nYour trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep it.\n\nIf you would rather not continue, you can cancel before then.",
   "subject": "Your trial ends on {end_date}"
  },
  "kind": "email",
  "title": "Trial ending",
  "module_key": "subscriptions"
 },
 {
  "key": "send_analyst_consensus",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your analyst consensus with us:\n\nAnalyst firm: {f:analyst_firm}\nRating: {f:rating}\nTarget price: {f:target_price}\nEPS estimate: {f:eps_estimate}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your analyst consensus details from {company}"
  },
  "kind": "email",
  "title": "Send: analyst consensus",
  "module_key": "crm"
 },
 {
  "key": "send_closed_periods",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your closed periods with us:\n\nPeriod: {f:period}\nStarts on: {f:starts_on}\nDays: {f:days}\nDealing requests: {f:dealing_requests}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your closed periods details from {company}"
  },
  "kind": "email",
  "title": "Send: closed periods",
  "module_key": "crm"
 },
 {
  "key": "send_disclosure_committee",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your disclosure committee with us:\n\nMatter: {f:matter}\nAnnounced on: {f:announced_on}\nMembers present: {f:members}\nPrice sensitive: {f:price_sensitive}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your disclosure committee details from {company}"
  },
  "kind": "email",
  "title": "Send: disclosure committee",
  "module_key": "crm"
 },
 {
  "key": "send_earnings_calendar",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your earnings calendar with us:\n\nEvent: {f:event}\nEvent date: {f:event_date}\nAttendees: {f:attendees}\nWebcast: {f:webcast}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your earnings calendar details from {company}"
  },
  "kind": "email",
  "title": "Send: earnings calendar",
  "module_key": "crm"
 },
 {
  "key": "send_insider_lists",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your insider lists with us:\n\nProject: {f:project}\nOpened on: {f:opened_on}\nInsiders: {f:insiders}\nClosed: {f:closed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your insider lists details from {company}"
  },
  "kind": "email",
  "title": "Send: insider lists",
  "module_key": "crm"
 },
 {
  "key": "send_investor_contact_consent",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your investor contact data and opt ins with us:\n\nInvestor contact: {f:contact}\nFund: {f:fund}\nOpt in for: {f:opt_in}\nLawful basis: {f:lawful_basis}\nRecorded on: {f:recorded_on}\nContacts: {f:contacts}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your investor contact data and opt ins details from {company}"
  },
  "kind": "email",
  "title": "Send: investor contact data and opt ins",
  "module_key": "crm"
 },
 {
  "key": "send_investor_meetings",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your investor meetings with us:\n\nInvestor: {f:investor}\nFormat: {f:format}\nMeeting date: {f:meeting_date}\nAttendees: {f:attendees}\nFeedback: {f:feedback}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your investor meetings details from {company}"
  },
  "kind": "email",
  "title": "Send: investor meetings",
  "module_key": "crm"
 },
 {
  "key": "send_ir_agency_agreements",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your ir agency and adviser agreements with us:\n\nClient or adviser: {f:party}\nService: {f:service}\nSigned on: {f:signed_on}\nRenewal date: {f:renewal_date}\nAnnual fee: {f:annual_fee}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your ir agency and adviser agreements details from {company}"
  },
  "kind": "email",
  "title": "Send: ir agency and adviser agreements",
  "module_key": "crm"
 },
 {
  "key": "send_selective_disclosure_checks",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your selective disclosure checks with us:\n\nMeeting: {f:meeting}\nAttendees: {f:attendees}\nReviewed by: {f:reviewed_by}\nNew information given: {f:new_info}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your selective disclosure checks details from {company}"
  },
  "kind": "email",
  "title": "Send: selective disclosure checks",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok