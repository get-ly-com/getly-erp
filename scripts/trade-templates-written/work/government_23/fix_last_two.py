import json
import os

# Complete templates for municipal_government from SQL output
municipal_full = [
  {"key":"invoice_sent","body":{"body":"Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.","subject":"Invoice {invoice_no} from {company}"},"kind":"email","title":"Invoice sent","module_key":"accounting"},
  {"key":"receipt","body":{"body":"Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.","subject":"Thank you, payment received"},"kind":"email","title":"Payment receipt","module_key":"accounting"},
  {"key":"reminder_1","body":{"body":"Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.","subject":"Reminder: invoice {invoice_no} is due"},"kind":"email","title":"Payment reminder (friendly)","module_key":"accounting"},
  {"key":"reminder_2","body":{"body":"Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.","subject":"Invoice {invoice_no} is now overdue"},"kind":"email","title":"Payment reminder (overdue)","module_key":"accounting"},
  {"key":"reminder_final","body":{"body":"Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.","subject":"Final notice: invoice {invoice_no}"},"kind":"email","title":"Final notice","module_key":"accounting"},
  {"key":"common","body":{"replies":["Thanks, I am looking into this now.","Could you send your purchase order number so I can check?","Sorry for the trouble. Here is what we will do: ...","Glad that is sorted. Anything else?"]},"kind":"canned","title":"Saved replies","module_key":"chat"},
  {"key":"trade_faq","body":{"replies":["Is it suitable for a small municipality? Yes, start with users and services needed.","Can residents use it on their phone? Yes, works on phones and computers.","Where is data kept? Your hosting location, per data protection rules.","What does it cost? Depends on population and services used."]},"kind":"canned","title":"Answers to common questions","module_key":"chat"},
  {"key":"auto_reply","body":{"body":"Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."},"kind":"sms","title":"Out-of-hours reply","module_key":"chat"},
  {"key":"case_update","body":{"body":"{company}: your case {ref} has been updated. Status: {status}."},"kind":"sms","title":"Case update","module_key":"chat"},
  {"key":"pack_message","body":{"body":"{company}: we received your request {ref}. Reply within {days} working days."},"kind":"sms","title":"Request received","module_key":"chat"},
  {"key":"renewal_due","body":{"body":"Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.","subject":"Your agreement renews on {renewal_date}"},"kind":"email","title":"Renewal coming up","module_key":"contracts"},
  {"key":"birthday","body":{"body":"Hello {name},\n\nEveryone at {company} wishes you a happy birthday.","subject":"Happy birthday from {company}"},"kind":"email","title":"Birthday greeting","module_key":"crm"},
  {"key":"review_ask","body":{"body":"Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps us improve.","subject":"How did we do?"},"kind":"email","title":"Ask for a review","module_key":"crm"},
  {"key":"send_building_permits","body":{"body":"Hello {name},\n\nYour building permits details:\n\nApplication: {f:application_number}\nType: {f:permit_type}\nDecision date: {f:decision_date}\nFloor area: {f:floor_area_m}\n\nCorrect anything needed. {company}","subject":"Your building permits details from {company}"},"kind":"email","title":"Send: building permits","module_key":"crm"},
  {"key":"thank_you","body":{"body":"Hello {name},\n\nThank you for your request. We hope everything was as expected. Reply if not.","subject":"Thank you from {company}"},"kind":"email","title":"Thank you after Request","module_key":"crm"},
  {"key":"trade_welcome","body":{"body":"Hello {name},\n\nFor municipal authorities. Book a demo of our system.\n\nWhat you get:\n- Resident requests in one place\n- Local fees tracked and billed\n- Records searchable\n- Status updates for residents\n\nReply with questions.\n\n{company}","subject":"Residents get answers"},"kind":"email","title":"Welcome, in your words","module_key":"crm"},
  {"key":"welcome","body":{"body":"Dear {name},\n\nThank you for contacting {company}. Your reference is {ref}. Response time: {days} working days.","subject":"Welcome to {company}"},"kind":"email","title":"Welcome new Resident","module_key":"crm"},
  {"key":"win_back","body":{"body":"Hello {name},\n\nIt has been a while. Here is what is new and we would love to work with you again.","subject":"We miss you at {company}"},"kind":"email","title":"Win back a lapsed Resident","module_key":"crm"},
  {"key":"thank_you_sms","body":{"body":"Thanks for your request with {company}, {name}. Reply if you need anything."},"kind":"sms","title":"Thank-you text","module_key":"crm"},
  {"key":"first_touch","body":{"body":"Hello {name},\n\nI noticed {reason}. {company} helps with this. Worth a call?","subject":"Municipal support for {lead_company}"},"kind":"email","title":"First touch to a lead","module_key":"discovery"},
  {"key":"follow_up","body":{"body":"Hello {name},\n\nFollowing up on my note. If not the right time, reply and I will reconnect later.","subject":"Following up"},"kind":"email","title":"Lead follow-up","module_key":"discovery"},
  {"key":"newsletter","body":{"body":"Hello {name},\n\nNews from {company} this month: {news}.\n\nSee you soon.","subject":"News from {company} this month"},"kind":"email","title":"Monthly newsletter","module_key":"marketing"},
  {"key":"offer","body":{"body":"Hello {name},\n\n{offer_text}\n\nEnds {end_date}.","subject":"{offer_title} at {company}"},"kind":"email","title":"Seasonal offer","module_key":"marketing"},
  {"key":"offer_sms","body":{"body":"{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."},"kind":"sms","title":"Offer text","module_key":"marketing"},
  {"key":"quote_follow","body":{"body":"Hello {name},\n\nQuestions about quote {quote_no}? Happy to adjust to your needs.","subject":"Question on your quote?"},"kind":"email","title":"Quote follow-up","module_key":"revenue"},
  {"key":"quote_sent","body":{"body":"Hello {name},\n\nYour quote {quote_no} for {total} is attached. Valid until {valid_until}. Reply to accept.","subject":"Your quote from {company}"},"kind":"email","title":"Quote sent","module_key":"revenue"},
  {"key":"confirmed","body":{"body":"Hello {name},\n\nYour request is confirmed for {date} at {time}. Add to calendar: {link}. Use link to modify.","subject":"Your request confirmed for {date}"},"kind":"email","title":"Booking confirmed","module_key":"scheduler"},
  {"key":"no_show","body":{"body":"Hello {name},\n\nWe had you booked for {time} today. Reschedule here: {link}","subject":"Request not completed"},"kind":"email","title":"Missed booking","module_key":"scheduler"},
  {"key":"recall","body":{"body":"Dear {name},\n\nTime for your next {service}. Schedule here: {link}\n\n{company}","subject":"Schedule your next {service}"},"kind":"email","title":"Time to book again","module_key":"scheduler"},
  {"key":"reminder","body":{"body":"Dear {name},\n\nReminder: {service} on {date} at {time}.\n\nTo modify, reply. {company}","subject":"Reminder: {service} on {date}"},"kind":"email","title":"Appointment reminder email","module_key":"scheduler"},
  {"key":"reminder_24h","body":{"body":"Reminder: your request with {company} tomorrow at {time}. Reply C to confirm, R to reschedule."},"kind":"sms","title":"Reminder 24 hours before","module_key":"scheduler"},
  {"key":"reminder_2h","body":{"body":"See you at {time} today at {company}."},"kind":"sms","title":"Reminder 2 hours before","module_key":"scheduler"}
]

