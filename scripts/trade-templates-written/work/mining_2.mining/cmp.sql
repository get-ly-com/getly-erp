select 'coal_mining' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining.coal_mining')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "Do you supply thermal or coking coal? We supply [your coal types]. Share your boiler or oven spec.",
    "How much coal can you commit to? [your annual coal capacity] is available for contract. Spot lots depend on current stockpiles and grade on hand.",
    "How is the coal price set? Usually on [your pricing basis, such as a coal index], with ash and sulphur adjustments set out in the offer. Nothing is fixed until both sides sign.",
    "Who assays the coal? Samples are taken at [your loading point] and tested for calorific value, ash, sulphur and moisture by [your lab or umpire lab]. Terms go into the contract.",
    "Where do you ship coal from? We load coal in bulk at [your port or rail siding] and ship to [your markets]."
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
  "key": "send_coal_community_grievance",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your community grievances with us:\n\nCommunity: {f:community}\nIssue: {f:issue}\nDate: {f:raised}\nGrievances: {f:grievances}\nClosed: {f:closed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your community grievances details from {company}"
  },
  "kind": "email",
  "title": "Send: community grievances",
  "module_key": "crm"
 },
 {
  "key": "send_coal_customer_claims",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your coal quality claims with us:\n\nShipment: {f:shipment}\nCustomer: {f:customer}\nReason: {f:reason}\nDate: {f:dated}\nClaim value: {f:claim_value}\nSettled: {f:settled}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your coal quality claims details from {company}"
  },
  "kind": "email",
  "title": "Send: coal quality claims",
  "module_key": "crm"
 },
 {
  "key": "send_coal_sales_and_haulage_contracts",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your coal sales and haulage contracts with us:\n\nBuyer or contractor: {f:buyer}\nContract type: {f:contract_type}\nAnnual value: {f:annual_value}\nStart date: {f:starts_on}\nExpiry date: {f:expires_on}\nKey terms and service levels: {f:key_terms}\nNotice period: {f:notice}\nContract tonnes: {f:contract_tonnes}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your coal sales and haulage contracts details from {company}"
  },
  "kind": "email",
  "title": "Send: coal sales and haulage contracts",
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
   "body": "Hello {name},\n\nFor power plants, cement kilns, steel mills and boiler users. Tell us CV, ash and sulphur limits and we send an offer with recent analysis.\n\nWhat you get with us:\n- CV, ash and sulphur per shipment: Each load is tested and results shared before it leaves.\n- Size to suit your feed: Crushed and screened to [your size ranges].\n- Agreed umpire testing: Third-party testing written into the contract up front.\n- Stock at the rail head: Reserve tonnage so your stockyard does not run down.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Coal that burns to the calorific value on the invoice"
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
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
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
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
select 'nickel_mining' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining.nickel_mining')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "Do you supply saprolite or limonite? We supply [your ore types and grades].",
    "How much nickel ore can you commit to? [your annual nickel ore capacity] is available for contract. Spot lots depend on current stockpiles and grade on hand.",
    "How is the nickel ore price set? Usually on [your pricing basis, such as an LME nickel reference], with moisture and grade adjustments set out in the offer. Nothing is fixed until both sides sign.",
    "Who assays the nickel ore? Samples are taken at [your loading point] and tested for nickel grade, iron and moisture by [your lab or umpire lab]. Terms go into the contract.",
    "Where do you ship nickel ore from? We load nickel ore in bulk at [your port or rail siding] and ship to [your markets]."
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
   "body": "Hello {name},\n\nFor smelters, HPAL plants and stainless makers. Share your Ni, iron and moisture limits and get an offer with assays.\n\nWhat you get with us:\n- Ore matched to your process: Saprolite or limonite sold by [your ore types].\n- Moisture managed: Stockpile drainage and covered loading where possible.\n- Assays at loading: Independent sampling of Ni, Fe, Co and moisture.\n- Season-aware shipping: Shipping plan built around [your wet season].\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Nickel ore at the grade and moisture your plant was built for"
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
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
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
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 },
 {
  "key": "send_nickel_community_grievance",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your community grievances with us:\n\nCommunity: {f:community}\nIssue: {f:issue}\nDate: {f:raised}\nGrievances: {f:grievances}\nClosed: {f:closed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your community grievances details from {company}"
  },
  "kind": "email",
  "title": "Send: community grievances",
  "module_key": "crm"
 },
 {
  "key": "send_ore_and_mhp_offtake_contracts",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your ore and mhp offtake contracts with us:\n\nBuyer or contractor: {f:buyer}\nContract type: {f:contract_type}\nAnnual value: {f:annual_value}\nEffective from: {f:effective_from}\nEnd date: {f:ends_on}\nKey obligations: {f:key_terms}\nNotice period: {f:notice}\nCountersigned: {f:signed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your ore and mhp offtake contracts details from {company}"
  },
  "kind": "email",
  "title": "Send: ore and mhp offtake contracts",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'bauxite_mining' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining.bauxite_mining')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "Is your bauxite gibbsitic or boehmitic? Our deposit is [your bauxite type]. Share your refinery conditions and we confirm fit.",
    "How much bauxite can you commit to? [your annual bauxite capacity] is available for contract. Spot lots depend on current stockpiles and grade on hand.",
    "How is the bauxite price set? Usually on [your pricing basis, such as an alumina-linked formula], with reactive silica and moisture adjustments set out in the offer. Nothing is fixed until both sides sign.",
    "Who assays the bauxite? Samples are taken at [your loading point] and tested for available alumina and reactive silica by [your lab or umpire lab]. Terms go into the contract.",
    "Where do you ship bauxite from? We load bauxite in bulk at [your port or rail siding] and ship to [your markets]."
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
   "body": "Hello {name},\n\nFor alumina refineries and cement buyers looking for a steady bulk source. Share your spec and get a written offer with recent assays.\n\nWhat you get with us:\n- Lower caustic use: Ore is selected by pit block to keep reactive silica within your limit.\n- Moisture stated at loading: Each shipment is sampled for moisture and available alumina.\n- Shipping in the dry and wet season: Stockpiles at port keep vessels loading through [your rainy season].\n- Grades for cement too: High-iron bauxite available for cement raw mix.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Bauxite with the alumina and silica your refinery is set up for"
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
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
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
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 },
 {
  "key": "send_bauxite_offtake_and_shipping_contracts",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your bauxite offtake and shipping contracts with us:\n\nRefinery or buyer: {f:buyer}\nContract type: {f:contract_type}\nContract value: {f:contract_value}\nStart date: {f:starts_on}\nExpiry date: {f:expires_on}\nScope and service levels: {f:key_terms}\nNotice period: {f:notice}\nAnnual tonnes: {f:annual_tonnes}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your bauxite offtake and shipping contracts details from {company}"
  },
  "kind": "email",
  "title": "Send: bauxite offtake and shipping contracts",
  "module_key": "crm"
 },
 {
  "key": "send_bauxite_shipment_claims",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your bauxite shipment claims with us:\n\nShipment: {f:shipment}\nRefinery: {f:refinery}\nReason: {f:reason}\nDate: {f:dated}\nClaim value: {f:claim_value}\nSettled: {f:settled}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your bauxite shipment claims details from {company}"
  },
  "kind": "email",
  "title": "Send: bauxite shipment claims",
  "module_key": "crm"
 },
 {
  "key": "send_community_grievance",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your community grievance with us:\n\nComplainant: {f:complainant}\nIssue: {f:issue}\nStatus: {f:status}\nDate raised: {f:raised}\nDays open: {f:days_open}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your community grievance details from {company}"
  },
  "kind": "email",
  "title": "Send: community grievance",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'cobalt_mining' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining.cobalt_mining')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "Can you share your due-diligence reports? We share [your reports] under NDA once we know your volume needs.",
    "How much cobalt can you commit to? [your annual cobalt capacity] is available for contract. Spot lots depend on current stockpiles and grade on hand.",
    "How is the cobalt price set? Usually on [your pricing basis, such as a cobalt metal reference], with impurity penalties set out in the offer. Nothing is fixed until both sides sign.",
    "Who assays the cobalt? Samples are taken at [your loading point] and tested for cobalt content and impurity levels by [your lab or umpire lab]. Terms go into the contract.",
    "Where do you ship cobalt from? We load cobalt in bags or drums at [your port or rail siding] and ship to [your markets]."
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
   "body": "Hello {name},\n\nFor refiners and battery material makers who need documented cobalt. Tell us the form and volume and get an offer with full origin papers.\n\nWhat you get with us:\n- Mine-to-shipment records: Every lot linked to our own mine, with chain of custody papers.\n- Responsible sourcing checks: We share our [your audit or due-diligence process] with buyers.\n- Cobalt and impurities assayed: Copper, manganese and other payables and penalties stated per lot.\n- Offtake terms: Volume agreed against our production plan.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Cobalt with clean, traceable origin your customers will accept"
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
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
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
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 },
 {
  "key": "send_cobalt_community_grievance",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your community grievances with us:\n\nCommunity: {f:community}\nIssue: {f:issue}\nDate: {f:raised}\nGrievances: {f:grievances}\nClosed: {f:closed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your community grievances details from {company}"
  },
  "kind": "email",
  "title": "Send: community grievances",
  "module_key": "crm"
 },
 {
  "key": "send_cobalt_hydroxide_offtake_contracts",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your cobalt hydroxide offtake contracts with us:\n\nBuyer: {f:buyer}\nContract type: {f:contract_type}\nAnnual value: {f:annual_value}\nStart date: {f:starts_on}\nRenewal due: {f:renewal_due}\nKey terms and service levels: {f:key_terms}\nNotice period: {f:notice}\nCobalt payable terms: {f:payable}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your cobalt hydroxide offtake contracts details from {company}"
  },
  "kind": "email",
  "title": "Send: cobalt hydroxide offtake contracts",
  "module_key": "crm"
 },
 {
  "key": "send_radiation_and_dust_exposure",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your radiation and dust exposure with us:\n\nWorker: {f:worker}\nDate measured: {f:measured}\nDose (mSv): {f:dose_msv}\nDust (mg/m³): {f:dust_mg_m}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your radiation and dust exposure details from {company}"
  },
  "kind": "email",
  "title": "Send: radiation and dust exposure",
  "module_key": "crm"
 },
 {
  "key": "send_shipment_and_traceability",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your shipment and traceability with us:\n\nBuyer: {f:buyer}\nChain of custody reference: {f:chain_of_custody_ref}\nDate shipped: {f:shipped}\nTonnes: {f:tonnes}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your shipment and traceability details from {company}"
  },
  "kind": "email",
  "title": "Send: shipment and traceability",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'diamond_mining' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining.diamond_mining')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "How do I join a viewing? Send this form. After a short buyer check we invite you to [your next tender or sale].",
    "What sizes do your parcels cover? [your size and assortment range]. Tell us what your factory cuts.",
    "How do I pay? Payment terms are [your payment terms], set out before the viewing.",
    "Can I view remotely? Ask about [your remote viewing options]. Most buyers inspect in person."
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
   "body": "Hello {name},\n\nFor cutters and manufacturers who buy rough by parcel. Register to view our next parcels with Kimberley Process papers ready.\n\nWhat you get with us:\n- Kimberley Process papers ready: Every parcel ships with its certificate.\n- Parcels sorted for your factory: Assortments by size, model and colour.\n- Viewings that suit you: Inspect at [your viewing location] or by appointment.\n- Clear tender rules: Bidding terms and payment set out before you view.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Rough diamonds with paperwork that clears every border"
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
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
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
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 },
 {
  "key": "send_diamond_community_grievance",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your community grievances with us:\n\nCommunity: {f:community}\nIssue: {f:issue}\nDate: {f:raised}\nGrievances: {f:grievances}\nClosed: {f:closed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your community grievances details from {company}"
  },
  "kind": "email",
  "title": "Send: community grievances",
  "module_key": "crm"
 },
 {
  "key": "send_kimberley_process_certificate",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your kimberley process certificate with us:\n\nBuyer: {f:buyer}\nKP certificate number: {f:kp_certificate_no}\nCarats exported: {f:carats_exported}\nValue: {f:value}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your kimberley process certificate details from {company}"
  },
  "kind": "email",
  "title": "Send: kimberley process certificate",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'copper_mining' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining.copper_mining')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "What is your typical copper grade? Our concentrate runs [your grade range]. Each offer states the exact assay.",
    "How much copper concentrate can you commit to? [your annual copper concentrate capacity] is available for contract. Spot lots depend on current stockpiles and grade on hand.",
    "How is the copper concentrate price set? Usually on [your pricing basis, such as an LME copper reference], with treatment charges and arsenic penalties set out in the offer. Nothing is fixed until both sides sign.",
    "Who assays the copper concentrate? Samples are taken at [your loading point] and tested for copper, gold and silver content by [your lab or umpire lab]. Terms go into the contract.",
    "Where do you ship copper concentrate from? We load copper concentrate in bulk or containers at [your port or rail siding] and ship to [your markets]."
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
   "body": "Hello {name},\n\nFor smelters, traders and fabricators looking for a steady copper source. Share your grade window and get an offer with recent assays.\n\nWhat you get with us:\n- Penalty elements known up front: Full assays of payable and penalty elements per lot.\n- Steady monthly tonnage: Shipments planned against our mill schedule.\n- Moisture under control: Concentrate shipped below [your transportable moisture limit].\n- Cathode option: LME-style cathode available where we produce it [your products].\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Copper concentrate with payables and penalties spelled out"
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
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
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
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 },
 {
  "key": "send_concentrate_offtake_contracts",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your concentrate offtake contracts with us:\n\nSmelter or trader: {f:smelter}\nContract type: {f:contract_type}\nAnnual value: {f:annual_value}\nStart date: {f:starts_on}\nExpiry date: {f:expires_on}\nScope and service levels: {f:key_terms}\nNotice period: {f:notice}\nTC and RC terms: {f:tc_rc}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your concentrate offtake contracts details from {company}"
  },
  "kind": "email",
  "title": "Send: concentrate offtake contracts",
  "module_key": "crm"
 },
 {
  "key": "send_concentrate_quality_claims",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your concentrate assay and weight claims with us:\n\nConcentrate lot: {f:lot}\nSmelter: {f:smelter}\nReason: {f:reason}\nDate: {f:dated}\nClaim value: {f:claim_value}\nUmpire assay used: {f:umpire}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your concentrate assay and weight claims details from {company}"
  },
  "kind": "email",
  "title": "Send: concentrate assay and weight claims",
  "module_key": "crm"
 },
 {
  "key": "send_concentrate_shipment",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your concentrate shipment with us:\n\nSmelter: {f:smelter}\nWet (tonnes): {f:wet_tonnes}\nCu (%): {f:cu}\nMoisture (%): {f:moisture}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your concentrate shipment details from {company}"
  },
  "kind": "email",
  "title": "Send: concentrate shipment",
  "module_key": "crm"
 },
 {
  "key": "send_copper_community_grievance",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your community grievances with us:\n\nCommunity: {f:community}\nIssue: {f:issue}\nDate: {f:raised}\nGrievances: {f:grievances}\nClosed: {f:closed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your community grievances details from {company}"
  },
  "kind": "email",
  "title": "Send: community grievances",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'lithium_mining' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining.lithium_mining')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "What Li2O grade do you ship? [your Li2O range]. The offer states exact assay terms.",
    "How much spodumene can you commit to? [your annual spodumene capacity] is available for contract. Spot lots depend on current stockpiles and grade on hand.",
    "How is the spodumene price set? Usually on [your pricing basis, such as a spodumene index], with Li2O grade adjustments set out in the offer. Nothing is fixed until both sides sign.",
    "Who assays the spodumene? Samples are taken at [your loading point] and tested for Li2O, iron and mica content by [your lab or umpire lab]. Terms go into the contract.",
    "Where do you ship spodumene from? We load spodumene in bulk or bags at [your port or rail siding] and ship to [your markets]."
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
   "body": "Hello {name},\n\nFor lithium converters and chemical makers seeking a documented supply. Share your spec and get an offtake offer with recent assays.\n\nWhat you get with us:\n- Li2O and iron per lot: Every shipment assayed for lithia, iron and moisture.\n- Offtake that holds: Volumes agreed for [your contract period] with clear price formula.\n- Origin documents: Mine, processing and export records for battery traceability.\n- Pilot lots: Sample tonnage for your qualification runs.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Spodumene concentrate with the Li2O and iron your converter needs"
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
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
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
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 },
 {
  "key": "send_battery_grade_offtake_agreements",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your battery grade offtake agreements with us:\n\nOfftaker: {f:offtaker}\nContract type: {f:contract_type}\nAnnual value: {f:annual_value}\nEffective from: {f:effective_from}\nRenewal due: {f:renewal_due}\nKey terms and service levels: {f:key_terms}\nNotice period: {f:notice}\nAnnual tonnes: {f:annual_tonnes}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your battery grade offtake agreements details from {company}"
  },
  "kind": "email",
  "title": "Send: battery grade offtake agreements",
  "module_key": "crm"
 },
 {
  "key": "send_community_water_consultation",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your community and water rights consultation with us:\n\nCommunity: {f:community}\nIssue: {f:issue}\nHeld: {f:held}\nAttendees: {f:attendees}\nAgreement reached: {f:agreement}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your community and water rights consultation details from {company}"
  },
  "kind": "email",
  "title": "Send: community and water rights consultation",
  "module_key": "crm"
 },
 {
  "key": "send_lithium_product_claims",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your battery grade product claims with us:\n\nBatch: {f:batch}\nCustomer: {f:customer}\nReason: {f:reason}\nDate: {f:dated}\nTonnes claimed: {f:tonnes_claimed}\nReplaced: {f:replaced}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your battery grade product claims details from {company}"
  },
  "kind": "email",
  "title": "Send: battery grade product claims",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'platinum_mining' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining.platinum_mining')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "Which form do you sell? [your forms, such as concentrate or matte].",
    "How much PGM concentrate can you commit to? [your annual PGM concentrate capacity] is available for contract. Spot lots depend on current stockpiles and grade on hand.",
    "How is the PGM concentrate price set? Usually on [your pricing basis, such as metal price references], with payables per metal and chrome penalties set out in the offer. Nothing is fixed until both sides sign.",
    "Who assays the PGM concentrate? Samples are taken at [your loading point] and tested for platinum, palladium, rhodium and base metal content by [your lab or umpire lab]. Terms go into the contract.",
    "Where do you ship PGM concentrate from? We load PGM concentrate in bags or drums at [your port or rail siding] and ship to [your markets]."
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
   "body": "Hello {name},\n\nFor refiners and approved buyers of platinum group metals. Share your intake terms and get an offer with full metal assays.\n\nWhat you get with us:\n- Each metal assayed: Pt, Pd, Rh, Au and base metals reported per lot.\n- Sampling agreed first: Split samples and umpire lab named in the contract.\n- Secure shipment: Insured transport through [your carrier].\n- Steady output: Lots shipped on our smelter or concentrator schedule.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "PGM concentrate with each metal accounted for"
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
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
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
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 },
 {
  "key": "send_concentrate_purchase_and_toll_agreements",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your concentrate purchase and toll agreements with us:\n\nCounterparty: {f:counterparty}\nContract type: {f:contract_type}\nAnnual value: {f:annual_value}\nStart date: {f:starts_on}\nRenewal due: {f:renewal_due}\nScope and service levels: {f:key_terms}\nNotice period: {f:notice}\nSigned by both parties: {f:signed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your concentrate purchase and toll agreements details from {company}"
  },
  "kind": "email",
  "title": "Send: concentrate purchase and toll agreements",
  "module_key": "crm"
 },
 {
  "key": "send_platinum_community_grievance",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your community grievances with us:\n\nCommunity: {f:community}\nIssue: {f:issue}\nDate: {f:raised}\nGrievances: {f:grievances}\nClosed: {f:closed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your community grievances details from {company}"
  },
  "kind": "email",
  "title": "Send: community grievances",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'zinc_mining' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining.zinc_mining')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "What zinc grade do you produce? [your zinc grade range], stated per lot.",
    "How much zinc concentrate can you commit to? [your annual zinc concentrate capacity] is available for contract. Spot lots depend on current stockpiles and grade on hand.",
    "How is the zinc concentrate price set? Usually on [your pricing basis, such as an LME zinc reference], with treatment charges and iron penalties set out in the offer. Nothing is fixed until both sides sign.",
    "Who assays the zinc concentrate? Samples are taken at [your loading point] and tested for zinc, iron and silver content by [your lab or umpire lab]. Terms go into the contract.",
    "Where do you ship zinc concentrate from? We load zinc concentrate in bulk or containers at [your port or rail siding] and ship to [your markets]."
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
   "body": "Hello {name},\n\nFor zinc smelters and traders. Share your intake limits and get an offer with assays of zinc, iron and penalty elements.\n\nWhat you get with us:\n- Zinc and iron per lot: Assayed at loading with results before arrival.\n- Penalty elements listed: Cadmium, mercury, fluorine and others measured.\n- Moisture under limit: Concentrate filtered and shipped below [your moisture limit].\n- Steady shipments: Lots planned against mill output.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Zinc concentrate with low iron and penalties you know in advance"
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
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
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
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 },
 {
  "key": "send_concentrate_dispatch",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your concentrate dispatch with us:\n\nSmelter: {f:smelter}\nWet (tonnes): {f:wet_tonnes}\nZn (%): {f:zn}\nCadmium (ppm): {f:cadmium_ppm}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your concentrate dispatch details from {company}"
  },
  "kind": "email",
  "title": "Send: concentrate dispatch",
  "module_key": "crm"
 },
 {
  "key": "send_zinc_community_grievance",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your community grievances with us:\n\nCommunity: {f:community}\nIssue: {f:issue}\nDate: {f:raised}\nGrievances: {f:grievances}\nClosed: {f:closed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your community grievances details from {company}"
  },
  "kind": "email",
  "title": "Send: community grievances",
  "module_key": "crm"
 },
 {
  "key": "send_zinc_concentrate_claims",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your concentrate claims with us:\n\nLot: {f:lot}\nSmelter: {f:smelter}\nReason: {f:reason}\nDate: {f:dated}\nClaim value: {f:claim_value}\nSettled: {f:settled}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your concentrate claims details from {company}"
  },
  "kind": "email",
  "title": "Send: concentrate claims",
  "module_key": "crm"
 },
 {
  "key": "send_zinc_concentrate_offtake_contracts",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your zinc concentrate offtake contracts with us:\n\nSmelter or trader: {f:smelter}\nContract type: {f:contract_type}\nAnnual value: {f:annual_value}\nStart date: {f:starts_on}\nExpiry date: {f:expires_on}\nKey terms and service levels: {f:key_terms}\nNotice period: {f:notice}\nPenalty element terms: {f:penalty_terms}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your zinc concentrate offtake contracts details from {company}"
  },
  "kind": "email",
  "title": "Send: zinc concentrate offtake contracts",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'gemstone_mining' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining.gemstone_mining')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "Which stones do you mine? [your gemstone types and colours].",
    "Is there a minimum purchase? [your minimum lot or order].",
    "How are stones shipped? Insured shipping through [your carrier], with export papers.",
    "Can I return a lot? Ask about [your return terms] before you pay.",
    "Are stones treated? We state the treatment status of every lot."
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
   "body": "Hello {name},\n\nFor cutters, jewellers and dealers buying rough direct. Tell us the stones and sizes and we send current lots with photos and origin details.\n\nWhat you get with us:\n- Direct from our mine: Stones sold by us, with mine location stated.\n- Untreated rough: We state any treatment honestly, our rough is [your treatment status].\n- Video and weight per lot: Each lot listed with weight, photos and video under daylight.\n- Return window: Ask about [your return terms] before you pay.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Rough gemstones from the mine, with origin you can tell clients"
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
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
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
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 },
 {
  "key": "send_export_permit",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your export permit with us:\n\nLot: {f:lot}\nPermit number: {f:permit_no}\nDate issued: {f:issued}\nDeclared value: {f:value}\nRoyalty paid: {f:royalty_paid}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your export permit details from {company}"
  },
  "kind": "email",
  "title": "Send: export permit",
  "module_key": "crm"
 },
 {
  "key": "send_gem_buyer_claims",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your buyer returns and claims with us:\n\nLot: {f:lot}\nBuyer: {f:buyer}\nReason: {f:reason}\nDate: {f:dated}\nCarats returned: {f:carats_returned}\nRefunded: {f:refunded}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your buyer returns and claims details from {company}"
  },
  "kind": "email",
  "title": "Send: buyer returns and claims",
  "module_key": "crm"
 },
 {
  "key": "send_gem_sale",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your gem sale with us:\n\nBuyer: {f:buyer}\nSold: {f:sold}\nCarats sold: {f:carats_sold}\nPrice per carat: {f:price_per_carat}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your gem sale details from {company}"
  },
  "kind": "email",
  "title": "Send: gem sale",
  "module_key": "crm"
 },
 {
  "key": "send_mining_partner_and_buyer_agreements",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your mining partner and buyer agreements with us:\n\nPartner or buyer: {f:partner}\nContract type: {f:contract_type}\nAnnual value: {f:annual_value}\nEffective from: {f:effective_from}\nExpiry date: {f:expires_on}\nScope and service levels: {f:key_terms}\nNotice period: {f:notice}\nExecuted copy held: {f:signed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your mining partner and buyer agreements details from {company}"
  },
  "kind": "email",
  "title": "Send: mining partner and buyer agreements",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'tin_mining' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining.tin_mining')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "Are you part of a traceability scheme? We follow [your scheme or audit]. Ask for the documents.",
    "How much tin concentrate can you commit to? [your annual tin concentrate capacity] is available for contract. Spot lots depend on current stockpiles and grade on hand.",
    "How is the tin concentrate price set? Usually on [your pricing basis, such as an LME tin reference], with impurity penalties set out in the offer. Nothing is fixed until both sides sign.",
    "Who assays the tin concentrate? Samples are taken at [your loading point] and tested for tin content and impurity levels by [your lab or umpire lab]. Terms go into the contract.",
    "Where do you ship tin concentrate from? We load tin concentrate in bags at [your port or rail siding] and ship to [your markets]."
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
   "body": "Hello {name},\n\nFor tin smelters and traders who must show responsible sourcing. Share your grade window and get an offer with tags and assays.\n\nWhat you get with us:\n- Tagged from mine to port: Bags tagged and logged under [your traceability scheme].\n- Sn grade per lot: Cassiterite concentrate assayed for tin and impurities.\n- Clean shipping papers: Export and origin documents ready before loading.\n- Regular lots: Monthly lots from our processing plant.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Tin concentrate with conflict-free papers your smelter needs"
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
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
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
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 },
 {
  "key": "send_tin_community_grievance",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your community grievances with us:\n\nCommunity: {f:community}\nIssue: {f:issue}\nDate: {f:raised}\nGrievances: {f:grievances}\nClosed: {f:closed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your community grievances details from {company}"
  },
  "kind": "email",
  "title": "Send: community grievances",
  "module_key": "crm"
 },
 {
  "key": "send_tin_concentrate_sales_contracts",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your tin concentrate sales contracts with us:\n\nBuyer: {f:buyer}\nContract type: {f:contract_type}\nAnnual value: {f:annual_value}\nEffective from: {f:effective_from}\nExpiry date: {f:expires_on}\nKey obligations: {f:key_terms}\nNotice period: {f:notice}\nExecuted copy held: {f:signed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your tin concentrate sales contracts details from {company}"
  },
  "kind": "email",
  "title": "Send: tin concentrate sales contracts",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'gold_mining' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining.gold_mining')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "Do you meet responsible gold rules? We follow [your standards and checks] and share documents with your compliance team.",
    "How much gold doré can you commit to? [your annual gold doré capacity] is available for contract. Spot lots depend on current stockpiles and grade on hand.",
    "How is the gold doré price set? Usually on [your pricing basis, such as an LBMA price], with refining charges set out in the offer. Nothing is fixed until both sides sign.",
    "Who assays the gold doré? Samples are taken at [your loading point] and tested for gold and silver content by [your lab or umpire lab]. Terms go into the contract.",
    "Where do you ship gold doré from? We load gold doré under secure escort at [your port or rail siding] and ship to [your markets]."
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
   "body": "Hello {name},\n\nFor refiners and approved bullion buyers. Share your intake rules and we send an offer with assay, export and origin documents.\n\nWhat you get with us:\n- Full origin file: Mine licence, export permit and chain of custody prepared per shipment.\n- Assay before shipment: Gold and silver content tested at [your lab] with a split for the refiner.\n- Secure logistics: Shipment through [your secure carrier] with insurance.\n- Regular schedule: Monthly or quarterly shipments from our plant.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Doré bars with clean origin papers your refiner accepts"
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
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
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
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 },
 {
  "key": "send_gold_community_grievance",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your community grievances with us:\n\nCommunity: {f:community}\nIssue: {f:issue}\nDate: {f:raised}\nGrievances: {f:grievances}\nClosed: {f:closed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your community grievances details from {company}"
  },
  "kind": "email",
  "title": "Send: community grievances",
  "module_key": "crm"
 },
 {
  "key": "send_refining_and_security_contracts",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your refining and security contracts with us:\n\nCounterparty: {f:counterparty}\nContract type: {f:contract_type}\nAnnual value: {f:annual_value}\nStart date: {f:starts_on}\nEnd date: {f:ends_on}\nScope and service levels: {f:key_terms}\nNotice period: {f:notice}\nCountersigned: {f:signed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your refining and security contracts details from {company}"
  },
  "kind": "email",
  "title": "Send: refining and security contracts",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'silver_mining' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining.silver_mining')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "What silver grade do you produce? [your silver grade range], confirmed per lot.",
    "How much silver can you commit to? [your annual silver capacity] is available for contract. Spot lots depend on current stockpiles and grade on hand.",
    "How is the silver price set? Usually on [your pricing basis, such as an LBMA silver price], with refining or treatment charges set out in the offer. Nothing is fixed until both sides sign.",
    "Who assays the silver? Samples are taken at [your loading point] and tested for silver content and by-product metals by [your lab or umpire lab]. Terms go into the contract.",
    "Where do you ship silver from? We load silver in bulk, bags or as doré at [your port or rail siding] and ship to [your markets]."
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
   "body": "Hello {name},\n\nFor refiners, smelters and traders buying silver concentrate or doré. Share your terms and get an offer with recent assays.\n\nWhat you get with us:\n- Silver stated per lot: Payable silver and gold measured at loading.\n- Concentrate or doré: Sold as [your product forms].\n- Origin documents: Licence, export and chain of custody papers ready.\n- Shipment plan: Lots booked on a monthly schedule.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Silver from our mine, with assay and origin you can check"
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
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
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
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 },
 {
  "key": "send_concentrate_and_dore_sales_contracts",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your concentrate and dore sales contracts with us:\n\nSmelter or refiner: {f:buyer}\nContract type: {f:contract_type}\nContract value: {f:contract_value}\nEffective from: {f:effective_from}\nExpiry date: {f:expires_on}\nKey terms and service levels: {f:key_terms}\nNotice period: {f:notice}\nPayable silver terms: {f:payable_terms}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your concentrate and dore sales contracts details from {company}"
  },
  "kind": "email",
  "title": "Send: concentrate and dore sales contracts",
  "module_key": "crm"
 },
 {
  "key": "send_silver_buyer_claims",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your dore and concentrate claims with us:\n\nLot: {f:lot}\nRefiner or smelter: {f:buyer}\nReason: {f:reason}\nDate: {f:dated}\nClaim value: {f:claim_value}\nSettled: {f:settled}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your dore and concentrate claims details from {company}"
  },
  "kind": "email",
  "title": "Send: dore and concentrate claims",
  "module_key": "crm"
 },
 {
  "key": "send_silver_community_grievance",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your community grievances with us:\n\nCommunity: {f:community}\nIssue: {f:issue}\nDate: {f:raised}\nGrievances: {f:grievances}\nClosed: {f:closed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your community grievances details from {company}"
  },
  "kind": "email",
  "title": "Send: community grievances",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'uranium_mining' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining.uranium_mining')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "Who can buy from you? Only licensed utilities, converters and traders. We check licences before any offer.",
    "How far ahead do you contract? Usually [your contract horizon]. Spot volumes are limited.",
    "Where is delivery made? At [your converter or delivery point], under the contract terms.",
    "How is the price set? On [your pricing basis], agreed in the contract."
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
   "body": "Hello {name},\n\nFor utilities, converters and licensed traders planning long-term fuel. Share your volumes and timing and our team will open a discussion.\n\nWhat you get with us:\n- Long-term contracts: Volumes planned over [your contract horizon].\n- Safeguards and licences: We work within [your national regulator] rules and share required records.\n- Licensed transport: Shipment through approved carriers and routes.\n- Clear delivery points: Delivery to [your converter or delivery point].\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Uranium concentrate supply planned years ahead"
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
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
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
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 },
 {
  "key": "send_bioassay_urinalysis",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your bioassay urinalysis with us:\n\nWorker: {f:worker}\nDate sampled: {f:sampled}\nUranium in urine (ug/l): {f:uranium_ug_l}\nAction level exceeded: {f:action_level}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your bioassay urinalysis details from {company}"
  },
  "kind": "email",
  "title": "Send: bioassay urinalysis",
  "module_key": "crm"
 },
 {
  "key": "send_radioactive_transport_consignment",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your radioactive transport consignment with us:\n\nConsignment: {f:consignment}\nUN number: {f:un_number}\nDate shipped: {f:shipped}\nDrums: {f:drums}\nTransport index: {f:transport_index}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your radioactive transport consignment details from {company}"
  },
  "kind": "email",
  "title": "Send: radioactive transport consignment",
  "module_key": "crm"
 },
 {
  "key": "send_uranium_sales_and_conversion_contracts",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your uranium sales and conversion contracts with us:\n\nUtility or converter: {f:utility}\nContract type: {f:contract_type}\nContract value: {f:contract_value}\nEffective from: {f:effective_from}\nExpiry date: {f:expires_on}\nKey terms and service levels: {f:key_terms}\nNotice period: {f:notice}\nContract lb U3O8: {f:lbs}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your uranium sales and conversion contracts details from {company}"
  },
  "kind": "email",
  "title": "Send: uranium sales and conversion contracts",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'lead_mining' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining.lead_mining')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "What lead grade do you produce? [your lead and silver grade range], stated per lot.",
    "How much lead concentrate can you commit to? [your annual lead concentrate capacity] is available for contract. Spot lots depend on current stockpiles and grade on hand.",
    "How is the lead concentrate price set? Usually on [your pricing basis, such as an LME lead reference], with silver credits and bismuth penalties set out in the offer. Nothing is fixed until both sides sign.",
    "Who assays the lead concentrate? Samples are taken at [your loading point] and tested for lead and silver content by [your lab or umpire lab]. Terms go into the contract.",
    "Where do you ship lead concentrate from? We load lead concentrate in bulk or containers at [your port or rail siding] and ship to [your markets]."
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
   "body": "Hello {name},\n\nFor smelters and traders buying lead concentrate. Share your intake limits and get an offer with recent assays and silver content.\n\nWhat you get with us:\n- Silver content stated: Payable silver measured per lot.\n- Penalty elements listed: Full assay of arsenic, antimony, mercury and others.\n- Safe handling: Bagged or bulk shipment with [your dust control and safety steps].\n- Regular lots: Shipments planned against mill output.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Lead concentrate with silver credits and penalties clear"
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
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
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
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 },
 {
  "key": "send_lead_community_grievance",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your community grievances with us:\n\nCommunity: {f:community}\nIssue: {f:issue}\nDate: {f:raised}\nGrievances: {f:grievances}\nClosed: {f:closed}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your community grievances details from {company}"
  },
  "kind": "email",
  "title": "Send: community grievances",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok
