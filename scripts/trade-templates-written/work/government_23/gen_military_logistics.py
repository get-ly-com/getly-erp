import json

# Read input
in_path = r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written\in\government_23.defense_security.military_logistics.json"
with open(in_path, "r", encoding="utf-8") as f:
    templates = json.load(f)

# Rewrite templates for military logistics - carefully preserving all placeholders
rewrites = {
    "invoice_sent": {
        "body": "Hello {name},\n\nMovement invoice {invoice_no} for {total} is due on {due_date}.\nPayment details are available through the secure portal below.\n\nThank you for choosing {company}.",
        "subject": "Movement invoice {invoice_no} from {company}"
    },
    "receipt": {
        "body": "Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.",
        "subject": "Thank you, payment received"
    },
    "reminder_1": {
        "body": "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.",
        "subject": "Reminder: invoice {invoice_no} is due"
    },
    "reminder_2": {
        "body": "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Immediate payment is required. Contact us if there is a dispute.",
        "subject": "Invoice {invoice_no} is now overdue"
    },
    "reminder_final": {
        "body": "Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.",
        "subject": "Final notice: invoice {invoice_no}"
    },
    "common": {
        "replies": ["Acknowledged. We are investigating now.", "Please provide the consignment reference number.", "We will resolve this. Here is what happens next: ...", "Confirmed. Anything else needed?"]
    },
    "trade_faq": {
        "replies": ["Controlled goods classification: tell us the UNECE classification and we confirm compatibility.", "Coverage area: [your region/routes]. Routes, timescales and security requirements vary.", "Urgent movement: based on classification and destination. Provide deadline and we advise feasibility.", "Delays are communicated immediately with cause and revised delivery time."]
    },
    "auto_reply": {
        "body": "Message received by {company}. We respond during business hours {open_time}. Emergency contact: [your number]."
    },
    "case_update": {
        "body": "{company}: consignment {ref} status update: {status}."
    },
    "renewal_due": {
        "body": "Hello {name},\n\nYour movement support agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.",
        "subject": "Your agreement renews on {renewal_date}"
    },
    "birthday": {
        "body": "Hello {name},\n\nEveryone at {company} wishes you a happy birthday.",
        "subject": "Happy birthday from {company}"
    },
    "review_ask": {
        "body": "Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? Your feedback helps us improve.",
        "subject": "How did we do?"
    },
    "send_cls_agreements": {
        "body": "Hello {name},\n\nYour contractor logistics support agreement details:\n\nContractor: {f:contractor}\nFleet/system: {f:fleet}\nAvailability: {f:availability_target}\nValue: {f:contract_value}\nRenewal: {f:renewal_date}\n\nCorrect anything needed. {company}",
        "subject": "Your contractor logistic support agreements details from {company}"
    },
    "thank_you": {
        "body": "Hello {name},\n\nThank you for the consignment with {company}. All items accounted for at delivery. Contact us if issues arise.",
        "subject": "Thank you from {company}"
    },
    "trade_welcome": {
        "body": "Hello {name},\n\nFor defense movements: authorized equipment, supplies, and materials from origin to destination.\n\nWhat you get with us:\n- Secure accountability: each handover signed, timed, recorded\n- Documents prepared before loading: Movement and customs papers for controlled goods are checked against [your regulations] before dispatch.\n- Live position on request: You can see where your consignment is and when it is expected.\n- Secure storage between moves: Goods are held in [your storage facilities] with access logging.\n\nReply any time if you have a question.\n\n{company}",
        "subject": "Your consignment delivered, with custody proven at every handover"
    },
    "welcome": {
        "body": "Dear {name},\n\nThank you for contacting {company}. Your reference is {ref}. We aim to reply within {days} working days.",
        "subject": "Welcome to {company}"
    },
    "win_back": {
        "body": "Hello {name},\n\nIt has been a while since your last trip with {company}. We have new capacity and would love to work with you again.",
        "subject": "We miss you at {company}"
    },
    "thank_you_sms": {
        "body": "Thanks for your trip with {company}, {name}. Reply here if you need anything."
    },
    "first_touch": {
        "body": "Hello {name},\n\nI noticed {reason}. {company} has capacity for this. Worth a brief call?",
        "subject": "A quick idea for {lead_company}"
    },
    "follow_up": {
        "body": "Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.",
        "subject": "Following up"
    },
    "arrived": {
        "body": "{company}: {technician} has arrived for your job."
    },
    "done": {
        "body": "{company}: your job is done. Thank you, {name}. How did we do? {link}"
    },
    "on_way": {
        "body": "{company}: {technician} is on the way and should arrive around {eta}."
    },
    "pack_message": {
        "body": "{company}: truck {vehicle} is on route, ETA {eta}."
    },
    "newsletter": {
        "body": "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon.",
        "subject": "News from {company} this month"
    },
    "offer": {
        "body": "Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}.",
        "subject": "{offer_title} at {company}"
    },
    "offer_sms": {
        "body": "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."
    },
    "quote_follow": {
        "body": "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need.",
        "subject": "Any questions about your quote?"
    },
    "quote_sent": {
        "body": "Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead.",
        "subject": "Your quote from {company}"
    },
    "confirmed": {
        "body": "Hello {name},\n\nYour trip is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
        "subject": "Your trip is booked for {date}"
    },
    "no_show": {
        "body": "Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?",
        "subject": "We missed you today"
    },
    "recall": {
        "body": "Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}",
        "subject": "Time to book your next {service}"
    },
    "reminder": {
        "body": "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}",
        "subject": "Reminder: {service} on {date}"
    },
    "reminder_24h": {
        "body": "Reminder: your trip with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."
    },
    "reminder_2h": {
        "body": "See you at {time} today at {company}."
    }
}

# Apply rewrites
for t in templates:
    key = t["key"]
    if key in rewrites:
        if isinstance(t["body"], dict):
            if "body" in t["body"] and "body" in rewrites[key]:
                t["body"]["body"] = rewrites[key]["body"]
            if "subject" in t["body"] and "subject" in rewrites[key]:
                t["body"]["subject"] = rewrites[key]["subject"]
            if "replies" in t["body"] and "replies" in rewrites[key]:
                t["body"]["replies"] = rewrites[key]["replies"]

# Write output
out_path = r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written\out\government_23.defense_security.military_logistics.json"
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(templates, f, ensure_ascii=False)
print("OK")
