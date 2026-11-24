"""Rebuild in/<code>.json for bioeconomy trades from base + per-trade diffs; prints md5 of jsonb text form."""
import json, hashlib, os
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
G = 'specialized_26.bioeconomy.'
def E(mk,key,title,subject,body): return {"key":key,"body":{"body":body,"subject":subject},"kind":"email","title":title,"module_key":mk}
def S(mk,key,title,body): return {"key":key,"body":{"body":body},"kind":"sms","title":title,"module_key":mk}
def C(mk,key,title,replies): return {"key":key,"body":{"replies":replies},"kind":"canned","title":title,"module_key":mk}
TAIL = "\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}"
def SEND(key, thing, fields):
    return E('crm', key, 'Send: ' + thing, 'Your %s details from {company}' % thing,
             "Hello {name},\n\nHere are the details of your %s with us:\n\n" % thing + "\n".join(fields) + TAIL)
def FAQ(a, b, cost):
    return C('chat','trade_faq','Answers to common questions',[a, b, "What does %s cost? It depends on scope, volumes and timeline. After a short call we send a written quote for your case. Typical starting points: [your pricing guide]." % cost, "How quickly will we hear back? We reply [within 1 working day]. We serve [your area or regions served] and can meet in person or online."])
def WEL(subject, intro, bullets):
    return E('crm','trade_welcome','Welcome, in your words',subject,"Hello {name},\n\n"+intro+"\n\nWhat you get with us:\n"+"\n".join("- "+b for b in bullets)+"\n\nReply any time if you have a question.\n\n{company}")
def WB(W, n):
    return [E('crm','welcome','Welcome new '+W,'Welcome to {company}',"Hello {name},\n\nWelcome to {company}. Your onboarding plan and who to contact are attached."),
            E('crm','win_back','Win back a lapsed '+W,'We miss you at {company}',"Hello {name},\n\nIt has been a while since your last %s. Here is what is new, and we would love to see you again." % n)]
HOLD = S('governance','pack_message','Recall notice',"{company}: please hold batch {batch} of {product} and await instructions.")
FAQ4 = "How quickly will we hear back? We reply [within 1 working day]. We serve [your area or regions served] and can meet in person or online."

