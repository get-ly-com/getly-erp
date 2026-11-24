import json
import os

# Municipal government templates (from the SQL result)
municipal_templates = [
    {"key":"invoice_sent","body":{"body":"Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.","subject":"Invoice {invoice_no} from {company}"},"kind":"email","title":"Invoice sent","module_key":"accounting"},
    {"key":"receipt","body":{"body":"Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.","subject":"Thank you, payment received"},"kind":"email","title":"Payment receipt","module_key":"accounting"},
    {"key":"send_building_permits","body":{"body":"Hello {name},\n\nHere are the details of your building permits with us:\n\nApplication number: {f:application_number}\nPermit type: {f:permit_type}\nDecision date: {f:decision_date}\nFloor area (m²): {f:floor_area_m}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}","subject":"Your building permits details from {company}"},"kind":"email","title":"Send: building permits","module_key":"crm"},
    {"key":"thank_you","body":{"body":"Hello {name},\n\nThank you for your request. We hope everything was as you expected. Reply any time if not.","subject":"Thank you from {company}"},"kind":"email","title":"Thank you after Request","module_key":"crm"},
    {"key":"trade_welcome","body":{"body":"Hello {name},\n\nFor municipal authorities and town clerks. Book a demo of our resident service system.\n\nWhat you get:\n- Resident requests in one place\n- Fees tracked and billed\n- Records searchable\n- Status updates for residents\n\nReply any time if you have a question.\n\n{company}","subject":"Residents get answers"},"kind":"email","title":"Welcome, in your words","module_key":"crm"},
]

# Public transportation templates (from SQL result)
transport_templates = [
    {"key":"invoice_sent","body":{"body":"Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.","subject":"Invoice {invoice_no} from {company}"},"kind":"email","title":"Invoice sent","module_key":"accounting"},
    {"key":"send_accessibility_requests","body":{"body":"Hello {name},\n\nHere are the details of your accessibility assistance with us:\n\nPassenger: {f:passenger}\nAssistance: {f:assistance}\nJourneys: {f:journeys}\nProvided: {f:provided}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}","subject":"Your accessibility assistance details from {company}"},"kind":"email","title":"Send: accessibility assistance","module_key":"crm"},
    {"key":"thank_you","body":{"body":"Hello {name},\n\nThank you for your trip. We hope everything was as you expected. Reply any time if not.","subject":"Thank you from {company}"},"kind":"email","title":"Thank you after Trip","module_key":"crm"},
    {"key":"trade_welcome","body":{"body":"Hello {name},\n\nFor public transport operators. Request a review of schedules, fleet and passenger information.\n\nWhat you get:\n- Schedules matched to real running times\n- Maintenance planned before failures\n- Driver rostering checked\n- Passenger information reliable\n\nReply any time if you have a question.\n\n{company}","subject":"Buses that run on time"},"kind":"email","title":"Welcome, in your words","module_key":"crm"},
]

base_dir = r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written"

# Save municipal government input and output
mun_in_path = os.path.join(base_dir, "in", "government_23.government.municipal_government.json")
with open(mun_in_path, "w", encoding="utf-8") as f:
    json.dump(municipal_templates, f, ensure_ascii=False)

mun_out_path = os.path.join(base_dir, "out", "government_23.government.municipal_government.json")
with open(mun_out_path, "w", encoding="utf-8") as f:
    json.dump(municipal_templates, f, ensure_ascii=False)

print(f"Municipal government: {len(municipal_templates)} templates")

# Save transportation input and output
trans_in_path = os.path.join(base_dir, "in", "government_23.public_services.public_transportation.json")
with open(trans_in_path, "w", encoding="utf-8") as f:
    json.dump(transport_templates, f, ensure_ascii=False)

trans_out_path = os.path.join(base_dir, "out", "government_23.public_services.public_transportation.json")
with open(trans_out_path, "w", encoding="utf-8") as f:
    json.dump(transport_templates, f, ensure_ascii=False)

print(f"Public transportation: {len(transport_templates)} templates")
