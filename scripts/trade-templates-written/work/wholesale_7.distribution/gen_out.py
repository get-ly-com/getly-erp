"""Write out/<code>.json for wholesale_7.distribution trades. Usage: python gen_out.py <trade> [...]"""
import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
G = 'wholesale_7.distribution.'

# Per-trade vocabulary. o = what they place, who = the reader, visit = what the field visit is,
# meet = what a booked slot is, stock = what we hold, new = what the newsletter covers.
P = {
 'authorized_distributors': dict(o='stock order', O='Stock order', who='reseller', Who='Reseller', visit='the install support visit', meet='trade counter collection', stock='genuine [brand names] stock', new='new models, allocations and price changes from [brand names]', lead='resellers and installers who buy [brand names]', work='supplying genuine [brand names] stock with the manufacturer warranty intact', pause='hold further stock orders on your account', rev='genuine stock and warranty support', quote='quote', price='dealer price list', rep='account manager'),
 'exclusive_distributors': dict(o='order', O='Order', who='partner', Who='Partner', visit='the market visit', meet='stock collection', stock='your brand range in [your region]', new='sell-out, listings and launches in [your region]', lead='brand owners looking for one distributor in [your region]', work='building brands as the sole distributor in [your region]', pause='hold further deliveries on the account', rev='how we build your brand in the market', quote='proposal', price='distributor price list', rep='brand manager'),
 'importers': dict(o='order', O='Order', who='buyer', Who='Buyer', visit='the delivery', meet='warehouse collection', stock='landed, duty-paid stock', new='containers due in, new lines and landed price changes', lead='retailers and wholesalers buying imported [your product category]', work='importing [your product category] and selling it from local, duty-paid stock', pause='hold further orders and reservations on your account', rev='our landed prices, stock and delivery', quote='quote', price='landed price list', rep='account manager'),
 'exporters': dict(o='export order', O='Export order', who='buyer', Who='Buyer', visit='the loading inspection', meet='loading', stock='[your products] for export', new='crop or production updates, shipping schedules and new lines', lead='importers sourcing [your products] from [your country]', work='exporting [your products] with clean documents and clear Incoterms', pause='hold loading of further shipments for your account', rev='our documents, loading and product quality', quote='quotation', price='export price list', rep='export manager'),
 'regional_distributors': dict(o='order', O='Order', who='outlet', Who='Outlet', visit='the route delivery', meet='depot collection', stock='local stock for [your region]', new='new lines, route changes and promotions in [your region]', lead='shops, workshops and caterers in [your region]', work='delivering to shops and trade customers on local routes across [your region]', pause='hold deliveries on your route', rev='our drivers, reps and local stock', quote='quote', price='trade price list', rep='rep'),
 'national_distributors': dict(o='order', O='Order', who='company', Who='Key account', visit='the site delivery', meet='delivery slot', stock='stock for every site you run', new='range changes, depot news and service updates', lead='retail chains and multi-site operators', work='supplying multi-site businesses across the country on one contract', pause='hold further deliveries to your sites', rev='our service across your sites', quote='quote', price='contract price list', rep='account manager'),
 'master_distributors': dict(o='order', O='Order', who='reseller', Who='Reseller', visit='the pre-sales visit', meet='warehouse collection', stock='deep stock of [brand names]', new='stock arrivals, allocations, tier changes and new lines from [brand names]', lead='resellers and sub-distributors who sell [brand names]', work='backing resellers and sub-distributors with deep stock of [brand names]', pause='hold further orders on your reseller account', rev='our stock, pricing and pre-sales support', quote='quote', price='reseller price list', rep='channel manager'),
 'sales_agents': dict(o='order', O='Order', who='principal', Who='Principal', visit='the customer visit', meet='range review', stock='your range in [your territory]', new='buyer feedback, trade shows and orders in [your territory]', lead='manufacturers and brands who want buyers in [your territory]', work='selling for manufacturers and brands in [your territory] on commission', pause='hold further work on your account', rev='how we sell your range', quote='proposal', price='price list', rep='account lead'),
 'franchise_distribution': dict(o='supply order', O='Supply order', who='franchisee', Who='Franchisee', visit='the delivery', meet='delivery slot', stock='the approved list for [franchise brand]', new='approved list changes, delivery days and new items for [franchise brand]', lead='franchisees of [franchise brand]', work='supplying franchisees of [franchise brand] with approved items on fixed delivery days', pause='hold further deliveries to your outlet', rev='our deliveries to your outlet', quote='quote', price='approved price list', rep='account manager'),
 'dealer_networks': dict(o='dealer order', O='Dealer order', who='dealer', Who='Dealer', visit='the dealer visit', meet='stock collection', stock='[brand] stock and parts', new='new models, dealer offers and training dates for [brand]', lead='shops and showrooms that want to sell [brand]', work='building a dealer network for [brand]', pause='hold further stock and parts orders on your dealer account', rev='our dealer support, stock and parts', quote='quote', price='dealer price list', rep='dealer manager'),
}

def E(t, s, b): return {'title': t, 'body': {'subject': s, 'body': b}}
def S(t, b): return {'title': t, 'body': {'body': b}}
def C(t, r): return {'title': t, 'body': {'replies': r}}

