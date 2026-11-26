"""Rebuild in/<code>.json for the maritime group from the SQL output (base + per-trade diffs)."""
import json, os
HERE = os.path.dirname(os.path.abspath(__file__))
IN = os.path.join(HERE, '..', '..', 'in')
G = 'transportation_8.maritime_transportation.'

def E(mk, key, title, subject, body): return {"key": key, "body": {"body": body, "subject": subject}, "kind": "email", "title": title, "module_key": mk}
def S(mk, key, title, body): return {"key": key, "body": {"body": body}, "kind": "sms", "title": title, "module_key": mk}
def C(mk, key, title, replies): return {"key": key, "body": {"replies": replies}, "kind": "canned", "title": title, "module_key": mk}
def SEND(key, noun, fields):
    lines = "\n".join(f"{a}: {{f:{b}}}" for a, b in fields)
    return E('crm', key, f"Send: {noun}", f"Your {noun} details from {{company}}",
             f"Hello {{name}},\n\nHere are the details of your {noun} with us:\n\n{lines}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{{company}}")
def FAQ(r): return C('chat', 'trade_faq', 'Answers to common questions', r)
def TW(subject, intro, bullets):
    b = "\n".join(f"- {x}" for x in bullets)
    return E('crm', 'trade_welcome', 'Welcome, in your words', subject,
             f"Hello {{name}},\n\n{intro}\n\nWhat you get with us:\n{b}\n\nReply any time if you have a question.\n\n{{company}}")

def noun_rows(n, N, role, ref):
    return {
        'common': C('chat', 'common', 'Saved replies', ["Thanks, I am looking into this now.", f"Could you send your {ref} number so I can check?", "Sorry for the trouble. Here is what we will do: ...", "Glad that is sorted. Anything else?"]),
        'thank_you': E('crm', 'thank_you', f"Thank you after {N}", "Thank you from {company}", f"Hello {{name}},\n\nThank you for your {n}. We hope everything was as you expected. Reply any time if not."),
        'welcome': E('crm', 'welcome', f"Welcome new {role}", "Welcome to {company}", "Hello {name},\n\nThank you for choosing {company}. Book collections through your account or by reply. Every shipment gets a tracking link and proof of delivery."),
        'win_back': E('crm', 'win_back', f"Win back a lapsed {role}", "We miss you at {company}", f"Hello {{name}},\n\nIt has been a while since your last {n}. Here is what is new, and we would love to see you again."),
        'thank_you_sms': S('crm', 'thank_you_sms', 'Thank-you text', f"Thanks for your {n} with {{company}}, {{name}}. Reply here if you need anything."),
        'confirmed': E('scheduler', 'confirmed', 'Booking confirmed', f"Your {n} is booked for {{date}}", f"Hello {{name}},\n\nYour {n} is booked for {{date}} at {{time}}. Add it to your calendar with the link below. To change it, use the same link."),
        'reminder_24h': S('scheduler', 'reminder_24h', 'Reminder 24 hours before', f"Reminder: your {n} with {{company}} is tomorrow at {{time}}. Reply C to confirm or R to rearrange."),
    }