base = [
 E('accounting','invoice_sent','Invoice sent','Invoice {invoice_no} from {company}',"Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}."),
 E('accounting','receipt','Payment receipt','Thank you, payment received',"Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}."),
 E('accounting','reminder_1','Payment reminder (friendly)','Reminder: invoice {invoice_no} is due',"Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this."),
 E('accounting','reminder_2','Payment reminder (overdue)','Invoice {invoice_no} is now overdue',"Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice."),
 E('accounting','reminder_final','Final notice','Final notice: invoice {invoice_no}',"Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection."),
 C('chat','common','Saved replies',["Thanks, I am looking into this now.","Could you send your order number so I can check?","Sorry for the trouble. Here is what we will do: ...","Glad that is sorted. Anything else?"]),
 FAQ("Can you guarantee it will work? No. Biology has risk. Stage gates let you stop if targets are not met.","Who owns the strain? Set in the agreement. Our default is [your IP terms].","a strain engineering project"),
 S('chat','auto_reply','Out-of-hours reply',"Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."),
 E('contracts','renewal_due','Renewal coming up','Your agreement renews on {renewal_date}',"Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then."),
 E('crm','birthday','Birthday greeting','Happy birthday from {company}',"Hello {name},\n\nEveryone at {company} wishes you a happy birthday."),
 E('crm','review_ask','Ask for a review','How did we do?',"Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot."),
 E('crm','thank_you','Thank you after Order','Thank you from {company}',"Hello {name},\n\nThank you for your order. We hope everything was as you expected. Reply any time if not."),
 WEL("Get a microbe that makes your molecule","For chemical, food and materials companies who want a biological route to a target molecule. Book a scoping call to plan the engineering project.",["Targets agreed up front: Titre, rate and yield goals set before work starts, with stage gates.","Design-build-test cycles: Fast cycles in our lab with data shared after each round.","Scale-up in mind: We test in conditions that predict performance in larger tanks.","Clear IP terms: Ownership of strains and data agreed before the project."]),
 *WB('Distributor','order'),
 S('crm','thank_you_sms','Thank-you text',"Thanks for your order with {company}, {name}. Reply here if you need anything."),
 E('discovery','first_touch','First touch to a lead','A quick idea for {lead_company}',"Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?"),
 E('discovery','follow_up','Lead follow-up','Following up',"Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later."),
 S('governance','pack_message','Batch release',"{company}: batch {batch} of {product} is released with its certificate."),
 E('marketing','newsletter','Monthly newsletter','News from {company} this month',"Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon."),
 E('marketing','offer','Seasonal offer','{offer_title} at {company}',"Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}."),
 S('marketing','offer_sms','Offer text',"{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
 S('projects','update','Weekly update',"{company}: this week on project: {summary}."),
 E('revenue','quote_follow','Quote follow-up','Any questions about your quote?',"Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need."),
 E('revenue','quote_sent','Quote sent','Your quote from {company}',"Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead."),
 E('scheduler','confirmed','Booking confirmed','Your order is booked for {date}',"Hello {name},\n\nYour order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link."),
 E('scheduler','no_show','Missed booking','We missed you today',"Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?"),
 E('scheduler','recall','Time to book again','Time to book your next {service}',"Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}"),
 E('scheduler','reminder','Appointment reminder email','Reminder: {service} on {date}',"Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}"),
 S('scheduler','reminder_24h','Reminder 24 hours before',"Reminder: your order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."),
 S('scheduler','reminder_2h','Reminder 2 hours before',"See you at {time} today at {company}."),
]

D = {'synthetic_biology': [], 'biomanufacturing': [
 FAQ("Do you need our full process details? Yes, under NDA. We need enough to plan scale-up safely.","Who owns the process improvements? Set in the agreement. Our default is [your IP terms].","a biomanufacturing quote"),
 SEND('send_quality_cmo_agreements','quality agreements and cmo contracts',["Client: {f:client}","Product: {f:product}","Agreement: {f:agreement}","Value: {f:value}","Next review: {f:review_on}"]),
 WEL("Get your bioprocess from flask to production","For biotech startups and brands with a working strain or cell line who need fermentation and purification capacity. Request a quote for your run.",["Slots for smaller runs: Pilot and mid-scale tanks so you do not wait behind huge campaigns.","Tech transfer done properly: Process review, scale-down runs and a shared batch record before scale-up.","Downstream included: Separation, purification and drying under one roof.","Data you can use: Batch data shared so you can improve your process and raise funds."]),
], 'biofuels': [
 S('accounting','pack_message','Usage alert',"{company}: your usage this month is {pct}% above normal. Check for faults or leaks."),
 C('chat','common','Saved replies',["Thanks, I am looking into this now.","Could you send your supply number so I can check?","Sorry for the trouble. Here is what we will do: ...","Glad that is sorted. Anything else?"]),
 FAQ("Will it void our engine warranty? Check your manufacturer's approved fuels. We share the specs so you can confirm.","What volumes do you supply? From [your minimum delivery] up to bulk supply contracts.","a fuel supply quote"),
 SEND('send_feedstock_receipts','feedstock receipts',["Supplier: {f:supplier}","Feedstock: {f:feedstock}","Tonnes received: {f:tonnes_received}","Moisture (%): {f:moisture}"]),
 SEND('send_offtake_agreements','offtake agreements',["Buyer: {f:buyer}","Volume (m3): {f:volume_cubic_metres}","Price: {f:price}","Term end: {f:term_end}","Signed: {f:signed}"]),
 SEND('send_sustainability_certificates','sustainability certificates',["Certificate ID: {f:certificate_id}","Scheme: {f:scheme}","Issued on: {f:issued_on}","Volume certified (m³): {f:volume_certified_m}"]),
 E('crm','thank_you','Thank you after Supply','Thank you from {company}',"Hello {name},\n\nThank you for your supply. We hope everything was as you expected. Reply any time if not."),
 WEL("Lower-carbon fuel without changing your engines","For fleet managers, plant operators and fuel distributors switching to biodiesel, HVO or bio-ethanol blends. Get a supply quote for your volumes.",["Drop-in options: We explain which blends your engines and equipment can take without changes.","Paperwork for your reports: Proof of sustainability and origin documents with each delivery.","Delivery to your tanks: Scheduled or on-demand deliveries across [your delivery area].","Price options: Fixed or index-linked pricing so you can budget."]),
 *WB('Offtaker','supply'),
 S('crm','thank_you_sms','Thank-you text',"Thanks for your supply with {company}, {name}. Reply here if you need anything."),
 S('projects','update','Weekly update',"{company}: this week on plant: {summary}."),
 E('scheduler','confirmed','Booking confirmed','Your supply is booked for {date}',"Hello {name},\n\nYour supply is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link."),
 S('scheduler','reminder_24h','Reminder 24 hours before',"Reminder: your supply with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."),
], 'bioplastics': [
 FAQ("Can we label it compostable? Only if the material and finished item meet the relevant standard. We share the documents we have.","Is it more expensive than plastic? Usually yes. We show the difference per unit so you can decide.","a bioplastic sample"),
 S('compliance','pack_message','Safety data sheet',"{company}: the updated safety data sheet for {product} is attached."),
 SEND('send_customer_returns','customer returns',["Customer: {f:customer}","Lot: {f:lot}","Reason: {f:reason}","Returned on: {f:returned}","Kg returned: {f:kg_returned}","Credit given: {f:credit}"]),
 SEND('send_film_and_moulding_trials','film and moulding trials',["Customer: {f:customer}","Process: {f:process}","Trial date: {f:trial_date}","Parts made: {f:parts_made}"]),
 SEND('send_supply_specs','supply agreements and specifications',["Customer: {f:customer}","Grade: {f:grade}","Tonnes per year: {f:tonnes_per_year}","Specification signed off: {f:spec_signed}","Term end: {f:term_end}"]),
 WEL("Packaging your customers can feel better about","For packaging buyers and product makers moving off fossil plastic. Request resin, film or finished samples tested for your machines.",["Runs on your machines: We suggest grades for your extrusion, moulding or thermoforming lines.","Clear end-of-life facts: We tell you which material is compostable, recyclable or bio-based, and where.","Shelf life checked: Barrier and strength data for your product and storage.","Finished items too: Bags, cups, trays and films if you would rather buy ready-made."]),
 *WB('Customer','order'),
], 'cellular_agriculture': [
 FAQ("Can we sell your products now? It depends on approval in your market. We tell you the current status.","Do you take investment? Ask in the form; we will put you in touch with the right person.","a partnership"),
 SEND('send_regulatory_approvals','novel food approvals',["Product: {f:product}","Agency: {f:agency}","Questions open: {f:questions_open}","Approved: {f:approved}"]),
 SEND('send_tasting_panel_consent','tasting panel consent',["Participant: {f:participant}","Novel food tasting consent signed: {f:novel_food_consent}","Allergens disclosed: {f:allergens_disclosed}","Products tasted: {f:products_tasted}","Tasted on: {f:tasted_on}"]),
 WEL("Bring cultivated food to your menu or range","For food companies, retailers and investors exploring cultivated meat, seafood or dairy. Book a call to discuss co-development or pilot supply.",["Clear view of readiness: We share where our products are in development and approval, plainly.","Partnership options: Co-development, tasting panels, ingredient supply or licensing.","Regulatory map: We explain the approval status in [your target markets].","Joint pilots: Small-scale pilots to test taste and customer response."]),
 *WB('Customer','order'), HOLD,
], 'alternative_proteins': [
 FAQ("Are your ingredients allergen-free? Each ingredient has its own allergen profile in the spec sheet. Check [your spec sheets] for your market.","Do you work with small brands? Yes. Pilot quantities are available. See [your minimum order].","a protein ingredient sample"),
 SEND('send_co_manufacturing_orders','co-manufacturing orders',["Customer: {f:customer}","SKU: {f:sku}","Ship date: {f:ship_date}","Kg ordered: {f:kg_ordered}"]),
 SEND('send_sensory_panels','sensory panels',["Product: {f:product}","Panel date: {f:panel_date}","Liking score: {f:liking_score}","Panellists: {f:panellists}"]),
 WEL("Plant-based products that taste right and hold together","For food brands and co-packers building meat, dairy or egg alternatives. Request ingredient samples and help with texture and flavour.",["Texture that bites back: Textured and fibrous proteins chosen for burgers, nuggets, deli slices or dairy.","Off-notes handled: We suggest grades and processing that reduce bitter and beany flavours.","Cleaner labels: Options with fewer additives, with full specs and allergen information.","Supply you can plan: Contract volumes and pricing agreed for your launch."]),
 *WB('Customer','order'), HOLD,
], 'precision_fermentation': [
 FAQ("Is it allergen-free? Proteins identical to milk or egg proteins may carry the same allergen labelling. Check the spec sheet.","Is it approved in our country? We share the approval status for each market on request.","a fermentation ingredient sample"),
 SEND('send_offtake_tolling_agreements','offtake and tolling agreements',["Counterparty: {f:counterparty}","Agreement: {f:agreement}","Volume per year (kg): {f:kg_per_year}","Value: {f:value}","Term end: {f:term_end}"]),
 WEL("Animal-free ingredients that behave like the real thing","For food and beverage makers who want dairy or egg function without animals. Request samples and formulation support.",["Real functionality: Proteins that foam, gel and melt the way your recipe needs.","Labelling guidance: We share approval status and naming for [your markets].","Recipe support: Food scientists help you swap the ingredient into your formula.","Supply plans: Volumes reserved for your launch."]),
 *WB('Customer','order'), HOLD,
]}

ORDER = {
 'synthetic_biology': "accounting.invoice_sent,accounting.receipt,accounting.reminder_1,accounting.reminder_2,accounting.reminder_final,chat.common,chat.trade_faq,chat.auto_reply,contracts.renewal_due,crm.birthday,crm.review_ask,crm.thank_you,crm.trade_welcome,crm.welcome,crm.win_back,crm.thank_you_sms,discovery.first_touch,discovery.follow_up,governance.pack_message,marketing.newsletter,marketing.offer,marketing.offer_sms,projects.update,revenue.quote_follow,revenue.quote_sent,scheduler.confirmed,scheduler.no_show,scheduler.recall,scheduler.reminder,scheduler.reminder_24h,scheduler.reminder_2h",
 'biomanufacturing': "accounting.invoice_sent,accounting.receipt,accounting.reminder_1,accounting.reminder_2,accounting.reminder_final,chat.common,chat.trade_faq,chat.auto_reply,contracts.renewal_due,crm.birthday,crm.review_ask,crm.send_quality_cmo_agreements,crm.thank_you,crm.trade_welcome,crm.welcome,crm.win_back,crm.thank_you_sms,discovery.first_touch,discovery.follow_up,governance.pack_message,marketing.newsletter,marketing.offer,marketing.offer_sms,projects.update,revenue.quote_follow,revenue.quote_sent,scheduler.confirmed,scheduler.no_show,scheduler.recall,scheduler.reminder,scheduler.reminder_24h,scheduler.reminder_2h",
 'biofuels': "accounting.invoice_sent,accounting.receipt,accounting.reminder_1,accounting.reminder_2,accounting.reminder_final,accounting.pack_message,chat.common,chat.trade_faq,chat.auto_reply,contracts.renewal_due,crm.birthday,crm.review_ask,crm.send_feedstock_receipts,crm.send_offtake_agreements,crm.send_sustainability_certificates,crm.thank_you,crm.trade_welcome,crm.welcome,crm.win_back,crm.thank_you_sms,discovery.first_touch,discovery.follow_up,marketing.newsletter,marketing.offer,marketing.offer_sms,projects.update,revenue.quote_follow,revenue.quote_sent,scheduler.confirmed,scheduler.no_show,scheduler.recall,scheduler.reminder,scheduler.reminder_24h,scheduler.reminder_2h",
 'bioplastics': "accounting.invoice_sent,accounting.receipt,accounting.reminder_1,accounting.reminder_2,accounting.reminder_final,chat.common,chat.trade_faq,chat.auto_reply,compliance.pack_message,contracts.renewal_due,crm.birthday,crm.review_ask,crm.send_customer_returns,crm.send_film_and_moulding_trials,crm.send_supply_specs,crm.thank_you,crm.trade_welcome,crm.welcome,crm.win_back,crm.thank_you_sms,discovery.first_touch,discovery.follow_up,marketing.newsletter,marketing.offer,marketing.offer_sms,projects.update,revenue.quote_follow,revenue.quote_sent,scheduler.confirmed,scheduler.no_show,scheduler.recall,scheduler.reminder,scheduler.reminder_24h,scheduler.reminder_2h",
 'cellular_agriculture': "accounting.invoice_sent,accounting.receipt,accounting.reminder_1,accounting.reminder_2,accounting.reminder_final,chat.common,chat.trade_faq,chat.auto_reply,contracts.renewal_due,crm.birthday,crm.review_ask,crm.send_regulatory_approvals,crm.send_tasting_panel_consent,crm.thank_you,crm.trade_welcome,crm.welcome,crm.win_back,crm.thank_you_sms,discovery.first_touch,discovery.follow_up,governance.pack_message,marketing.newsletter,marketing.offer,marketing.offer_sms,projects.update,revenue.quote_follow,revenue.quote_sent,scheduler.confirmed,scheduler.no_show,scheduler.recall,scheduler.reminder,scheduler.reminder_24h,scheduler.reminder_2h",
 'alternative_proteins': "accounting.invoice_sent,accounting.receipt,accounting.reminder_1,accounting.reminder_2,accounting.reminder_final,chat.common,chat.trade_faq,chat.auto_reply,contracts.renewal_due,crm.birthday,crm.review_ask,crm.send_co_manufacturing_orders,crm.send_sensory_panels,crm.thank_you,crm.trade_welcome,crm.welcome,crm.win_back,crm.thank_you_sms,discovery.first_touch,discovery.follow_up,governance.pack_message,marketing.newsletter,marketing.offer,marketing.offer_sms,projects.update,revenue.quote_follow,revenue.quote_sent,scheduler.confirmed,scheduler.no_show,scheduler.recall,scheduler.reminder,scheduler.reminder_24h,scheduler.reminder_2h",
 'precision_fermentation': "accounting.invoice_sent,accounting.receipt,accounting.reminder_1,accounting.reminder_2,accounting.reminder_final,chat.common,chat.trade_faq,chat.auto_reply,contracts.renewal_due,crm.birthday,crm.review_ask,crm.send_offtake_tolling_agreements,crm.thank_you,crm.trade_welcome,crm.welcome,crm.win_back,crm.thank_you_sms,discovery.first_touch,discovery.follow_up,governance.pack_message,marketing.newsletter,marketing.offer,marketing.offer_sms,projects.update,revenue.quote_follow,revenue.quote_sent,scheduler.confirmed,scheduler.no_show,scheduler.recall,scheduler.reminder,scheduler.reminder_24h,scheduler.reminder_2h",
}

def pgtext(v):
    if isinstance(v, dict):
        ks = sorted(v, key=lambda k: (len(k.encode()), k.encode()))
        return '{' + ', '.join(json.dumps(k, ensure_ascii=False) + ': ' + pgtext(v[k]) for k in ks) + '}'
    if isinstance(v, list):
        return '[' + ', '.join(pgtext(x) for x in v) + ']'
    return json.dumps(v, ensure_ascii=False)

if __name__ == '__main__':
    for s, diff in D.items():
        m = {r['module_key'] + '.' + r['key']: r for r in base}
        for r in diff: m[r['module_key'] + '.' + r['key']] = r
        rows = [m[k] for k in ORDER[s].split(',')]
        p = os.path.join(ROOT, 'in', G + s + '.json')
        json.dump(rows, open(p, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
        print(s, len(rows), hashlib.md5(pgtext(rows).encode()).hexdigest())