def base(p):
    o, O, who, Who = p['o'], p['O'], p['who'], p['Who']
    d = {}
    d['accounting.invoice_sent'] = E('Invoice sent', 'Invoice {invoice_no} from {company}', f"Hello {{name}},\n\nInvoice {{invoice_no}} for your {o} is attached. The total is {{total}}, due on {{due_date}}.\n\nYou can pay online with the link below. If a line or a quantity looks wrong, reply before you pay and we will check it against the delivery note.\n\nThank you,\n{{company}}")
    d['accounting.receipt'] = E('Payment receipt', 'Payment received for invoice {invoice_no}', f"Hello {{name}},\n\nThank you. We received {{amount}} on {{date}} against invoice {{invoice_no}}.\n\nThe balance on your {who} account is now {{balance}}.\n\n{{company}}")
    d['accounting.reminder_1'] = E('Payment reminder (friendly)', 'Reminder: invoice {invoice_no} is due soon', f"Hello {{name}},\n\nA quick reminder that invoice {{invoice_no}} for {{total}} is due on {{due_date}}.\n\nIf you have already paid, thank you, and please ignore this. If you need a copy of the delivery note or proof of delivery, reply and your {p['rep']} will send it.\n\n{{company}}")
    d['accounting.reminder_2'] = E('Payment reminder (overdue)', 'Invoice {invoice_no} is overdue', f"Hello {{name}},\n\nInvoice {{invoice_no}} for {{total}} was due on {{due_date}} and is now {{days_overdue}} days overdue.\n\nPlease pay today. If something on the invoice is holding it up, such as a short delivery or a price query, reply and tell us so we can sort it.\n\n{{company}}")
    d['accounting.reminder_final'] = E('Final notice', 'Final notice: invoice {invoice_no}', f"Hello {{name}},\n\nWe still have not received payment for invoice {{invoice_no}} ({{total}}), despite our earlier reminders.\n\nUnless it is paid within 7 days we will {p['pause']} and may pass the debt to collection.\n\nIf there is a problem, reply now and we will talk it through.\n\n{{company}}")
    d['chat.common'] = C('Saved replies', ["Thanks, I am checking this now.", f"Could you send your {o} number so I can look it up?", "Sorry for the trouble. Here is what we will do: ...", "Good, that is sorted. Is there anything else on your account?"])
    d['chat.auto_reply'] = S('Out-of-hours reply', "{company}: thanks for your message. We are closed now and will reply when we open at {open_time}.")
    d['contracts.renewal_due'] = E('Renewal coming up', 'Your agreement renews on {renewal_date}', f"Hello {{name}},\n\nYour agreement with {{company}} renews on {{renewal_date}}.\n\nIf you want to change anything before then, such as terms, volumes or the {p['price']}, reply and your {p['rep']} will set up a review.\n\n{{company}}")
    d['crm.birthday'] = E('Birthday greeting', 'Happy birthday from {company}', f"Hello {{name}},\n\nEveryone at {{company}} wishes you a happy birthday. Thank you for the work we do together.\n\n{{company}}")
    d['crm.review_ask'] = E('Ask for a review', 'How are we doing for you?', f"Hello {{name}},\n\nWould you take a minute to write a short review of {{company}}? An honest line about {p['rev']} helps other trade buyers decide.\n\nThank you,\n{{company}}")
    d['crm.thank_you'] = E(f'Thank you after {O}', 'Thank you from {company}', f"Hello {{name}},\n\nThank you for your {o}. We hope everything arrived complete and as expected.\n\nIf anything is short, damaged or not what you ordered, reply to this email and we will put it right.\n\n{{company}}")
    d['crm.welcome'] = E(f'Welcome new {Who}', 'Welcome to {company}', f"Hello {{name}},\n\nWelcome to {{company}}. Your {who} account is open on {{terms}} payment terms.\n\nOur {p['price']} and order cut-off times are attached. Your {p['rep']} will be in touch to go through your first {o}.\n\n{{company}}")
    d['crm.win_back'] = E(f'Win back a lapsed {Who}', 'It has been a while', f"Hello {{name}},\n\nIt has been a while since your last {o} with us. A lot has changed, including {p['new']}.\n\nIf something put you off, tell us. If you are ready to order again, reply and we will send the current {p['price']}.\n\n{{company}}")
    d['crm.thank_you_sms'] = S('Thank-you text', f"{{company}}: thanks for your {o}, {{name}}. Reply here if anything is short or damaged.")
    d['discovery.first_touch'] = E('First touch to a lead', 'A quick idea for {lead_company}', f"Hello {{name}},\n\nI noticed {{reason}}. At {{company}} we work with {p['lead']}, and this is the kind of thing we help with.\n\nWould a short call this week be useful?\n\n{{company}}")
    d['discovery.follow_up'] = E('Lead follow-up', 'Following up', f"Hello {{name}},\n\nFollowing up on my last note about {p['work']}.\n\nIf now is not the right time, reply and say when to check back.\n\n{{company}}")
    d['ecommerce.ready'] = S('Order ready to collect', f"{{company}}: your {o} {{order_no}} is ready to collect. Bring this text or the order number.")
    d['field.arrived'] = S('Rep arrived', f"{{company}}: {{technician}} has arrived for {p['visit']}.")
    d['field.done'] = S('Visit done, rate us', f"{{company}}: {p['visit']} is done. Thank you, {{name}}. How did we do? {{link}}")
    d['field.on_way'] = S('Rep on the way', f"{{company}}: {{technician}} is on the way for {p['visit']} and should arrive around {{eta}}.")
    d['marketing.newsletter'] = E('Monthly newsletter', 'This month at {company}', f"Hello {{name}},\n\nHere is what is new at {{company}} this month: {{news}}.\n\nAsk your {p['rep']} if you want stock reserved or a sample of anything new.\n\n{{company}}")
    d['marketing.offer'] = E('Seasonal offer', '{offer_title} at {company}', f"Hello {{name}},\n\n{{offer_text}}\n\nThe offer ends {{end_date}}. Add it to your next {o} or reply and we will add it for you.\n\n{{company}}")
    d['marketing.offer_sms'] = S('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.")
    d['revenue.quote_follow'] = E('Quote follow-up', 'Any questions about {quote_no}?', f"Hello {{name}},\n\nI wanted to check whether you had any questions about {p['quote']} {{quote_no}}.\n\nIf the volumes, lines or delivery need to change, reply and I will revise it.\n\n{{company}}")
    d['revenue.quote_sent'] = E('Quote sent', 'Your quote {quote_no} from {company}', f"Hello {{name}},\n\nThank you for asking. Your {p['quote']} {{quote_no}} for {{total}} is attached and is valid until {{valid_until}}.\n\nTo go ahead, reply or click accept and we will raise the {o}.\n\n{{company}}")
    d['revenue.pack_message'] = S('Price update', f"{{company}}: our new {p['price']} starts {{date}}. Order before then at current prices.")
    d['supply_chain.pack_message'] = S('Shipment update', "{company}: container {container} has left {port}. ETA {eta}. We will confirm when it lands.")
    d['scheduler.confirmed'] = E('Booking confirmed', f'Your {p["meet"]} is booked for {{date}}', f"Hello {{name}},\n\nYour {p['meet']} is booked for {{date}} at {{time}}.\n\nAdd it to your calendar with the link below. To change it, use the same link.\n\n{{company}}")
    d['scheduler.no_show'] = E('Missed booking', 'We missed you today', f"Hello {{name}},\n\nWe had you booked for {{time}} today and did not see you.\n\nWould you like to book another time? Reply and we will find one.\n\n{{company}}")
    d['scheduler.recall'] = E('Time to book again', 'Time to book your next {service}', f"Dear {{name}},\n\nIt is time to book your next {{service}} with your {p['rep']}.\n\nPick a time that suits you here: {{link}}\n\n{{company}}")
    d['scheduler.reminder'] = E('Appointment reminder email', 'Reminder: {service} on {date}', f"Dear {{name}},\n\nThis is a reminder of your {{service}} on {{date}} at {{time}}.\n\nIf you need to change or cancel, reply to this email.\n\n{{company}}")
    d['scheduler.reminder_24h'] = S('Reminder 24 hours before', f"{{company}}: your {p['meet']} is tomorrow at {{time}}. Reply C to confirm or R to rearrange.")
    d['scheduler.reminder_2h'] = S('Reminder 2 hours before', f"{{company}}: see you at {{time}} today for your {p['meet']}.")
    # franchise only
    d['ecommerce.abandoned'] = E('Left in basket', 'Your supply order is not sent yet', "Hello {name},\n\nYour supply order is saved in the basket but has not been sent.\n\nFinish it here so it makes your next delivery day: {basket_link}\n\n{company}")
    d['ecommerce.order_confirm'] = E('Supply order confirmed', 'Supply order {order_no} is confirmed', "Hello {name},\n\nThank you. Your supply order is confirmed and booked onto your delivery day.\n\nWe will tell you when it leaves the depot.\n\n{company}")
    d['ecommerce.shipped'] = E('Supply order on the way', 'Your supply order is on the way', "Hello {name},\n\nYour supply order {order_no} has left the depot. Track it here: {tracking_link}\n\nPlease check the delivery against the note and mark any short or damaged items with the driver.\n\n{company}")
    return d

def faq_line(q, a): return f"{q} {a}"

END = "\n\nIf anything here is wrong, reply to this email and we will correct it.\n\n{company}"
def send(title, subj, intro, lines):
    return E(title, subj, "Hello {name},\n\n" + intro + "\n\n" + "\n".join(lines) + END)

SPEC = {}
SPEC['authorized_distributors'] = {
 'chat.trade_faq': C('Answers to common questions', [
  "How do I know the stock is genuine? We buy direct from [brand names] or their official regional office. Ask and we will send the authorisation letter for any brand.",
  "Is there a minimum order? [your minimum order policy]. Your account manager can talk you through the price tiers.",
  "Do you give credit terms? Yes, after a credit check. New accounts usually start on [your starting terms].",
  "How fast do you deliver? Stocked lines ship [your dispatch time] to [your delivery area]. Back orders are confirmed with a date.",
  "Who handles warranty returns? Send the faulty unit back with the invoice number and we raise the claim with the manufacturer for you."]),
 'crm.send_anti_bribery_due_diligence': send('Send: reseller due diligence', 'Your reseller due diligence record', "As an authorised partner of the brands we carry, we keep a due diligence record for every reseller. Here is yours:", ["Reseller: {f:reseller}", "Risk rating: {f:risk}", "Completed on: {f:completed_on}", "Annual revenue: {f:revenue}"]),
 'crm.send_deal_registration_data_consents': send('Send: deal registration consents', 'Consent record for your deal registrations', "When you register a deal, we share the end customer's details with the manufacturer. This is the consent we hold:", ["Contact: {f:person}", "Record type: {f:record_type}", "Date given: {f:given_on}", "Status: {f:status}", "Forms signed: {f:forms_signed}", "Captured by: {f:captured_by}", "Review by: {f:review_by}"]),
 'crm.send_price_protection_and_rebates': send('Send: price protection and rebates', 'Your price protection and rebate claim', "Here is where your claim with the manufacturer stands:", ["Brand: {f:brand}", "Claim type: {f:claim_type}", "Claim value: {f:claim_value}", "Received from the brand: {f:received}"]),
 'crm.send_reseller_registrations': send('Send: reseller registrations', 'Your reseller registration with {company}', "Here is your reseller registration and the deals you have registered with us:", ["Reseller: {f:reseller}", "Partner tier: {f:tier}", "Deals registered: {f:deals}", "Approved: {f:approved}"]),
 'crm.send_warranty_rma': send('Send: warranty claims and RMAs', 'Your warranty claim and RMA', "Here is the warranty return we are handling with the manufacturer for you:", ["Reseller: {f:reseller}", "RMA reference: {f:rma}", "Product and serial: {f:product}", "Fault reported: {f:fault}", "Units: {f:units}", "Credit received from the brand: {f:vendor_credit}"]),
 'crm.trade_welcome': E('Welcome, in your words', 'Genuine stock, manufacturer warranty intact', "Hello {name},\n\nWe supply resellers, installers and contractors with [brand names], bought through the official channel. You can open a trade account with no minimum first order.\n\nWhat that means for you:\n- Warranty claims get honoured, because every unit comes through the manufacturer's own channel.\n- Invoices show serial or batch numbers, so you can prove where a unit came from.\n- We get launch stock and allocated lines for [brand names] as an official partner.\n- Product questions go to staff trained by the manufacturer.\n\nReply any time with a question.\n\n{company}"),
}
SPEC['exclusive_distributors'] = {
 'chat.trade_faq': C('Answers to common questions', [
  "Which territory do you cover? [your territory and channels]. If a market is outside our reach, we will say so.",
  "Do you commit to sales targets? Yes, exclusive agreements include targets and review points that we set together.",
  "Who owns the customer relationships? [your policy]. We agree it in the contract before launch.",
  "How long do agreements run? Usually [your typical term], with performance clauses on both sides.",
  "Do you buy stock or sell on consignment? [your buying model]. We explain it on the first call."]),
 'crm.send_exclusive_distribution_agreements': send('Send: exclusive distribution agreement', 'Your exclusive distribution agreement summary', "Here is the summary of our exclusive distribution agreement as we hold it:", ["Principal: {f:party}", "Contract: {f:contract}", "Total value: {f:total_value}", "Start date: {f:starts_on}", "Renewal date: {f:renewal_date}", "Termination notice: {f:termination_notice}", "Signed copy held: {f:signed_copy}", "Key terms: {f:key_terms}"]),
 'crm.send_market_activation_plans': send('Send: market activation plan', 'Your market activation plan', "Here is the activation plan for your brand in our market:", ["Campaign: {f:campaign}", "Channel: {f:channel}", "Budget: {f:budget}", "Co-funded by you as principal: {f:co_funded}"]),
 'crm.trade_welcome': E('Welcome, in your words', 'One partner to build your brand in [your region]', "Hello {name},\n\nWe act as the single exclusive distributor for manufacturers and brand owners in [your region]. We start with a market review, with no obligation.\n\nWhat that means for you:\n- One price in the market, with no resellers undercutting each other.\n- We invest in the launch: listings, trade promotions and sales visits. [your launch plan]\n- We handle labelling, product registration and import paperwork for [your region].\n- Monthly sell-out reports by account and product, so you see what actually sells.\n\nReply any time with a question.\n\n{company}"),
}
SPEC['importers'] = {
 'chat.trade_faq': C('Answers to common questions', [
  "Is there a minimum order? [your minimum order]. Many buyers start with a mixed pallet.",
  "Can you bring in something you do not stock? Often yes, on indent. Tell us the product and volume and we will check the lead time.",
  "What payment terms do you offer? [your payment terms]. Credit is available after a credit check.",
  "What if goods arrive damaged? Note it on the delivery and we replace or credit it under [your returns policy]."]),
 'crm.send_customer_claims': send('Send: returns and claims', 'Your return or claim with {company}', "Here is the return or claim we have logged for you:", ["Customer: {f:customer}", "Date returned: {f:returned}", "Item or SKU: {f:item}", "Reason: {f:reason}", "Remedy: {f:remedy}", "Refund or credit: {f:refund_amount}"]),
 'crm.send_letters_of_credit': send('Send: letters of credit', 'Letter of credit details', "Here are the letter of credit details we hold for this shipment:", ["Supplier: {f:supplier}", "Issuing bank: {f:bank}", "Expiry date: {f:expiry}", "LC value: {f:lc_value}"]),
 'crm.send_sanctions_screening': send('Send: sanctions screening', 'Sanctions screening result', "Before we import or sell, we screen every party against sanctions lists. Here is the result we hold:", ["Party: {f:party}", "Role in the trade: {f:role}", "Result: {f:result}", "Value: {f:value}"]),
 'crm.send_supplier_and_customs_agent_contracts': send('Send: supplier and customs agent contracts', 'Your contract summary with {company}', "Here is the summary of the contract we hold with you:", ["Party: {f:party}", "Agreement type: {f:agreement_type}", "Contract value: {f:contract_value}", "Commenced: {f:commenced}", "End date: {f:ends_on}", "Termination notice: {f:termination_notice}", "Auto renews: {f:auto_renews}", "Key terms: {f:key_terms}"]),
 'crm.trade_welcome': E('Welcome, in your words', 'Imported goods without the customs work', "Hello {name},\n\nWe import [your product category] for retailers, wholesalers and manufacturers, and sell it from local stock, duty paid, in local currency.\n\nWhat that means for you:\n- One landed price that already covers freight, duty and clearance.\n- Order by the carton or pallet instead of a full container.\n- Pay in [your currency] on [your payment terms], with a local tax invoice.\n- Products labelled and registered for [your country] where required: [your compliance scope].\n- See what is on the water and reserve it before it lands.\n\nReply any time with a question.\n\n{company}"),
}
SPEC['exporters'] = {
 'chat.trade_faq': C('Answers to common questions', [
  "What is the minimum order? Usually [your minimum, e.g. one pallet or one container]. Ask us about mixed loads.",
  "Which payment terms do you accept? [your payment terms, e.g. deposit and balance against documents, letter of credit].",
  "How long until shipment? Typically [your lead time] after the order is confirmed, depending on product and season.",
  "Can you arrange freight? Yes, on CIF or [your options]. If you have your own forwarder, we work with them.",
  "Can I see samples first? Yes. [your sample policy]."]),
 'crm.send_buyer_and_agent_contracts': send('Send: buyer and agent contracts', 'Your contract summary with {company}', "Here is the summary of the supply contract we hold with you:", ["Party: {f:party}", "Contract: {f:contract}", "Annual value: {f:annual_value}", "Commenced: {f:commenced}", "Renewal date: {f:renewal_date}", "Notice period: {f:notice_period}", "Auto renews: {f:auto_renews}", "Key terms: {f:key_terms}"]),
 'crm.send_buyer_quality_claims': send('Send: buyer quality claims', 'Your quality claim on a shipment', "Here is the quality claim you raised and where it stands:", ["Buyer: {f:buyer}", "Date raised: {f:raised}", "Shipment or container: {f:shipment}", "Issue: {f:issue}", "Claim amount: {f:claim_amount}", "Settled: {f:settled}"]),
 'crm.send_export_incentive_claims': send('Send: export incentive claims', 'Export incentive claim details', "Here are the details of the export incentive claim for this shipment:", ["Scheme: {f:scheme}", "Shipment: {f:shipment}", "Claim value: {f:claim_value}", "Received: {f:received}"]),
 'crm.send_export_licence_checks': send('Send: export licence and sanctions checks', 'Export licence and sanctions check', "Before we load, every buyer and destination is checked for licence and sanctions rules. Here is the result:", ["Buyer: {f:buyer}", "Destination: {f:destination}", "Result: {f:result}", "Value: {f:value}"]),
 'crm.send_export_orders': send('Send: export orders', 'Your export order with {company}', "Here are the details of your export order:", ["Buyer: {f:buyer}", "Incoterm: {f:incoterm}", "Destination: {f:destination}", "Order value: {f:order_value}"]),
 'crm.trade_welcome': E('Welcome, in your words', 'Containers that arrive with the right papers', "Hello {name},\n\nWe export [your products] from [your country] to importers and buyers. Every quote states the Incoterm and the documents you will receive.\n\nWhat that means for you:\n- We price FOB, CIF or [your Incoterms], so you compare like for like.\n- Commercial invoice, packing list, certificate of origin and [your other documents] are checked against your import rules before loading.\n- Loading photos, plus container and vessel details as soon as it sails.\n- Labels, language and units prepared for your market once you tell us the rules.\n\nReply any time with a question.\n\n{company}"),
}
SPEC['regional_distributors'] = {
 'chat.trade_faq': C('Answers to common questions', [
  "What is your minimum order for delivery? [your minimum order for delivery].",
  "Which towns do you deliver to? We cover [your delivery area]. Send your address and we will check your route.",
  "Do you give credit? Yes, after a credit check, on [your terms].",
  "What if my delivery is short? Tell the driver or message us, and we credit it or bring it on the next route."]),
 'crm.send_principal_and_outlet_agreements': send('Send: principal and outlet agreements', 'Your agreement summary with {company}', "Here is the summary of the agreement we hold with you:", ["Party: {f:counterparty}", "Agreement type: {f:agreement_type}", "Total value: {f:total_value}", "Commenced: {f:commenced}", "Expiry date: {f:expires_on}", "Termination notice: {f:termination_notice}", "Signed copy held: {f:signed_copy}", "Service levels: {f:service_levels}"]),
 'crm.send_van_sales': send('Send: van sales', 'Your van sale from {company}', "Here is the record of what our van sold to your outlet:", ["Outlet: {f:outlet}", "Payment: {f:payment}", "Sale value: {f:sale_value}", "Cases: {f:cases}"]),
 'crm.trade_welcome': E('Welcome, in your words', 'Local stock, local delivery, a rep who visits', "Hello {name},\n\nWe supply shops, workshops and caterers across [your region]. Order today for delivery [your delivery promise], or collect from our depot.\n\nWhat that means for you:\n- Our vans run [your delivery days] through [your towns], so small top-up orders are worth it.\n- Your rep checks your shelves, suggests an order and brings new lines.\n- Need it now? Collect from [your depot address] during [your opening hours].\n- We carry regional lines the national suppliers do not list.\n\nReply any time with a question.\n\n{company}"),
}
SPEC['national_distributors'] = {
 'chat.trade_faq': C('Answers to common questions', [
  "Can you cover our whole estate? We deliver to [your coverage area]. Send your site list and we will confirm each one.",
  "Can branches order on their own? Yes. Each site orders within limits set by head office.",
  "How are prices set? [your pricing review policy]. Review dates go into the contract.",
  "Can we start with a few sites? Yes. Many accounts start with a pilot region."]),
 'crm.send_customer_returns': send('Send: key account returns', 'Your return from {company}', "Here is the return we have logged for your account:", ["Account: {f:customer}", "Date returned: {f:returned}", "Item or SKU: {f:item}", "Reason: {f:reason}", "Remedy: {f:remedy}", "Refund or credit: {f:refund_amount}"]),
 'crm.send_key_account_orders': send('Send: key account orders', 'Your order and delivery record', "Here is the record of your order and delivery:", ["Key account: {f:account}", "Delivery DC: {f:dc}", "Order value: {f:order_value}", "Delivered on time: {f:on_time}"]),
 'crm.send_principal_and_key_account_agreements': send('Send: principal and key account agreements', 'Your agreement summary with {company}', "Here is the summary of the agreement we hold with you:", ["Party: {f:party}", "Contract type: {f:contract_type}", "Annual value: {f:annual_value}", "Effective from: {f:effective_from}", "Expiry date: {f:expires_on}", "Break notice: {f:break_notice}", "Auto renews: {f:auto_renews}", "Service levels: {f:service_levels}"]),
 'crm.send_sales_force_targets': send('Send: sales force targets', 'Your sales against target this month', "Here is your sales against target for the month:", ["Sales rep: {f:rep}", "Month: {f:month}", "Sales: {f:sales}", "Target: {f:target}"]),
 'crm.trade_welcome': E('Welcome, in your words', 'One supplier for every site you run', "Hello {name},\n\nWe supply retail chains, multi-site operators and contractors with [your product range] across the country. One contract, one invoice, delivered to each branch.\n\nWhat that means for you:\n- One agreed price list at every site, with no regional drift.\n- Deliveries from [your depots] to each branch on its own schedule.\n- One monthly statement for head office, broken down by site and cost centre.\n- Spend reports by branch and product, to spot overuse and plan budgets.\n\nReply any time with a question.\n\n{company}"),
}
SPEC['master_distributors'] = {
 'chat.trade_faq': C('Answers to common questions', [
  "Is there a minimum annual volume? [your volume requirement]. Smaller resellers can start on [your entry tier].",
  "Do you sell to end users? [your channel policy]. We protect our reseller accounts.",
  "What are the payment terms? [your payment terms], after a credit check.",
  "How fast do you dispatch? Orders placed before [your cut-off time] usually ship the same day."]),
 'crm.send_allocation_to_sub_distributors': send('Send: allocation', 'Your stock allocation from {company}', "Here is your allocation for the week:", ["Sub-distributor: {f:sub_distributor}", "SKU: {f:sku}", "Week: {f:week}", "Cases allocated: {f:cases}"]),
 'crm.send_channel_inventory_reporting': send('Send: channel inventory report', 'Your channel stock report', "Here is the stock you reported to us:", ["Sub-distributor: {f:sub_distributor}", "Report date: {f:report_date}", "Stock on hand (cases): {f:stock_cases}", "Days cover: {f:days_cover}"]),
 'crm.send_network_incentives': send('Send: network incentives', 'Your incentive earnings', "Here is what you earned under our network incentive scheme:", ["Sub-distributor: {f:sub_distributor}", "Scheme: {f:scheme}", "Incentive earned: {f:incentive}", "Paid: {f:paid}"]),
 'crm.send_network_returns': send('Send: network warranty and returns', 'Your warranty return with {company}', "Here is the warranty return we have logged for you:", ["Sub-distributor: {f:sub_distributor}", "Date: {f:returned}", "Product: {f:product}", "Reason: {f:reason}", "Units: {f:units}", "Credit issued: {f:credit_issued}"]),
 'crm.send_sub_distributor_agreements': send('Send: sub-distributor agreements', 'Your sub-distributor agreement summary', "Here is the summary of your sub-distributor agreement with us:", ["Sub-distributor: {f:client}", "Contract: {f:contract}", "Annual value: {f:annual_value}", "Effective from: {f:effective_from}", "Expiry date: {f:expires_on}", "Break notice: {f:break_notice}", "Legal reviewed: {f:legal_reviewed}", "Service levels: {f:service_levels}"]),
 'crm.send_sub_distributor_network': send('Send: sub-distributor network', 'Your place in our network', "Here is how you sit in our sub-distributor network:", ["Sub-distributor: {f:sub_distributor}", "Region: {f:region}", "Tier: {f:tier}", "Outlets served: {f:outlets_served}"]),
 'crm.trade_welcome': E('Welcome, in your words', 'Deep stock behind you, so you do not lose a sale', "Hello {name},\n\nWe back resellers, sub-distributors and integrators who sell [brand names]. You get tiered pricing and live stock levels from day one.\n\nWhat that means for you:\n- Live stock and incoming quantities for every line in the portal.\n- Price tiers that move with your volume: [your tier structure].\n- Product specialists who help you spec a job before you quote it.\n- Blind shipping to your customer, on your paperwork.\n- Project pricing on large jobs, requested from the manufacturer for you.\n\nReply any time with a question.\n\n{company}"),
}
SPEC['sales_agents'] = {
 'chat.trade_faq': C('Answers to common questions', [
  "What commission do you charge? [your commission rate and structure], agreed in writing.",
  "Do you carry competing brands? [your conflict policy]. We never take a directly competing line without telling you.",
  "Who handles orders and delivery? [your model]. Usually orders come to you, and you ship and invoice.",
  "How long is the agreement? [your typical term], with notice periods for both sides."]),
 'crm.send_commission_statements': send('Send: commission statements', 'Commission statement for {f:period}', "Here is the commission statement for the period:", ["Principal: {f:principal}", "Period: {f:period}", "Commission due: {f:commission}", "Commission received: {f:received}"]),
 'crm.send_customer_contact_consents': send('Send: customer contact consents', 'Consent record for your buyer contacts', "Here is the consent we hold to contact this buyer on your behalf:", ["Customer contact: {f:subject_name}", "What for: {f:request_type}", "Date given: {f:given_on}", "Consent status: {f:consent_status}", "Records covered: {f:records_covered}", "Channel: {f:channel}", "Review by: {f:review_by}"]),
 'crm.send_customer_visit_reports': send('Send: customer visit reports', 'Visit report for your range', "Here is the report from our visit to this buyer:", ["Customer: {f:customer_ref}", "Outcome: {f:outcome}", "Visit date: {f:visit_date}", "Samples left: {f:samples_left}"]),
 'crm.send_orders_passed_to_principals': send('Send: orders passed to principals', 'Order passed to you', "We took this order and passed it to you. Please confirm it so we can tell the buyer:", ["Customer: {f:customer_ref}", "Principal: {f:principal}", "Order value: {f:order_value}", "Confirmed by principal: {f:confirmed}"]),
 'crm.trade_welcome': E('Welcome, in your words', 'A sales team in [your territory], paid on results', "Hello {name},\n\nWe sell for manufacturers and brands who want buyers in [your territory] without hiring a sales force. We work on commission.\n\nWhat that means for you:\n- We already call on [your buyer types] in [your territory] every month, so your range gets seen quickly.\n- You pay commission on orders shipped: [your commission structure]. No salary to carry.\n- We show your range at [your trade shows] next to complementary brands.\n- Monthly field reports on visits, orders, buyer feedback and competitor pricing.\n\nReply any time with a question.\n\n{company}"),
}
SPEC['franchise_distribution'] = {
 'chat.trade_faq': C('Answers to common questions', [
  "Are these the franchise-agreed prices? Yes, pricing follows [your agreement with the franchisor]. Ask us for the current list.",
  "What if I run out before my delivery day? [your urgent delivery option].",
  "Do you deliver to my outlet? We deliver to [your delivery area]. Send your postcode and we will confirm.",
  "Can I order equipment and spare parts too? Yes. Approved equipment and [your parts range] are in the same catalogue."]),
 'crm.send_franchise_supply_agreements': send('Send: franchise supply agreements', 'Your supply agreement summary', "Here is the summary of your supply agreement with us:", ["Franchisee: {f:party}", "Agreement type: {f:agreement_type}", "Contract value: {f:contract_value}", "Start date: {f:starts_on}", "Expiry date: {f:expires_on}", "Break notice: {f:break_notice}", "Signed copy held: {f:signed_copy}", "Key terms: {f:key_terms}"]),
 'crm.send_franchisee_supply_orders': send('Send: franchisee supply orders', 'Your supply order for {f:delivery_date}', "Here is your supply order for the next delivery:", ["Franchisee: {f:franchisee}", "Delivery date: {f:delivery_date}", "Order value: {f:order_value}", "Mandatory items: {f:mandatory_items}"]),
 'crm.send_product_returns': send('Send: product returns and credits', 'Your return and credit', "Here is the return we have logged for your outlet:", ["Franchisee: {f:customer}", "Date returned: {f:returned}", "Item or SKU: {f:item}", "Reason: {f:reason}", "Remedy: {f:remedy}", "Refund or credit: {f:refund_amount}"]),
 'crm.send_royalty_and_marketing_fund': send('Send: royalty and marketing fund', 'Your royalty and marketing fund statement', "Here is your royalty and marketing fund statement:", ["Franchisee: {f:franchisee}", "Gross sales: {f:gross_sales}", "Royalty due: {f:royalty}", "Marketing fund contribution: {f:ad_fund}"]),
 'crm.trade_welcome': E('Welcome, in your words', 'Every approved item, delivered on a fixed day', "Hello {name},\n\nWe supply franchisees of [franchise brand] with the approved list, so you never fail an audit for the wrong supplies.\n\nWhat that means for you:\n- Your catalogue shows only items approved by [franchise brand], so the wrong one cannot be ordered.\n- Deliveries arrive on your chosen day and time window, outside your busy hours.\n- Your supply order is pre-filled from your usual usage. You adjust it, not start from scratch.\n- Short or damaged items are credited on the delivery note, so your books match.\n\nReply any time with a question.\n\n{company}"),
}
SPEC['dealer_networks'] = {
 'chat.trade_faq': C('Answers to common questions', [
  "Is there a joining fee? [your joining fee or opening order policy]. We explain every cost before you sign.",
  "Is my area still open? Send the form with your location and we check territory availability first.",
  "What do I have to stock? Dealers usually carry [your minimum display range]. We help you choose for your customers.",
  "Can I sell other brands too? [your exclusivity policy]. It is written clearly in the dealer agreement.",
  "How long does approval take? Usually [your approval time] once we have your details."]),
 'crm.send_dealer_agreements': send('Send: dealer agreements', 'Your dealer agreement summary', "Here is the summary of your dealer agreement with us:", ["Dealer: {f:client}", "Contract type: {f:contract_type}", "Total value: {f:total_value}", "Start date: {f:starts_on}", "End date: {f:ends_on}", "Notice period: {f:notice_period}", "Legal reviewed: {f:legal_reviewed}", "Key terms: {f:key_terms}"]),
 'crm.send_dealer_recall_completion': send('Send: recall completion', 'Recall progress at your dealership', "Here is how the recall campaign stands at your dealership. Please book in the open units:", ["Dealer: {f:dealer}", "Campaign: {f:campaign}", "Units still open: {f:units_open}", "Units done: {f:units_done}"]),
 'crm.send_dealer_stock_orders': send('Send: dealer stock orders', 'Your dealer stock order', "Here is the record of your stock order:", ["Dealer: {f:dealer}", "Order date: {f:order_date}", "Units ordered: {f:units}", "Floor plan financed: {f:floor_plan}"]),
 'crm.send_end_customer_data_sharing_consents': send('Send: customer data sharing consents', 'Consent to share customer details', "Here is the consent we hold to share this customer's details between you and us:", ["Customer: {f:person}", "Record type: {f:record_type}", "Date given: {f:given_on}", "Outcome: {f:outcome}", "People covered: {f:people_covered}", "Channel: {f:channel}", "Review by: {f:review_by}"]),
 'crm.send_warranty_claims_from_dealers': send('Send: dealer warranty claims', 'Your warranty claim', "Here is the warranty claim you submitted and where it stands:", ["Dealer: {f:dealer}", "Failure: {f:failure}", "Claim value: {f:claim_value}", "Approved: {f:approved}"]),
 'crm.trade_welcome': E('Welcome, in your words', 'Sell a brand your customers already ask for', "Hello {name},\n\nWe sign shops, workshops and showrooms as dealers for [brand]. Before anything else, we check your territory is open.\n\nWhat that means for you:\n- Enquiries from your area come to you, and we limit dealers per region: [your territory policy].\n- Customers who use the dealer finder on [brand] are sent to you with their details.\n- One published dealer price list, with changes announced [your notice period] ahead.\n- Displays, brochures and product training for your staff.\n- Stock and spare parts ordered from one portal and tracked to your door.\n\nReply any time with a question.\n\n{company}"),
}

def gen(trade):
    code = G + trade
    src = json.load(open(os.path.join(ROOT, 'in', code + '.json'), encoding='utf-8'))
    b = base(P[trade]); sp = SPEC[trade]
    out = []
    for r in src:
        k = r['module_key'] + '.' + r['key']
        w = sp.get(k) or b[k]
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': w['title'], 'body': w['body']})
    with open(os.path.join(ROOT, 'out', code + '.json'), 'w', encoding='utf-8') as f:
        json.dump(out, f, ensure_ascii=False, indent=1)

if __name__ == '__main__':
    for t in sys.argv[1:] or P: gen(t)
