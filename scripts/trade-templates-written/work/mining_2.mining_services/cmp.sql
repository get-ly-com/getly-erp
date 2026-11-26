select 'geological_exploration' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining_services.geological_exploration')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "Do you sign reports for listing? Reports can be signed by [your qualified persons] where the work allows.",
    "What does a program cost? It depends on area, access and stage. The proposal sets it out.",
    "Which commodities do you work on? [your commodities].",
    "Do you keep our data private? Yes. We sign an NDA before reviewing your data."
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
  "key": "send_drilling_and_lab_service_contracts",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your drilling and lab service contracts with us:\n\nContractor: {f:contractor}\nContract type: {f:contract_type}\nContract value: {f:contract_value}\nStart date: {f:starts_on}\nEnd date: {f:ends_on}\nKey terms and service levels: {f:key_terms}\nNotice period: {f:notice}\nSigned by both parties: {f:signed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your drilling and lab service contracts details from {company}"
  },
  "kind": "email",
  "title": "Send: drilling and lab service contracts",
  "module_key": "crm"
 },
 {
  "key": "send_exploration_licence",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your exploration licence with us:\n\nClient: {f:client}\nLicence: {f:licence}\nExpiry: {f:expiry}\nArea (km²): {f:area_km}\nExpenditure commitment: {f:expenditure_commitment}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your exploration licence details from {company}"
  },
  "kind": "email",
  "title": "Send: exploration licence",
  "module_key": "crm"
 },
 {
  "key": "send_land_access_and_heritage",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your land access and heritage clearance with us:\n\nLandholder or group: {f:landholder}\nDate cleared: {f:cleared}\nArea cleared (ha): {f:area_ha}\nHeritage survey done: {f:heritage_survey}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your land access and heritage clearance details from {company}"
  },
  "kind": "email",
  "title": "Send: land access and heritage clearance",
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
   "body": "Hello {name},\n\nFor explorers and claim holders who want a clear plan for their ground. Book a scoping call and get a staged program you can budget.\n\nWhat you get with us:\n- Old data put to work: Past reports, samples and surveys compiled into one map.\n- Field mapping and sampling: Soil, rock chip and trench sampling planned for your commodity.\n- Staged program: Clear stop or go points before each spend.\n- Reports investors read: Plain reports for [your reporting standard] with qualified sign-off.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Know where to drill before you spend on rigs"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Hello {name},\n\nWelcome to {company}. Each shipment comes with its assay certificate and weighbridge ticket.",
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
  "key": "alert",
  "body": {
   "body": "{company} SAFETY: {message}. Follow your supervisor's instructions."
  },
  "kind": "sms",
  "title": "Safety alert",
  "module_key": "governance"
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
  "key": "pack_message",
  "body": {
   "body": "{company}: revision {rev} of {drawing} is issued for {purpose}."
  },
  "kind": "sms",
  "title": "Drawing issue",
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
 }
]$tpl$::jsonb) e) ok
union all
select 'mine_engineering' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining_services.mine_engineering')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
  "key": "welcome",
  "body": {
   "body": "Hello {name},\n\nWelcome to {company}. Each shipment comes with its assay certificate and weighbridge ticket.",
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
  "key": "alert",
  "body": {
   "body": "{company} SAFETY: {message}. Follow your supervisor's instructions."
  },
  "kind": "sms",
  "title": "Safety alert",
  "module_key": "governance"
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
  "key": "pack_message",
  "body": {
   "body": "{company}: revision {rev} of {drawing} is issued for {purpose}."
  },
  "kind": "sms",
  "title": "Drawing issue",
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
  "key": "trade_faq",
  "body": {
   "replies": [
    "Can you work on-site? Yes, or remotely with site visits as needed.",
    "Which software do you use? [your mine planning software].",
    "How is the fee set? Fixed price per scope or day rates, set out in the proposal.",
    "Do you sign studies? Sign-off by [your qualified persons] where the scope allows."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "send_competent_person_registration",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your competent person registration with us:\n\nEngineer: {f:engineer}\nBody: {f:body}\nExpires: {f:expires}\nCPD (hours): {f:cpd_hours}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your competent person registration details from {company}"
  },
  "kind": "email",
  "title": "Send: competent person registration",
  "module_key": "crm"
 },
 {
  "key": "send_engineering_engagement_letters",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your engineering engagement letters with us:\n\nClient: {f:client}\nContract type: {f:contract_type}\nFee: {f:fee}\nStart date: {f:starts_on}\nExpiry date: {f:expires_on}\nKey obligations: {f:key_terms}\nNotice period: {f:notice}\nFee basis: {f:fee_basis}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your engineering engagement letters details from {company}"
  },
  "kind": "email",
  "title": "Send: engineering engagement letters",
  "module_key": "crm"
 },
 {
  "key": "send_mine_design_deliverable",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your mine design deliverable with us:\n\nClient: {f:client}\nDeliverable: {f:deliverable}\nDue: {f:due}\nHours: {f:hours}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your mine design deliverable details from {company}"
  },
  "kind": "email",
  "title": "Send: mine design deliverable",
  "module_key": "crm"
 },
 {
  "key": "send_reserve_estimate",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your reserve estimate with us:\n\nClient: {f:client}\nCategory: {f:category}\nEffective date: {f:effective_date}\nTonnes: {f:tonnes}\nGrade: {f:grade}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your reserve estimate details from {company}"
  },
  "kind": "email",
  "title": "Send: reserve estimate",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor mine owners and project managers needing design, scheduling or study work. Tell us your stage and get a scoped proposal.\n\nWhat you get with us:\n- Plans tied to your fleet: Schedules built on your real equipment and shifts.\n- Design that suits the rock: Pit slopes, stopes and support matched to geotechnical data.\n- Ventilation and haulage: Air, roads and ramps planned with the schedule.\n- Study-ready reports: Scoping, pre-feasibility or feasibility work to [your standard].\n\nReply any time if you have a question.\n\n{company}",
   "subject": "A mine plan that holds up when the ground answers back"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'drilling_contractors' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining_services.drilling_contractors')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
  "key": "alert",
  "body": {
   "body": "{company} SAFETY: {message}. Follow your supervisor's instructions."
  },
  "kind": "sms",
  "title": "Safety alert",
  "module_key": "governance"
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
  "key": "reminder_2h",
  "body": {
   "body": "See you at {time} today at {company}."
  },
  "kind": "sms",
  "title": "Reminder 2 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "common",
  "body": {
   "replies": [
    "Thanks, I am looking into this now.",
    "Could you send your sales order number so I can check?",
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
    "Which drilling types do you offer? [your methods: RC, diamond, blast hole, water bore].",
    "How are you paid? Usually per metre plus agreed standby and mobilisation.",
    "Do you work in remote areas? Yes, in [your regions], with camp and fuel arranged as needed.",
    "What safety system do you use? [your safety system]. We share it before mobilising."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "send_client_drilling_contract",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your client drilling contract with us:\n\nClient: {f:client}\nStart: {f:start}\nMetres contracted: {f:metres_contracted}\nRate per metre: {f:rate_per_metre}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your client drilling contract details from {company}"
  },
  "kind": "email",
  "title": "Send: client drilling contract",
  "module_key": "crm"
 },
 {
  "key": "thank_you",
  "body": {
   "body": "Hello {name},\n\nThank you for your sales order. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Sales order",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor exploration managers and mine geologists planning RC, diamond or blast hole drilling. Send your program and get a quote with rig dates.\n\nWhat you get with us:\n- Rigs ready for your dates: Rig and crew booked against your program start.\n- Core you can log: Drillers trained for [your recovery targets] in broken ground.\n- Daily drilling reports: Metres, recovery and downtime sent each shift.\n- Spares on site: Critical parts and consumables carried with each rig.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Rigs on site when your program starts"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Hello {name},\n\nWelcome to {company}. Each shipment comes with its assay certificate and weighbridge ticket.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Buyer",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last sales order. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Buyer",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thanks for your sales order with {company}, {name}. Reply here if you need anything."
  },
  "kind": "sms",
  "title": "Thank-you text",
  "module_key": "crm"
 },
 {
  "key": "confirmed",
  "body": {
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
  },
  "kind": "email",
  "title": "Booking confirmed",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_24h",
  "body": {
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
  },
  "kind": "sms",
  "title": "Reminder 24 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 }
]$tpl$::jsonb) e) ok
union all
select 'blasting_services' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining_services.blasting_services')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
  "key": "alert",
  "body": {
   "body": "{company} SAFETY: {message}. Follow your supervisor's instructions."
  },
  "kind": "sms",
  "title": "Safety alert",
  "module_key": "governance"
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
  "key": "reminder_2h",
  "body": {
   "body": "See you at {time} today at {company}."
  },
  "kind": "sms",
  "title": "Reminder 2 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "common",
  "body": {
   "replies": [
    "Thanks, I am looking into this now.",
    "Could you send your sales order number so I can check?",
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
    "Do you supply explosives? [your supply arrangement]. We follow the explosives rules in [your country].",
    "How do you deal with neighbours? We plan blasts to the site limits and can share notices and monitoring results.",
    "How is the price set? Per tonne, per metre drilled or per shot, depending on the job.",
    "Which quarries and pits do you cover? We blast at sites in [your service area]. Remote sites may add travel and magazine costs."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "send_blasting_service_contracts",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your blasting service contracts with us:\n\nClient: {f:client}\nContract type: {f:contract_type}\nContract value: {f:contract_value}\nEffective from: {f:effective_from}\nEnd date: {f:ends_on}\nScope and service levels: {f:key_terms}\nNotice period: {f:notice}\nCountersigned: {f:signed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your blasting service contracts details from {company}"
  },
  "kind": "email",
  "title": "Send: blasting service contracts",
  "module_key": "crm"
 },
 {
  "key": "send_shot_firing_record",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your shot firing record with us:\n\nClient: {f:client}\nShot firer: {f:shot_firer}\nDate blasted: {f:blasted}\nExplosive (kg): {f:kg_explosive}\nMisfires: {f:misfires}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your shot firing record details from {company}"
  },
  "kind": "email",
  "title": "Send: shot firing record",
  "module_key": "crm"
 },
 {
  "key": "send_shotfirer_licence",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your shotfirer licence with us:\n\nShotfirer: {f:shotfirer}\nLicence number: {f:licence_no}\nExpires: {f:expires}\nBlasts last year: {f:blasts_last_year}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your shotfirer licence details from {company}"
  },
  "kind": "email",
  "title": "Send: shotfirer licence",
  "module_key": "crm"
 },
 {
  "key": "thank_you",
  "body": {
   "body": "Hello {name},\n\nThank you for your sales order. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Sales order",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor quarry and open pit managers who want better fragmentation and fewer complaints from neighbours. Send your site details and get a blasting quote.\n\nWhat you get with us:\n- Better fragmentation: Blast patterns designed for your rock and crusher size.\n- Fewer vibration complaints: Each blast planned and monitored for ground vibration and air blast.\n- Licensed crew and storage: Shotfirers with [your qualifications] and compliant explosives handling.\n- Records for every shot: Blast logs, drill records and monitoring results kept for you.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Rock broken to the size your crusher wants"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Hello {name},\n\nWelcome to {company}. Each shipment comes with its assay certificate and weighbridge ticket.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Buyer",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last sales order. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Buyer",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thanks for your sales order with {company}, {name}. Reply here if you need anything."
  },
  "kind": "sms",
  "title": "Thank-you text",
  "module_key": "crm"
 },
 {
  "key": "confirmed",
  "body": {
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
  },
  "kind": "email",
  "title": "Booking confirmed",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_24h",
  "body": {
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
  },
  "kind": "sms",
  "title": "Reminder 24 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 }
]$tpl$::jsonb) e) ok
union all
select 'mineral_processing' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining_services.mineral_processing')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
  "key": "alert",
  "body": {
   "body": "{company} SAFETY: {message}. Follow your supervisor's instructions."
  },
  "kind": "sms",
  "title": "Safety alert",
  "module_key": "governance"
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
  "key": "trade_faq",
  "body": {
   "replies": [
    "Do you need samples? Usually yes, [your sample size].",
    "Do you guarantee recovery gains? No. We report what the tests show and what changes are likely to help.",
    "How long does testwork take? [your typical timeline].",
    "Which processes do you cover? [your processes]."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "send_metallurgical_test",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your metallurgical test with us:\n\nClient: {f:client}\nSample: {f:sample}\nTest: {f:test}\nDate: {f:date}\nRecovery (%): {f:recovery}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your metallurgical test details from {company}"
  },
  "kind": "email",
  "title": "Send: metallurgical test",
  "module_key": "crm"
 },
 {
  "key": "send_processing_client_claims",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your toll treatment client claims with us:\n\nLot: {f:lot}\nClient: {f:client}\nReason: {f:reason}\nDate: {f:dated}\nClaim value: {f:claim_value}\nSettled: {f:settled}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your toll treatment client claims details from {company}"
  },
  "kind": "email",
  "title": "Send: toll treatment client claims",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor mine owners and plant managers whose recovery or throughput falls short. Tell us your ore and plant and get a testwork or review plan.\n\nWhat you get with us:\n- Testwork on your ore: Grind, flotation or leach tests run on your samples.\n- Plant survey: Sampling across the circuit to find losses.\n- Practical fixes: Changes ranked by cost and expected gain.\n- New flowsheets: Design for new or expanded plants.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "More metal from the same ore"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Hello {name},\n\nWelcome to {company}. Each shipment comes with its assay certificate and weighbridge ticket.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Customer",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last order. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Customer",
  "module_key": "crm"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: the certificate of analysis for lot {lot} is attached."
  },
  "kind": "sms",
  "title": "Certificate sent",
  "module_key": "supply_chain"
 }
]$tpl$::jsonb) e) ok
union all
select 'mining_equipment_rental' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining_services.mining_equipment_rental')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
  "key": "alert",
  "body": {
   "body": "{company} SAFETY: {message}. Follow your supervisor's instructions."
  },
  "kind": "sms",
  "title": "Safety alert",
  "module_key": "governance"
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
  "key": "trade_faq",
  "body": {
   "replies": [
    "Is fuel included? Usually not; [your fuel terms].",
    "Who handles breakdowns? We do, as set out in [your service terms].",
    "What is the minimum hire? [your minimum hire period].",
    "Do you deliver? Yes, to [your delivery area]."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "send_damage_and_offhire_claim",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your damage and off-hire claim with us:\n\nMachine: {f:machine}\nDamage: {f:damage}\nDate raised: {f:raised}\nRepair cost: {f:repair_cost}\nCustomer agreed: {f:agreed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your damage and off-hire claim details from {company}"
  },
  "kind": "email",
  "title": "Send: damage and off-hire claim",
  "module_key": "crm"
 },
 {
  "key": "send_hire_agreement",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your hire agreement with us:\n\nClient: {f:client}\nUnit: {f:unit}\nStart: {f:start}\nHours per month: {f:hours_per_month}\nRate per hour: {f:rate_per_hour}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your hire agreement details from {company}"
  },
  "kind": "email",
  "title": "Send: hire agreement",
  "module_key": "crm"
 },
 {
  "key": "send_mining_hire_bookings",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your hire bookings with us:\n\nMachine: {f:machine}\nCustomer: {f:customer}\nStart date: {f:start}\nEnd date: {f:end}\nDays booked: {f:days_booked}\nOperator supplied: {f:operator_supplied}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your hire bookings details from {company}"
  },
  "kind": "email",
  "title": "Send: hire bookings",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor mine and quarry operators short of fleet for a campaign or a breakdown. Tell us the machine and dates and get availability and rates.\n\nWhat you get with us:\n- Machines serviced before dispatch: Each unit checked and service records shared.\n- Wet or dry hire: With trained operators or machine only.\n- Field service: Mechanics and parts for breakdowns at [your service area].\n- Flexible terms: Hire by the week, month or campaign.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "The machine you need, on site this month"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Hello {name},\n\nWelcome to {company}. Each shipment comes with its assay certificate and weighbridge ticket.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Customer",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last order. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Customer",
  "module_key": "crm"
 },
 {
  "key": "arrived",
  "body": {
   "body": "{company}: {technician} has arrived for your job."
  },
  "kind": "sms",
  "title": "Technician arrived",
  "module_key": "field"
 },
 {
  "key": "done",
  "body": {
   "body": "{company}: your job is done. Thank you, {name}. How did we do? {link}"
  },
  "kind": "sms",
  "title": "Job done, rate us",
  "module_key": "field"
 },
 {
  "key": "on_way",
  "body": {
   "body": "{company}: {technician} is on the way and should arrive around {eta}."
  },
  "kind": "sms",
  "title": "Technician on the way",
  "module_key": "field"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: your equipment hire ends {date}. Reply to extend or book collection."
  },
  "kind": "sms",
  "title": "Off-hire reminder",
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
select 'mine_safety' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining_services.mine_safety')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
  "key": "welcome",
  "body": {
   "body": "Hello {name},\n\nWelcome to {company}. Each shipment comes with its assay certificate and weighbridge ticket.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Client",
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
  "key": "alert",
  "body": {
   "body": "{company} SAFETY: {message}. Follow your supervisor's instructions."
  },
  "kind": "sms",
  "title": "Safety alert",
  "module_key": "governance"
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
  "key": "reminder_2h",
  "body": {
   "body": "See you at {time} today at {company}."
  },
  "kind": "sms",
  "title": "Reminder 2 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "common",
  "body": {
   "replies": [
    "Thanks, I am looking into this now.",
    "Could you send your engagement number so I can check?",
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
    "Will the audit stop work? We plan around your shifts. Any serious hazard is raised at once.",
    "Is the report shared with the regulator? No. The report is yours unless the law requires otherwise.",
    "How long does an audit take? [your audit length], depending on site size.",
    "Do you run emergency drills? Yes, including [your drill types]."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "send_occupational_exposure_monitoring",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your occupational exposure monitoring with us:\n\nWorker: {f:worker}\nAgent: {f:agent}\nDate measured: {f:measured}\nResult: {f:result}\nExceedance: {f:exceedance}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your occupational exposure monitoring details from {company}"
  },
  "kind": "email",
  "title": "Send: occupational exposure monitoring",
  "module_key": "crm"
 },
 {
  "key": "send_ppe_issue",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your ppe issue and fit test with us:\n\nWorker: {f:worker}\nDate issued: {f:issued}\nItems issued: {f:items}\nRPE fit test passed: {f:fit_test_passed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your ppe issue and fit test details from {company}"
  },
  "kind": "email",
  "title": "Send: ppe issue and fit test",
  "module_key": "crm"
 },
 {
  "key": "thank_you",
  "body": {
   "body": "Hello {name},\n\nThank you for your engagement. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Engagement",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor mine and quarry managers who want hazards found before an inspector or an accident finds them. Book a site safety audit.\n\nWhat you get with us:\n- Hazards found early: Walk-through of pits, plant, roads and workshops with crews.\n- Priority action list: Findings ranked by risk, with clear owners.\n- Training that sticks: Toolbox and refresher sessions run on site with [your qualifications].\n- Ready for inspection: Records and procedures checked against [your mining regulations].\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Every shift goes home the way it came in"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last engagement. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Client",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thanks for your engagement with {company}, {name}. Reply here if you need anything."
  },
  "kind": "sms",
  "title": "Thank-you text",
  "module_key": "crm"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: weekly status on engagement: {summary}."
  },
  "kind": "sms",
  "title": "Status report",
  "module_key": "projects"
 },
 {
  "key": "confirmed",
  "body": {
   "body": "Hello {name},\n\nYour engagement is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your engagement is booked for {date}"
  },
  "kind": "email",
  "title": "Booking confirmed",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_24h",
  "body": {
   "body": "Reminder: your engagement with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
  },
  "kind": "sms",
  "title": "Reminder 24 hours before",
  "module_key": "scheduler"
 }
]$tpl$::jsonb) e) ok
union all
select 'mine_rehabilitation' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining_services.mine_rehabilitation')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
  "key": "alert",
  "body": {
   "body": "{company} SAFETY: {message}. Follow your supervisor's instructions."
  },
  "kind": "sms",
  "title": "Safety alert",
  "module_key": "governance"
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
  "key": "reminder_2h",
  "body": {
   "body": "See you at {time} today at {company}."
  },
  "kind": "sms",
  "title": "Reminder 2 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "common",
  "body": {
   "replies": [
    "Thanks, I am looking into this now.",
    "Could you send your sales order number so I can check?",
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
    "Can you help with bond release? We prepare the work and records regulators ask for. Release decisions rest with [your regulator].",
    "Do you work on old sites? Yes, including legacy sites with no current operator.",
    "How long does rehabilitation take? It depends on the site and climate; the plan gives stages.",
    "Which areas do you rehabilitate? We work on sites in [your service area], including old workings where access allows."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "send_closure_bond_and_signoff",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your closure criteria sign-off with us:\n\nArea: {f:area}\nDate signed: {f:signed}\nCriteria met: {f:criteria_met}\nRegulator signed: {f:regulator_signed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your closure criteria sign-off details from {company}"
  },
  "kind": "email",
  "title": "Send: closure criteria sign-off",
  "module_key": "crm"
 },
 {
  "key": "send_rehabilitation_contracts",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your rehabilitation contracts with us:\n\nMine owner: {f:client}\nContract type: {f:contract_type}\nAnnual value: {f:annual_value}\nEffective from: {f:effective_from}\nExpiry date: {f:expires_on}\nKey obligations: {f:key_terms}\nNotice period: {f:notice}\nExecuted copy held: {f:signed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your rehabilitation contracts details from {company}"
  },
  "kind": "email",
  "title": "Send: rehabilitation contracts",
  "module_key": "crm"
 },
 {
  "key": "thank_you",
  "body": {
   "body": "Hello {name},\n\nThank you for your sales order. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Sales order",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor mine owners facing closure or progressive rehabilitation duties. Book a site assessment and get a costed plan for your obligations.\n\nWhat you get with us:\n- A costed closure plan: Landforms, cover, seeding and water work priced by area.\n- Water under control: Acid drainage and run-off managed with [your treatment options].\n- Native revegetation: Seed and planting matched to local soils and climate.\n- Reports for the regulator: Monitoring and progress reports prepared for submission.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Land handed back, bond released, liability closed"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Hello {name},\n\nWelcome to {company}. Each shipment comes with its assay certificate and weighbridge ticket.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Buyer",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last sales order. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Buyer",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thanks for your sales order with {company}, {name}. Reply here if you need anything."
  },
  "kind": "sms",
  "title": "Thank-you text",
  "module_key": "crm"
 },
 {
  "key": "confirmed",
  "body": {
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
  },
  "kind": "email",
  "title": "Booking confirmed",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_24h",
  "body": {
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
  },
  "kind": "sms",
  "title": "Reminder 24 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 }
]$tpl$::jsonb) e) ok
union all
select 'mineral_testing' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining_services.mineral_testing')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
  "key": "alert",
  "body": {
   "body": "{company} SAFETY: {message}. Follow your supervisor's instructions."
  },
  "kind": "sms",
  "title": "Safety alert",
  "module_key": "governance"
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
  "key": "trade_faq",
  "body": {
   "replies": [
    "Which methods do you run? [your methods].",
    "Can you collect samples? Ask about [your pickup options].",
    "Is there a rush service? [your rush terms].",
    "How long do you keep pulps? [your storage period]."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "send_client_testing_contracts",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your client testing contracts with us:\n\nClient: {f:client}\nContract type: {f:contract_type}\nAnnual value: {f:annual_value}\nStart date: {f:starts_on}\nExpiry date: {f:expires_on}\nKey obligations: {f:key_terms}\nNotice period: {f:notice}\nTurnaround days: {f:turnaround_days}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your client testing contracts details from {company}"
  },
  "kind": "email",
  "title": "Send: client testing contracts",
  "module_key": "crm"
 },
 {
  "key": "send_sample_chain_of_custody",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your sample chain of custody with us:\n\nSubmission: {f:submission}\nDate received: {f:received}\nSamples: {f:samples}\nSeal intact: {f:seal_intact}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your sample chain of custody details from {company}"
  },
  "kind": "email",
  "title": "Send: sample chain of custody",
  "module_key": "crm"
 },
 {
  "key": "send_sample_receipt",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your sample receipt with us:\n\nClient: {f:client}\nSample type: {f:sample_type}\nDate received: {f:received}\nSamples: {f:samples}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your sample receipt details from {company}"
  },
  "kind": "email",
  "title": "Send: sample receipt",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor explorers, mines and traders sending samples by the batch. Tell us the tests and sample count and get a quote with turnaround.\n\nWhat you get with us:\n- Turnaround you can plan: Stated turnaround per method [your turnaround].\n- QC in every batch: Blanks, standards and duplicates reported with results.\n- Samples tracked: Chain of custody from receipt to return or disposal.\n- Online results: Results sent as signed reports and data files.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Assay results you can report on time"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Hello {name},\n\nWelcome to {company}. Each shipment comes with its assay certificate and weighbridge ticket.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Patient",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last order. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Patient",
  "module_key": "crm"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: your results are ready. View them securely here: {link}"
  },
  "kind": "sms",
  "title": "Results ready",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'mining_logistics' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining_services.mining_logistics')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
  "key": "alert",
  "body": {
   "body": "{company} SAFETY: {message}. Follow your supervisor's instructions."
  },
  "kind": "sms",
  "title": "Safety alert",
  "module_key": "governance"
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
  "key": "reminder_2h",
  "body": {
   "body": "See you at {time} today at {company}."
  },
  "kind": "sms",
  "title": "Reminder 2 hours before",
  "module_key": "scheduler"
 },
 {
  "key": "common",
  "body": {
   "replies": [
    "Thanks, I am looking into this now.",
    "Could you send your trip number so I can check?",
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
    "Do you handle concentrate in bags or bulk? Both, depending on [your capabilities].",
    "Who clears customs? [your customs arrangement].",
    "How are rates set? Per tonne or per trip, agreed in advance.",
    "Which corridors do you serve? [your routes]."
   ]
  },
  "kind": "canned",
  "title": "Answers to common questions",
  "module_key": "chat"
 },
 {
  "key": "send_cargo_claims",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your cargo shortage and contamination claims with us:\n\nConsignment: {f:consignment}\nCustomer: {f:customer}\nReason: {f:reason}\nDate: {f:dated}\nClaim value: {f:claim_value}\nAccepted: {f:accepted}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your cargo shortage and contamination claims details from {company}"
  },
  "kind": "email",
  "title": "Send: cargo shortage and contamination claims",
  "module_key": "crm"
 },
 {
  "key": "send_concentrate_haul",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your concentrate haul with us:\n\nClient: {f:client}\nRoute: {f:route}\nDate: {f:date}\nTonnes: {f:tonnes}\nTrucks: {f:trucks}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your concentrate haul details from {company}"
  },
  "kind": "email",
  "title": "Send: concentrate haul",
  "module_key": "crm"
 },
 {
  "key": "send_haulage_and_port_service_contracts",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your haulage and port service contracts with us:\n\nClient: {f:client}\nContract type: {f:contract_type}\nContract value: {f:contract_value}\nEffective from: {f:effective_from}\nExpiry date: {f:expires_on}\nScope and service levels: {f:key_terms}\nNotice period: {f:notice}\nSigned by both parties: {f:signed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your haulage and port service contracts details from {company}"
  },
  "kind": "email",
  "title": "Send: haulage and port service contracts",
  "module_key": "crm"
 },
 {
  "key": "thank_you",
  "body": {
   "body": "Hello {name},\n\nThank you for your trip. We hope everything was as you expected. Reply any time if not.",
   "subject": "Thank you from {company}"
  },
  "kind": "email",
  "title": "Thank you after Trip",
  "module_key": "crm"
 },
 {
  "key": "trade_welcome",
  "body": {
   "body": "Hello {name},\n\nFor mine and trading companies moving ore, concentrate or supplies. Send your route and tonnage and get a logistics quote.\n\nWhat you get with us:\n- Haulage to schedule: Trucks or rail planned around your mill output.\n- Port handling: Stockpiling, loading and documents at [your ports].\n- Inbound supply: Fuel, reagents and spares delivered on a set run.\n- Tracking you can see: Load status and weights shared daily.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Ore moved from pit to port without the bottlenecks"
  },
  "kind": "email",
  "title": "Welcome, in your words",
  "module_key": "crm"
 },
 {
  "key": "welcome",
  "body": {
   "body": "Hello {name},\n\nWelcome to {company}. Each shipment comes with its assay certificate and weighbridge ticket.",
   "subject": "Welcome to {company}"
  },
  "kind": "email",
  "title": "Welcome new Shipper",
  "module_key": "crm"
 },
 {
  "key": "win_back",
  "body": {
   "body": "Hello {name},\n\nIt has been a while since your last trip. Here is what is new, and we would love to see you again.",
   "subject": "We miss you at {company}"
  },
  "kind": "email",
  "title": "Win back a lapsed Shipper",
  "module_key": "crm"
 },
 {
  "key": "thank_you_sms",
  "body": {
   "body": "Thanks for your trip with {company}, {name}. Reply here if you need anything."
  },
  "kind": "sms",
  "title": "Thank-you text",
  "module_key": "crm"
 },
 {
  "key": "arrived",
  "body": {
   "body": "{company}: {technician} has arrived for your job."
  },
  "kind": "sms",
  "title": "Technician arrived",
  "module_key": "field"
 },
 {
  "key": "done",
  "body": {
   "body": "{company}: your job is done. Thank you, {name}. How did we do? {link}"
  },
  "kind": "sms",
  "title": "Job done, rate us",
  "module_key": "field"
 },
 {
  "key": "on_way",
  "body": {
   "body": "{company}: {technician} is on the way and should arrive around {eta}."
  },
  "kind": "sms",
  "title": "Technician on the way",
  "module_key": "field"
 },
 {
  "key": "pack_message",
  "body": {
   "body": "{company}: truck {vehicle} is on route, ETA {eta}."
  },
  "kind": "sms",
  "title": "Trip update",
  "module_key": "field"
 },
 {
  "key": "confirmed",
  "body": {
   "body": "Hello {name},\n\nYour trip is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your trip is booked for {date}"
  },
  "kind": "email",
  "title": "Booking confirmed",
  "module_key": "scheduler"
 },
 {
  "key": "reminder_24h",
  "body": {
   "body": "Reminder: your trip with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
  },
  "kind": "sms",
  "title": "Reminder 24 hours before",
  "module_key": "scheduler"
 }
]$tpl$::jsonb) e) ok