union all
select 'iron_ore_mining' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('mining_2.mining.iron_ore_mining')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl$[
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
    "What Fe grade do you ship? Our products run [your Fe range]. The offer states the guaranteed grade.",
    "How much iron ore can you commit to? [your annual iron ore capacity] is available for contract. Spot lots depend on current stockpiles and grade on hand.",
    "How is the iron ore price set? Usually on [your pricing basis, such as an iron ore index], with Fe value scales and impurity penalties set out in the offer. Nothing is fixed until both sides sign.",
    "Who assays the iron ore? Samples are taken at [your loading point] and tested for Fe content, silica, alumina and phosphorus by [your lab or umpire lab]. Terms go into the contract.",
    "Where do you ship iron ore from? We load iron ore in bulk at [your port or rail siding] and ship to [your markets]."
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
   "body": "Hello {name},\n\nFor steel mills, pellet plants and traders. Share your Fe, silica and alumina window and get an offer with recent shipment assays.\n\nWhat you get with us:\n- Grade by product: Fines, lump and pellet feed sold to set specs [your specs].\n- Low impurity blending: Ore blended from pit blocks to hold silica and alumina.\n- Load-port assays: Independent sampling at loading, results before arrival.\n- Capesize or rail: Shipments sized to your port and plant.\n\nReply any time if you have a question.\n\n{company}",
   "subject": "Iron ore at the Fe grade your blast furnace plans for"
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
   "body": "Hello {name},\n\nYour sales order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
   "subject": "Your sales order is booked for {date}"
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
   "body": "Reminder: your sales order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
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
  "key": "pack_message",
  "body": {
   "body": "{company}: loading of {quantity} t for {buyer} on {date}. Weighbridge tickets will follow."
  },
  "kind": "sms",
  "title": "Loading notice",
  "module_key": "supply_chain"
 },
 {
  "key": "send_fatigue_and_fitness",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your fatigue and fitness for work with us:\n\nOperator: {f:operator}\nAlcohol test: {f:alcohol_test}\nDate checked: {f:checked}\nHours awake: {f:hours_awake}\nFit for work: {f:fit_for_work}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your fatigue and fitness for work details from {company}"
  },
  "kind": "email",
  "title": "Send: fatigue and fitness for work",
  "module_key": "crm"
 },
 {
  "key": "send_ore_shipment_claims",
  "body": {
   "body": "Hello {name},\n\nHere are the details of your ore shipment quality claims with us:\n\nShipment: {f:shipment}\nSteel mill: {f:buyer}\nReason: {f:reason}\nDate: {f:dated}\nClaim value: {f:claim_value}\nSettled: {f:settled}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
   "subject": "Your ore shipment quality claims details from {company}"
  },
  "kind": "email",
  "title": "Send: ore shipment quality claims",
  "module_key": "crm"
 }
]$tpl$::jsonb) e) ok