B = noun_rows('trip', 'Trip', 'Shipper', 'trip')
BASE = [
 E('accounting','invoice_sent','Invoice sent','Invoice {invoice_no} from {company}',"Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}."),
 E('accounting','receipt','Payment receipt','Thank you, payment received',"Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}."),
 E('accounting','reminder_1','Payment reminder (friendly)','Reminder: invoice {invoice_no} is due',"Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this."),
 E('accounting','reminder_2','Payment reminder (overdue)','Invoice {invoice_no} is now overdue',"Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice."),
 E('accounting','reminder_final','Final notice','Final notice: invoice {invoice_no}',"Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection."),
 B['common'],
 'FAQ',
 S('chat','auto_reply','Out-of-hours reply',"Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."),
 E('contracts','renewal_due','Renewal coming up','Your agreement renews on {renewal_date}',"Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then."),
 E('crm','birthday','Birthday greeting','Happy birthday from {company}',"Hello {name},\n\nEveryone at {company} wishes you a happy birthday."),
 E('crm','review_ask','Ask for a review','How did we do?',"Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot."),
 'SENDS',
 B['thank_you'], 'TW', B['welcome'], B['win_back'], B['thank_you_sms'],
 E('discovery','first_touch','First touch to a lead','A quick idea for {lead_company}',"Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?"),
 E('discovery','follow_up','Lead follow-up','Following up',"Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later."),
 S('field','arrived','Technician arrived',"{company}: {technician} has arrived for your job."),
 S('field','done','Job done, rate us',"{company}: your job is done. Thank you, {name}. How did we do? {link}"),
 S('field','on_way','Driver on the way',"{company}: your delivery is about {eta} away. Driver: {technician}."),
 S('field','pack_message','Trip update',"{company}: truck {vehicle} is on route, ETA {eta}."),
 E('marketing','newsletter','Monthly newsletter','News from {company} this month',"Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon."),
 E('marketing','offer','Seasonal offer','{offer_title} at {company}',"Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}."),
 S('marketing','offer_sms','Offer text',"{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
 E('revenue','quote_follow','Quote follow-up','Any questions about your quote?',"Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need."),
 E('revenue','quote_sent','Quote sent','Your quote from {company}',"Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead."),
 B['confirmed'],
 E('scheduler','no_show','Missed booking','We missed you today',"Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?"),
 E('scheduler','recall','Time to book again','Time to book your next {service}',"Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}"),
 E('scheduler','reminder','Appointment reminder email','Reminder: {service} on {date}',"Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}"),
 B['reminder_24h'],
 S('scheduler','reminder_2h','Reminder 2 hours before',"See you at {time} today at {company}."),
]

SUBS = [
 E('subscriptions','cancel','Cancellation confirmed','Your plan has been cancelled',"Hello {name},\n\nYour {plan} plan ends on {end_date}. We are sorry to see you go; reply to tell us why if you have a moment."),
 E('subscriptions','failed','Payment failed','We could not take your payment',"Hello {name},\n\nYour payment for {plan} did not go through. Please update your card here: {link}"),
 E('subscriptions','plan_change','Plan changed','Your {company} plan has changed',"Hi {name},\n\nYour plan with {company} is now {plan} at {amount}.\n\nThank you for staying with us."),
 E('subscriptions','renewal','Renewal notice','Your plan renews on {renewal_date}',"Hello {name},\n\nYour {plan} plan renews on {renewal_date} for {amount}. No action needed."),
 E('subscriptions','trial_ending','Trial ending','Your trial ends on {end_date}',"Hi {name},\n\nYour trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep it.\n\nIf you would rather not continue, you can cancel before then."),
]

T = {}
T['container_shipping'] = dict(
 faq=["Which ports do you call? [your port rotation].","Do you take reefer and special boxes? [your equipment types]. Tell us your cargo.","How much free time is included? Stated in each quote, by port.","Can I get a contract rate? Yes, for regular volume over [your contract period].","What about dangerous goods? Subject to class and vessel. Ask us first."],
 sends=[SEND('send_cargo_damage_claims','cargo damage claims',[('BL number','bl_number'),('Cause','cause'),('Claim date','claim_date'),('Claim amount','claim_amount'),('Settled','settled')]),
        SEND('send_container_bookings','container bookings',[('Booking number','booking_number'),('Port of loading','port_of_loading'),('Port of discharge','port_of_discharge'),('Container type','container_type'),('TEU','teu')]),
        SEND('send_container_demurrage','container demurrage',[('Container number','container_number'),('Returned on','returned_on'),('Free days','free_days'),('Days used','days_used'),('Demurrage charged','demurrage_charged')]),
        SEND('send_service_contracts_and_slot_agreements','service contracts and slot agreements',[('Shipper or carrier','counterparty'),('Contract','contract'),('Total value','total_value'),('Commenced','commenced'),('End date','ends_on'),('Break notice','break_notice'),('Signed copy held','signed_copy'),('Service levels','service_levels')]),
        SEND('send_vgm_declarations','vgm declarations',[('Container number','container_number'),('Method','method'),('Declared on','declared_on'),('Gross mass (kg)','gross_mass_kg'),('Shipper signed','shipper_signed')])],
 tw=TW("Your boxes on the booked sailing, at a rate you can quote","For importers, exporters and forwarders moving full containers. Clear rates, confirmed space and early notice if a sailing changes.",["Confirmed space: Space allocation for regular shippers on [your services].","All-in rates: Freight and surcharges shown together.","Free time stated up front: Demurrage and detention terms in the quote.","Early notice of changes: You hear about roll-overs and delays first."]))
T['bulk_shipping'] = dict(
 faq=["Which cargoes do you carry? [your cargoes].","What vessel sizes do you have? [your fleet or vessel sizes].","How is demurrage handled? Rates and laytime are agreed in the charter party before fixing.","Can you do regular contracts? Yes, under a contract of affreightment.","Which regions do you trade? [your trading areas]."],
 sends=[SEND('send_laytime_statements','laytime statements',[('Charter party reference','charter_party_reference'),('Laytime allowed hours','laytime_allowed_hours'),('Laytime used hours','laytime_used_hours'),('Demurrage','demurrage'),('Despatch','despatch')]),
        SEND('send_off_hire_claims','off-hire claims',[('Voyage reference','voyage_ref'),('Reason','reason'),('Start date','start_date'),('Off-hire hours','off_hire_hours'),('Agreed','agreed')]),
        SEND('send_voyage_charters','voyage charters',[('Charter party reference','charter_party_reference'),('Cargo','cargo'),('Laycan start','laycan_start'),('Tonnes','tonnes'),('Freight rate','freight_rate')])],
 tw=TW("Your cargo lifted in your laycan, at a rate you can plan","For traders, miners, mills and producers shipping dry bulk. Tell us the cargo and ports and we come back with a vessel and terms.",["Vessels matched to your ports: Size, draft and gear checked against load and discharge ports.","Clear main terms: Freight, laytime, demurrage and payment set out plainly.","Voyage updates: Positions and ETAs shared from loading to discharge.","Contracts of affreightment: Regular cargoes can be covered by [your COA terms]."]))
T['oil_tankers'] = dict(
 faq=["Which grades do you carry? [your cargo grades].","Which areas do you trade? [your trading areas].","How is demurrage charged? At the rate and laytime agreed before fixing.","Do you offer time charters? Yes, subject to vessel availability.","Is my enquiry confidential? Yes."],
 sends=[SEND('send_charter_parties','charter parties',[('Charterer','party'),('Agreement type','agreement_type'),('Total value','total_value'),('Commenced','commenced'),('Renewal date','renewal_date'),('Termination notice','termination_notice'),('Signed copy held','signed_copy'),('Service levels','service_levels')])],
 tw=TW("The right tanker on your laycan, cleared to load at your terminal","For traders, refiners and distributors shipping crude or clean products. Vessels vetted, terms clear, voyages followed closely.",["Vetting checked up front: Vessel approvals reviewed against your terminals before fixing.","Clean and dirty tonnage: [your vessel types] for crude and products.","Clear terms: Freight, laytime, demurrage and heating stated plainly.","Voyage tracking: Positions and ETAs shared until discharge."]))
T['lng_carriers'] = dict(
 faq=["What vessels do you have? [your fleet details].","Do you do short-term voyages? Yes, subject to vessel availability.","Who handles terminal approvals? We work with you and the terminal on compatibility and vetting.","How are terms set? By duration, vessel and market. Indicative terms come first.","Is my enquiry confidential? Yes."],
 sends=[SEND('send_charter_and_spa_contracts','charter and spa contracts',[('Counterparty','counterparty'),('Agreement type','agreement_type'),('Contract value','contract_value'),('Start date','starts_on'),('End date','ends_on'),('Termination notice','termination_notice'),('Legal reviewed','legal_reviewed'),('SLA terms','sla_terms')]),
        SEND('send_custody_transfer_measurements','custody transfer measurements',[('Cargo reference','cargo_reference'),('Terminal','terminal'),('Surveyor','surveyor'),('Volume (m³)','volume_m'),('Gross heating value','gross_heating_value')])],
 tw=TW("LNG shipping capacity lined up before your cargo is ready","For LNG traders, portfolio players and project developers. Spot voyages, multi-cargo deals and time charters discussed with one commercial team.",["Vessels checked for terminal fit: Compatibility with your load and discharge terminals reviewed early.","Clear commercial terms: Hire, boil-off, cool-down and positioning set out plainly.","Spot, series or time charter: Options sized to your portfolio.","Operational contact: A named operator for each voyage."]))
T['passenger_shipping'] = dict(
 faq=["How many guests can you take? Depends on vessel. [your vessel capacities].","What is included? Vessel, crew and fuel. Catering and extras are listed separately.","What if the weather is bad? The master decides on safety. [your weather policy] applies.","What deposit is required? [your deposit terms].","Where do you sail? [your waters]."],
 sends=[SEND('send_cabin_allocations','cabin allocations',[('Booking reference','booking_reference'),('Cabin number','cabin_number'),('Cabin class','cabin_class'),('Berths','berths')]),
        SEND('send_passenger_data_consents','passenger data consents',[('Passenger','person'),('Consent type','consent_type'),('Date received','received_on'),('Status','status'),('Forms signed','forms_signed'),('Channel','channel'),('Review by','review_by')]),
        SEND('send_refunds_compensation','refunds and compensation',[('Date received','received'),('Passenger','customer'),('Issue','issue'),('Booking or job reference','reference'),('Refund or compensation','compensation'),('Resolved','resolved')])],
 tw=TW("Take your guests on the water, with the whole vessel to yourselves","For event planners, tour operators and companies moving groups by water. Private charters for parties, tours and transfers.",["Vessels sized to your group: From small boats to larger passenger vessels.","Your route, your timing: Pick-up and drop-off planned around your event.","Catering and setup: Food, drinks and layout arranged with [your partners].","Crew briefed for your event: A crew that knows your plan."]))
T['cruise_operations'] = dict(nouns=('order','Order','Traveller','order'),
 faq=["What is included in the price? Each option lists meals, drinks, taxes and gratuities. Extras are named.","What deposit do I pay? [your deposit terms].","Can I cancel? [your cancellation terms], shown before you book.","Is it suitable for children or limited mobility? Tell us your needs and we will suggest suitable ships and cabins.","Do I need travel insurance? We recommend it. Cover is your choice."],
 sends=[SEND('send_guest_data_and_medical_consents','guest data and medical consents',[('Guest','person'),('What for','request_type'),('Date given','given_on'),('Consent status','consent_status'),('Records covered','records_covered'),('Method','method'),('Expires on','expires_on')]),
        SEND('send_guest_folio_charges','guest folio charges',[('Cabin number','cabin_number'),('Outlet','outlet'),('Charge date','charge_date'),('Amount','amount')]),
        SEND('send_guest_medical_visits','guest medical centre visits',[('Guest','guest_name'),('Complaint','complaint'),('Visit date','visit_date'),('Fee','fee'),('Isolated','isolated')]),
        SEND('send_shore_excursion_bookings','shore excursion bookings',[('Cabin number','cabin_number'),('Excursion','excursion'),('Port','port'),('Guests','guests'),('Price per guest','price_per_guest')]),
        SEND('send_shore_excursion_operator_contracts','shore excursion operator contracts',[('Operator','client'),('Agreement type','agreement_type'),('Annual value','annual_value'),('Commenced','commenced'),('End date','ends_on'),('Termination notice','termination_notice'),('Auto renews','auto_renews'),('Service levels','service_levels')])],
 tw=TW("A cruise that fits your dates, budget and pace","For couples, families and groups planning a cruise. Tell us what matters to you and we find sailings with clear prices and honest cabin advice.",["Sailings matched to you: Options picked for your dates, ports and travel style.","Cabin advice: Which cabins are quieter, steadier or closer to what you need.","What is included, in writing: Meals, drinks, gratuities and excursions listed clearly.","Help on board and after: One contact for changes before you sail."]),
 drop=['arrived','done','pack_message'], pack_after='win_back', pack=S('crm','pack_message','Travel documents',"{company}: your tickets and vouchers for {trip} are attached. Have a great trip."))
T['ferry_services'] = dict(
 faq=["Which routes do you run? [your routes].","How many count as a group? [your minimum group size].","Can I change vehicles or names? Yes, under the terms in your booking.","What if the crossing is cancelled for weather? We move you to the next available crossing under [your disruption policy].","Do you offer freight accounts? Yes, for regular hauliers."],
 sends=[SEND('send_ferry_passenger_data_and_cctv_requests','ferry passenger data and cctv requests',[('Passenger','person'),('What for','request_type'),('Date signed','signed_on'),('Status','status'),('People covered','people_covered'),('Method','method'),('Review by','review_by')]),
        SEND('send_ferry_ticket_sales','ferry ticket sales',[('Sailing','sailing'),('Ticket type','ticket_type'),('Tickets','tickets'),('Revenue','revenue')])],
 tw=TW("Your group or trailer on the crossing you need","For coach operators, school groups, hauliers and event organisers. Group and freight rates on [your routes], with space held for you.",["Space held for your group: Seats, lanes or lounges reserved on your crossing.","Freight accounts: Regular trailers on account with booking online.","One contact: A bookings team that knows your trip.","Clear change terms: Name and vehicle changes in writing."]))
T['port_operations'] = dict(nouns=('shipment','Shipment','Client','shipment'),
 faq=["What cargo do you handle? [your cargo types].","What draft can you take? [your maximum draft].","Can you offer berth windows? For regular calls, subject to [your berthing policy].","How are tariffs calculated? By vessel, cargo and services. All in the proposal.","Is there rail access? [your hinterland links]."],
 sends=[SEND('send_gate_transactions','gate transactions',[('Truck registration','truck_registration'),('Container number','container_number'),('Direction','direction'),('Turn time minutes','turn_time_minutes')]),
        SEND('send_pilotage_and_towage','pilotage and towage',[('Vessel','vessel_name'),('Pilot','pilot'),('Movement','movement'),('Movement date','movement_date'),('Tugs used','tugs_used'),('Billed','billed')]),
        SEND('send_terminal_damage_claims','terminal cargo damage claims',[('Shipping line or cargo owner','customer'),('Date lodged','lodged'),('Consignment reference','reference'),('Claim type','type'),('Amount claimed','claim_amount'),('Outcome','outcome')]),
        SEND('send_terminal_service_agreements','terminal service agreements',[('Shipping line','party'),('Agreement type','agreement_type'),('Annual value','annual_value'),('Effective from','effective_from'),('Renewal date','renewal_date'),('Notice period','notice_period'),('Signed copy held','signed_copy'),('SLA terms','sla_terms')])],
 tw=TW("Faster turnarounds and cargo that moves straight through","For shipping lines, cargo owners and forwarders. Berth windows, stevedoring, storage and hinterland links in one proposal.",["Berth windows: Planned windows for regular calls.","Stevedoring and storage: Loading, discharge and yard storage in one place.","Clear tariffs: Charges set out for your vessel and cargo type.","Hinterland links: Road and rail connections from the terminal."]),
 drop=['pack_message'], tail=SUBS+[S('supply_chain','pack_message','Receipt confirmed',"{company}: we received {units} units for {client}. Discrepancies: {issues}.")])
T['ship_management'] = dict(
 faq=["What types do you manage? [your vessel types].","How is the fee set? A management fee per vessel, plus the agreed operating budget.","Can we keep our crew? Yes, we can review and retain crew.","How long does handover take? We agree a plan with you before starting.","Do you handle dry dockings? Yes, planning and supervision."],
 sends=[SEND('send_ship_management_agreements','ship management agreements',[('Owner','counterparty'),('Agreement type','agreement_type'),('Contract value','contract_value'),('Commenced','commenced'),('Renewal date','renewal_date'),('Notice period','notice_period'),('Signed copy held','signed_copy'),('Key terms','key_terms')])],
 tw=TW("Your vessels run safely and on budget, with no surprises","For owners of one vessel or a small fleet. Technical, crew and compliance management with an operating budget you can follow.",["An agreed budget: Operating costs agreed and reported monthly.","Crew sourced and trained: Crew managed under [your manning standards].","Compliance followed: Class, flag and inspection readiness tracked.","A named superintendent: One technical contact for your vessel."]))
T['shipbuilding'] = dict(nouns=('order','Order','Customer','order'),
 faq=["What types do you build? [your vessel types].","How long does a build take? It depends on type and size. We give a schedule with the offer.","Can you build to our design? Yes, or we can design with you.","How are payments staged? Against build milestones.","Who classes the vessel? The class society you choose."],
 sends=[SEND('send_guarantee_claims','guarantee period claims',[('Hull number','hull'),('Claim date','claim_date'),('System','system'),('Defect','claim'),('Repair cost','repair_cost'),('Accepted by yard','accepted')])],
 tw=TW("Your new vessel built to your operation, delivered on schedule","For operators, ports and authorities planning workboats, ferries or specialised vessels. Design, build and delivery with one yard.",["Design around your work: Layout and equipment shaped by how you operate.","Clear build schedule: Milestones you can follow.","Change control: Changes priced and agreed before work.","Support after delivery: Warranty and service under [your warranty terms]."]),
 drop=['arrived','done','pack_message'], tail=[S('supply_chain','pack_message','Shipment ready',"{company}: order {order_no} is ready to ship on {date}.")])
T['ship_repair'] = dict(nouns=('job card','Job card','Customer','job card'),
 faq=["What size vessels can you take? [your dock dimensions].","How long will repairs take? Estimated in the quote and updated daily.","Can you do emergency repairs? Ask us. It depends on [your capacity].","How are extras charged? At agreed unit rates, approved before work.","Where is the yard? [your location]."],
 sends=[SEND('send_dry_dock_bookings','dry dock bookings',[('Vessel','vessel'),('Dock','dock'),('Survey type','survey_type'),('Docking date','docking_date'),('Days in dock','days_in_dock')]),
        SEND('send_guarantee_claims','repair guarantee claims',[('Owner or vessel','owner'),('Claim date','claim_date'),('Work item','work'),('Defect','defect'),('Repair cost','repair_cost'),('Accepted by yard','accepted')]),
        SEND('send_repair_specifications','repair specifications',[('Vessel','vessel'),('Job number','job_number'),('Steel renewal (kg)','steel_renewal_kg'),('Hours quoted','hours_quoted'),('Class witnessed','class_witnessed')]),
        SEND('send_repair_variation_orders','repair variation orders',[('Vessel','vessel_name'),('Reason','reason'),('Raised on','raised_on'),('Amount','amount'),('Owner approved','owner_approved')])],
 tw=TW("Back at sea on the date in your schedule","For owners and managers planning dry docks or needing repairs afloat. Slot, duration and price agreed before your vessel arrives.",["Materials ready on arrival: Steel and long-lead parts ordered from your spec.","Extras priced before work: Each extra job priced and approved by your superintendent.","Daily progress: Daily reports and meetings with your team.","Afloat and in dock: Afloat repairs and riding squads as well as dry docking."]),
 ecommerce=[E('ecommerce','abandoned','Left in basket','You left something in your basket',"Hello {name},\n\nYour basket is saved. Complete your job card here: {basket_link}"),
            E('ecommerce','order_confirm','Online Job card confirmed','Your job card {order_no} is confirmed',"Hello {name},\n\nThank you for your job card. We will tell you when it ships."),
            E('ecommerce','shipped','Job card shipped','Your job card is on the way',"Hello {name},\n\nYour job card {order_no} has shipped. Track it here: {tracking_link}")],
 pack=S('field','pack_message','Extra work approval',"{company}: we found {issue} on your vehicle. Fixing it costs {amount}. Reply YES to approve."))

def build(c, t):
    nr = noun_rows(*t['nouns']) if 'nouns' in t else B
    out = []
    for r in BASE:
        if r == 'FAQ': out.append(FAQ(t['faq'])); continue
        if r == 'SENDS': out.extend(t['sends']); continue
        if r == 'TW': out.append(t['tw']); continue
        k = r['key']
        if k in t.get('drop', []): continue
        if k in nr and r is B.get(k): r = nr[k]
        if k == 'pack_message' and 'pack' in t and 'pack_after' not in t: r = t['pack']
        if k == 'arrived' and 'ecommerce' in t: out.extend(t['ecommerce'])
        out.append(r)
        if 'pack_after' in t and k == t['pack_after']: pass
        if 'pack_after' in t and k == 'thank_you_sms' and False: pass
    if 'pack_after' in t:  # cruise: pack_message sits before thank_you_sms
        i = [x['key'] for x in out].index('thank_you_sms'); out.insert(i, t['pack'])
    out.extend(t.get('tail', []))
    return out

if __name__ == '__main__':
    for c, t in T.items():
        rows = build(c, t)
        json.dump(rows, open(os.path.join(IN, G + c + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
        print(c, len(rows))
