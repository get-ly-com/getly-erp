"""Chips input differs from the shared set: order wording, no subscriptions rows, supply_chain pack_message. Rows below are as returned by the DB."""
import json, os
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(os.path.dirname(HERE))
p = os.path.join(ROOT, 'in', 'specialized_26.advanced_computing.specialized_ai_chips.json')
rows = json.load(open(p, encoding='utf-8'))
R = {
 'common': {"key":"common","body":{"replies":["Thanks, I am looking into this now.","Could you send your order number so I can check?","Sorry for the trouble. Here is what we will do: ...","Glad that is sorted. Anything else?"]},"kind":"canned","title":"Saved replies","module_key":"chat"},
 'thank_you': {"key":"thank_you","body":{"body":"Hello {name},\n\nThank you for your order. We hope everything was as you expected. Reply any time if not.","subject":"Thank you from {company}"},"kind":"email","title":"Thank you after Order","module_key":"crm"},
 'win_back': {"key":"win_back","body":{"body":"Hello {name},\n\nIt has been a while since your last order. Here is what is new, and we would love to see you again.","subject":"We miss you at {company}"},"kind":"email","title":"Win back a lapsed Customer","module_key":"crm"},
 'thank_you_sms': {"key":"thank_you_sms","body":{"body":"Thanks for your order with {company}, {name}. Reply here if you need anything."},"kind":"sms","title":"Thank-you text","module_key":"crm"},
 'update': {"key":"update","body":{"body":"{company}: this week on work order: {summary}."},"kind":"sms","title":"Weekly update","module_key":"projects"},
 'confirmed': {"key":"confirmed","body":{"body":"Hello {name},\n\nYour order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.","subject":"Your order is booked for {date}"},"kind":"email","title":"Booking confirmed","module_key":"scheduler"},
 'reminder_24h': {"key":"reminder_24h","body":{"body":"Reminder: your order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."},"kind":"sms","title":"Reminder 24 hours before","module_key":"scheduler"},
}
out = [R.get(r['key'], r) for r in rows if r['module_key'] != 'subscriptions']
out.append({"key":"pack_message","body":{"body":"{company}: order {order_no} is ready to ship on {date}."},"kind":"sms","title":"Shipment ready","module_key":"supply_chain"})
json.dump(out, open(p, 'w', encoding='utf-8'), ensure_ascii=False)
print(len(out))