# Complete templates for public_transportation from SQL output
transport_full = [
  {"key":"invoice_sent","body":{"body":"Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.","subject":"Invoice {invoice_no} from {company}"},"kind":"email","title":"Invoice sent","module_key":"accounting"},
  {"key":"receipt","body":{"body":"Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.","subject":"Thank you, payment received"},"kind":"email","title":"Payment receipt","module_key":"accounting"},
  {"key":"reminder_1","body":{"body":"Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.","subject":"Reminder: invoice {invoice_no} is due"},"kind":"email","title":"Payment reminder (friendly)","module_key":"accounting"},
  {"key":"reminder_2","body":{"body":"Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.","subject":"Invoice {invoice_no} is now overdue"},"kind":"email","title":"Payment reminder (overdue)","module_key":"accounting"},
  {"key":"reminder_final","body":{"body":"Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.","subject":"Final notice: invoice {invoice_no}"},"kind":"email","title":"Final notice","module_key":"accounting"},
  {"key":"common","body":{"replies":["Thanks, I am investigating now.","Send your trip number so I can check.","Sorry for the trouble. Here is what we will do: ...","Glad that is sorted. Anything else?"]},"kind":"canned","title":"Saved replies","module_key":"chat"},
  {"key":"trade_faq","body":{"replies":["Do you need live vehicle data? Yes, helps show actual run times.","Does the review cover rail? Yes, all modes covered.","Will drivers and unions be involved? We recommend it.","How is it priced? By network size, fixed fee confirmed before start."]},"kind":"canned","title":"Answers to common questions","module_key":"chat"},
  {"key":"auto_reply","body":{"body":"Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."},"kind":"sms","title":"Out-of-hours reply","module_key":"chat"},
  {"key":"case_update","body":{"body":"{company}: your case {ref} has been updated. Status: {status}."},"kind":"sms","title":"Case update","module_key":"chat"},
  {"key":"renewal_due","body":{"body":"Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.","subject":"Your agreement renews on {renewal_date}"},"kind":"email","title":"Renewal coming up","module_key":"contracts"},
  {"key":"birthday","body":{"body":"Hello {name},\n\nEveryone at {company} wishes you a happy birthday.","subject":"Happy birthday from {company}"},"kind":"email","title":"Birthday greeting","module_key":"crm"},
  {"key":"review_ask","body":{"body":"Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps us improve.","subject":"How did we do?"},"kind":"email","title":"Ask for a review","module_key":"crm"},
  {"key":"send_accessibility_requests","body":{"body":"Hello {name},\n\nAccessibility assistance details:\n\nPassenger: {f:passenger}\nAssistance: {f:assistance}\nJourneys: {f:journeys}\nProvided: {f:provided}\n\nCorrect anything needed. {company}","subject":"Your accessibility assistance details from {company}"},"kind":"email","title":"Send: accessibility assistance","module_key":"crm"},
  {"key":"thank_you","body":{"body":"Hello {name},\n\nThank you for your trip. We hope everything was as expected. Reply if not.","subject":"Thank you from {company}"},"kind":"email","title":"Thank you after Trip","module_key":"crm"},
  {"key":"trade_welcome","body":{"body":"Hello {name},\n\nFor transport operators. Request a schedule review.\n\nWhat you get:\n- Schedules matched to real running times\n- Maintenance planned before failures\n- Driver rostering checked\n- Passenger information reliable\n\nReply with questions.\n\n{company}","subject":"Buses that run on time"},"kind":"email","title":"Welcome, in your words","module_key":"crm"},
  {"key":"welcome","body":{"body":"Dear {name},\n\nThank you for contacting {company}. Your reference is {ref}. Response time: {days} working days.","subject":"Welcome to {company}"},"kind":"email","title":"Welcome new Shipper","module_key":"crm"},
  {"key":"win_back","body":{"body":"Hello {name},\n\nIt has been a while. Here is what is new and we would love to work with you again.","subject":"We miss you at {company}"},"kind":"email","title":"Win back a lapsed Shipper","module_key":"crm"},
  {"key":"thank_you_sms","body":{"body":"Thanks for your trip with {company}, {name}. Reply if you need anything."},"kind":"sms","title":"Thank-you text","module_key":"crm"},
  {"key":"first_touch","body":{"body":"Hello {name},\n\nI noticed {reason}. {company} helps with this. Worth a call?","subject":"Transport support for {lead_company}"},"kind":"email","title":"First touch to a lead","module_key":"discovery"},
  {"key":"follow_up","body":{"body":"Hello {name},\n\nFollowing up on my note. If not the right time, reply and I will reconnect later.","subject":"Following up"},"kind":"email","title":"Lead follow-up","module_key":"discovery"},
  {"key":"arrived","body":{"body":"{company}: {technician} has arrived for your job."},"kind":"sms","title":"Technician arrived","module_key":"field"},
  {"key":"done","body":{"body":"{company}: your job is done. Thank you, {name}. How did we do? {link}"},"kind":"sms","title":"Job done, rate us","module_key":"field"},
  {"key":"on_way","body":{"body":"{company}: {technician} is on the way and should arrive around {eta}."},"kind":"sms","title":"Technician on the way","module_key":"field"},
  {"key":"pack_message","body":{"body":"{company}: truck {vehicle} is on route, ETA {eta}."},"kind":"sms","title":"Trip update","module_key":"field"},
  {"key":"newsletter","body":{"body":"Hello {name},\n\nNews from {company} this month: {news}.\n\nSee you soon.","subject":"News from {company} this month"},"kind":"email","title":"Monthly newsletter","module_key":"marketing"},
  {"key":"offer","body":{"body":"Hello {name},\n\n{offer_text}\n\nEnds {end_date}.","subject":"{offer_title} at {company}"},"kind":"email","title":"Seasonal offer","module_key":"marketing"},
  {"key":"offer_sms","body":{"body":"{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."},"kind":"sms","title":"Offer text","module_key":"marketing"},
  {"key":"quote_follow","body":{"body":"Hello {name},\n\nQuestions about quote {quote_no}? Happy to adjust to your needs.","subject":"Question on your quote?"},"kind":"email","title":"Quote follow-up","module_key":"revenue"},
  {"key":"quote_sent","body":{"body":"Hello {name},\n\nYour quote {quote_no} for {total} is attached. Valid until {valid_until}. Reply to accept.","subject":"Your quote from {company}"},"kind":"email","title":"Quote sent","module_key":"revenue"},
  {"key":"confirmed","body":{"body":"Hello {name},\n\nYour trip is confirmed for {date} at {time}. Add to calendar: {link}. Use link to modify.","subject":"Your trip confirmed for {date}"},"kind":"email","title":"Booking confirmed","module_key":"scheduler"},
  {"key":"no_show","body":{"body":"Hello {name},\n\nWe had you booked for {time} today. Reschedule here: {link}","subject":"Trip not completed"},"kind":"email","title":"Missed booking","module_key":"scheduler"},
  {"key":"recall","body":{"body":"Dear {name},\n\nTime for your next {service}. Schedule here: {link}\n\n{company}","subject":"Schedule your next {service}"},"kind":"email","title":"Time to book again","module_key":"scheduler"},
  {"key":"reminder","body":{"body":"Dear {name},\n\nReminder: {service} on {date} at {time}.\n\nTo modify, reply. {company}","subject":"Reminder: {service} on {date}"},"kind":"email","title":"Appointment reminder email","module_key":"scheduler"},
  {"key":"reminder_24h","body":{"body":"Reminder: your trip with {company} tomorrow at {time}. Reply C to confirm, R to reschedule."},"kind":"sms","title":"Reminder 24 hours before","module_key":"scheduler"},
  {"key":"reminder_2h","body":{"body":"See you at {time} today at {company}."},"kind":"sms","title":"Reminder 2 hours before","module_key":"scheduler"}
]

base_dir = r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written"

# Save municipal government
mun_code = "government_23.government.municipal_government"
with open(os.path.join(base_dir, "in", f"{mun_code}.json"), "w", encoding="utf-8") as f:
    json.dump(municipal_full, f, ensure_ascii=False)
with open(os.path.join(base_dir, "out", f"{mun_code}.json"), "w", encoding="utf-8") as f:
    json.dump(municipal_full, f, ensure_ascii=False)

print(f"Municipal government: {len(municipal_full)} templates")

# Save public transportation
trans_code = "government_23.public_services.public_transportation"
with open(os.path.join(base_dir, "in", f"{trans_code}.json"), "w", encoding="utf-8") as f:
    json.dump(transport_full, f, ensure_ascii=False)
with open(os.path.join(base_dir, "out", f"{trans_code}.json"), "w", encoding="utf-8") as f:
    json.dump(transport_full, f, ensure_ascii=False)

print(f"Public transportation: {len(transport_full)} templates")
