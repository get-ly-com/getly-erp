import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
P = 'transportation_8.air_transportation.'

def E(subject, body): return {'subject': subject, 'body': body}
def S(body): return {'body': body}
def C(*r): return {'replies': list(r)}

def base(V):
    w = V['work']; ws = V['works']; cu = V['cust']; ref = V['ref']
    return {
     'invoice_sent': (f"Invoice for {ws}", E("Invoice {invoice_no} from {company}", f"Hello {{name}},\n\nInvoice {{invoice_no}} for {{total}} is attached for your {w} with us. It is due on {{due_date}}.\n\nYou can pay online with the link below. If you pay by bank transfer, please quote the invoice number.\n\n{{company}}")),
     'receipt': ("Payment receipt", E("Payment received for invoice {invoice_no}", "Hello {name},\n\nThank you. We received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.\n\n{company}")),
     'reminder_1': ("Payment reminder (friendly)", E("Invoice {invoice_no} is due soon", f"Hello {{name}},\n\nA reminder that invoice {{invoice_no}} for {{total}}, for your {w}, is due on {{due_date}}. If you have already paid, thank you, and please ignore this note.\n\n{{company}}")),
     'reminder_2': ("Payment reminder (overdue)", E("Invoice {invoice_no} is overdue", "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.\n\nPlease pay today, or reply if anything on the invoice looks wrong and we will check it with you.\n\n{company}")),
     'reminder_final': ("Final notice", E("Final notice: invoice {invoice_no}", f"Hello {{name}},\n\nWe still have not received payment for invoice {{invoice_no}} ({{total}}). Unless it is paid within 7 days we will {V['hold']} and may pass the debt to collection.\n\nIf there is a dispute, reply now so we can sort it.\n\n{{company}}")),
     'common': ("Saved replies", C(f"Thanks, I am checking your {w} now.", f"Could you send your {ref} so I can look it up?", "Sorry for the trouble. Here is what we will do: ...", f"Glad that is sorted. Anything else on your {w}?")),
     'auto_reply': ("Out-of-hours reply", S(f"{{company}}: thanks for your message. Our {V['desk']} is closed now and will reply when we open at {{open_time}}.")),
     'renewal_due': ("Agreement renewal coming up", E("Your agreement renews on {renewal_date}", f"Hello {{name}},\n\nYour agreement with {{company}} renews on {{renewal_date}}.\n\n{V['renew']} reply before then and we will go through the terms with you.\n\n{{company}}")),
     'birthday': ("Birthday greeting", E("Happy birthday from {company}", f"Hello {{name}},\n\nEveryone at {{company}} wishes you a happy birthday. {V['bday']}\n\n{{company}}")),
     'review_ask': ("Ask for a review", E("How did we do?", f"Hello {{name}},\n\nWould you take a minute to say how your {w} with {{company}} went? Honest feedback on {V['review']} helps other {cu}s choose and helps us improve.\n\nThank you,\n{{company}}")),
     'thank_you': (f"Thank you after {V.get('art','a')} {w}", E("Thank you from {company}", f"Hello {{name}},\n\nThank you for {V['thanks']}. We hope everything went as planned. If anything was not right, reply and tell us.\n\n{{company}}")),
     'welcome': (f"Welcome new {cu}", E("Welcome to {company}", f"Hello {{name}},\n\nThank you for choosing {{company}}. {V['welcome']}\n\n{{company}}")),
     'win_back': (f"Win back a lapsed {cu}", E(V['winsub'], f"Hello {{name}},\n\nIt has been a while since your last {w} with us. {V['win']}\n\n{{company}}")),
     'thank_you_sms': ("Thank-you text", S(f"{{company}}: thanks for {V['thanks']}, {{name}}. Reply here if you need anything.")),
     'first_touch': ("First touch to a lead", E(f"{V['leadsub']} for {{lead_company}}", f"Hello {{name}},\n\nI noticed {{reason}}. {{company}} {V['pitch']} Would a short call this week be useful?\n\n{{company}}")),
     'follow_up': ("Lead follow-up", E("Following up", f"Hello {{name}},\n\nFollowing up on my last note about {V['about']}. If now is not the right time, reply and I will check back later.\n\n{{company}}")),
     'arrived': (V['arr_t'], S(V['arr'])),
     'done': (V['done_t'], S(V['done'])),
     'on_way': (V['way_t'], S(V['way'])),
     'newsletter': ("Monthly newsletter", E("News from {company} this month", f"Hello {{name}},\n\nHere is what is new at {{company}} this month: {{news}}.\n\n{V['news']}\n\n{{company}}")),
     'offer': ("Seasonal offer", E("{offer_title} at {company}", f"Hello {{name}},\n\n{{offer_text}}\n\nThis offer ends {{end_date}}. {V['offer']}\n\n{{company}}")),
     'offer_sms': ("Offer text", S("{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.")),
     'quote_follow': ("Quote follow-up", E("Any questions about quote {quote_no}?", f"Hello {{name}},\n\nDo you have any questions about quote {{quote_no}}? {V['qf']}\n\n{{company}}")),
     'quote_sent': ("Quote sent", E("Your quote from {company}", f"Hello {{name}},\n\nThank you for your enquiry. Quote {{quote_no}} for {{total}} is attached and is valid until {{valid_until}}. {V['qs']}\n\nReply or click accept to go ahead.\n\n{{company}}")),
     'confirmed': ("Booking confirmed", E(f"Your {w} is booked for {{date}}", f"Hello {{name}},\n\nYour {w} is booked for {{date}} at {{time}}. Add it to your calendar with the link below. To change it, use the same link.\n\n{{company}}")),
     'no_show': (V['ns_t'], E(V['ns_sub'], f"Hello {{name}},\n\n{V['ns']}\n\n{{company}}")),
     'recall': ("Time to book again", E("Time to book your next {service}", "Dear {name},\n\nIt is time to book your next {service}. Pick a time that suits you here: {link}\n\n{company}")),
     'reminder': ("Booking reminder email", E("Reminder: {service} on {date}", f"Dear {{name}},\n\nA reminder of your {{service}} on {{date}} at {{time}}. {V['remind']}\n\nTo change or cancel, reply to this email.\n\n{{company}}")),
     'reminder_24h': ("Reminder 24 hours before", S(f"{{company}}: your {w} is tomorrow at {{time}}. Reply C to confirm or R to rearrange.")),
     'reminder_2h': ("Reminder 2 hours before", S(V['r2h'])),
     'pack_message': (V['pack_t'], S(V['pack'])),
    }

def det(intro, lines, close, subj, title):
    return (title, E(subj, "Hello {name},\n\n" + intro + "\n\n" + "\n".join(lines) + "\n\n" + close + "\n\n{company}"))

T = {}
T['air_charter'] = (dict(work='charter', works='charter flights', cust='client', ref='charter booking reference', hold='hold new charter bookings', desk='charter desk',
  renew='If your travel pattern or group sizes have changed,', bday='We hope the year ahead brings good trips.', review='the aircraft, the crew and how we handled the trip',
  thanks='flying with us', welcome='Send us your route, dates and headcount by reply and we will come back with aircraft options and one total price.',
  winsub='Planning another group trip?', win='If you have a team, tour or event to move, send the route and headcount and we will check aircraft for you.',
  leadsub='Group charter flights', pitch='arranges charter flights for teams, tour groups and events, with aircraft sized to the headcount.', about='charter flights for your group',
  arr_t='Driver arrived', arr='{company}: {technician} has arrived to take your group to the airport.', done_t='Trip done, rate us', done='{company}: your charter trip is complete. Thank you, {name}. How did we do? {link}',
  way_t='Transfer on the way', way='{company}: your airport transfer is about {eta} away. Driver: {technician}.',
  news='Reply if you have a trip coming up and want aircraft options.', offer='Reply with your route and dates to get a quote.',
  qf='If the route, dates or headcount have changed, tell us and we will re-quote.', qs='It shows the aircraft, operator and every cost.',
  ns_t='Missed departure', ns_sub='We missed you at the aircraft today', ns='Your charter was due to leave at {time} today and we could not reach your group. Reply and we will look at options to fly another time.',
  remind='Please bring passports for every passenger and keep bags within the agreed allowance.', r2h='{company}: your charter departs at {time} today. Please be at the terminal with passports ready.',
  pack_t='Flight brief', pack='{company}: charter {order_no} departs {date} {time} from {airport}. Passports and bags at the terminal by {cutoff}.'),
 {'trade_faq': ("Answers to common questions", C(
   "How far ahead should I book? Earlier gives more aircraft choice. We can often arrange short-notice trips, depending on availability and [your typical lead time].",
   "What does the price include? Each quote lists aircraft, crew, fuel, airport and handling costs. Extras such as de-icing or catering upgrades are named separately.",
   "Can I cancel? Cancellation terms depend on the operator and are written in the charter agreement before you sign. [your cancellation terms]",
   "Do you only fly one-way or return? Both, plus multi-leg trips. Send us the full itinerary and we will plan it.",
   "Who operates the aircraft? Licensed operators we work with. We name the operator in your quote.")),
  'send_charter_contracts_and_insurance': det("Here are the contract and insurance documents we hold for your charter:", ["Charterer: {f:holder_name}","Document type: {f:document_type}","Issued on: {f:issued_on}","Expires on: {f:expires_on}","Copies held: {f:copies_held}","Verified: {f:verified}"], "If anything differs from your copy, reply and we will correct it.", "Your charter contract and insurance documents", "Send: charter contract and insurance"),
  'send_charter_quotes': det("Here is a summary of your charter quote:", ["Quote number: {f:quote_number}","Route: {f:route}","Aircraft type: {f:aircraft_type}","Passengers: {f:passengers}","Block hours: {f:block_hours}","Price: {f:price}"], "If the route or headcount has changed, reply and we will re-quote.", "Charter quote {f:quote_number} from {company}", "Send: charter quote"),
  'send_passenger_data_and_privacy_notices': det("Here is the passenger data record we hold for your trip:", ["Passenger: {f:full_name}","What for: {f:request_type}","Date given: {f:given_on}","Consent status: {f:consent_status}","People covered: {f:people_covered}","Captured by: {f:captured_by}","Review by: {f:review_by}"], "If any of this is wrong, or you want to change your consent, reply to this email.", "Your passenger data record", "Send: passenger data and privacy notice"),
  'send_passenger_manifests': det("Here is the passenger manifest for your charter. Please check every name against passports:", ["Flight reference: {f:flight_reference}","Catering: {f:catering}","Passengers: {f:passengers}","Bags: {f:bags}","Passport check done: {f:passport_check_done}"], "If a name, bag count or catering note is wrong, reply before departure and we will fix it.", "Passenger manifest for {f:flight_reference}", "Send: passenger manifest"),
  'trade_welcome': ("Welcome, in your words", E("Fly your group on your schedule", "Hello {name},\n\nWe fly companies, sports teams, tour groups and events who need to move people together. Send your route and headcount and we will come back with aircraft that fit.\n\nWhat you get with us:\n- Aircraft sized to your headcount: seats and hold space matched to your passengers and kit, from a small jet to a full airliner, so you do not pay for empty rows.\n- Airports close to where you are going: we look at smaller airports near your venue or office to cut the drive at each end.\n- One total price: positioning, crew, fuel, landing and handling are all in the quote, so finance can approve it once.\n- One contact for changes: if your timings move, your account contact reworks the plan with the operator.\n\nReply any time with a question.\n\n{company}")),
 })

T['private_aviation'] = (dict(work='flight', works='private flights', cust='client', ref='trip reference', hold='pause new trip bookings', desk='flight desk',
  renew='If your flying, aircraft or programme needs have changed,', bday='We hope the year ahead brings easy travel.', review='the aircraft, the crew and how we looked after you',
  thanks='flying privately with us', welcome='Your advisor will be in touch to learn how you fly. To request a trip, reply with the route, date and passengers.',
  winsub='Flying again soon?', win='If you have trips coming up, send the route and dates and your advisor will set out the options.',
  leadsub='Private flying', pitch='looks after private flying for frequent travellers, families and businesses, from on-demand trips to aircraft management.', about='private flying',
  arr_t='Driver arrived', arr='{company}: {technician} has arrived to take you to the aircraft.', done_t='Trip done, rate us', done='{company}: welcome home, {name}. Your trip is complete. How did we do? {link}',
  way_t='Car on the way', way='{company}: your car to the airport is about {eta} away. Driver: {technician}.',
  news='Your advisor can talk you through anything here that fits how you fly.', offer='Reply to your advisor to plan a trip.',
  qf='If the dates, route or passengers have changed, tell us and we will update it.', qs='It shows the aircraft, the operator and the full cost.',
  ns_t='Missed departure', ns_sub='We missed you at the aircraft today', ns='Your flight was due to leave at {time} today and we could not reach you. Reply and your advisor will look at another time.',
  remind='Please bring passports for every passenger. Tell us of any catering or ground transport changes.', r2h='{company}: your aircraft is ready for {time} today. Your crew will meet you at the FBO.',
  pack_t='Flight brief', pack='{company}: trip {order_no} departs {date} {time} from {airport}. Please have passports and bags with the crew by {cutoff}.'),
 {'trade_faq': ("Answers to common questions", C(
   "Do I need to join a programme? No. You can fly on demand and move to a card or management later if it suits you.",
   "How is the price set? On-demand prices depend on the aircraft, the route and positioning. Programme terms are written down before you sign.",
   "Can you manage my aircraft? Yes. We talk through crew, maintenance, hangar and charter income in a consultation.",
   "Who operates the flights? Licensed operators, named in each booking. We share their safety standards on request.",
   "Is my information kept private? We only share the passenger details a flight needs, under [your privacy policy].")),
  'send_owner_and_guest_privacy_consents': det("Here is the privacy consent record we hold:", ["Owner or guest: {f:person}","Record type: {f:record_type}","Date given: {f:given_on}","Outcome: {f:outcome}","People covered: {f:people_covered}","Channel: {f:channel}","Renew by: {f:renew_by}"], "If any of this is wrong, or you want to change what we may share, reply to this email.", "Your privacy consent record", "Send: owner and guest privacy consent"),
  'send_owner_flight_requests': det("Here is your flight request as we have it:", ["Request number: {f:request_number}","Route: {f:route}","Departure date: {f:departure_date}","Passengers: {f:passengers}","Catering request: {f:catering_request}"], "Please check the details. If anything needs changing, reply and your advisor will update it with the crew.", "Your flight request {f:request_number}", "Send: owner flight request"),
  'trade_welcome': ("Welcome, in your words", E("Fly privately without a flight department", "Hello {name},\n\nWe look after frequent flyers, families and businesses that fly often. We look at how you travel and show you the simplest way to do it.\n\nWhat you get with us:\n- A comparison built on your flying: we take your real trips over [the last year] and price them across the options.\n- One advisor for every trip: the same person knows your preferences, your passengers and your usual airports.\n- Aircraft management with clear costs: if you own, crew, hangar, maintenance and charter income are in one statement.\n- Privacy by default: passenger lists and itineraries go only to those who need them for the flight.\n\nReply any time with a question.\n\n{company}")),
 })

T['helicopter_transport'] = (dict(work='helicopter flight', works='helicopter flights', cust='client', ref='flight reference', hold='hold new flight bookings', desk='operations desk',
  renew='If your flying needs or sites have changed,', bday='We hope to fly you somewhere good this year.', review='the flight, the pilot and how we planned the landing sites',
  thanks='flying by helicopter with us', welcome='To book, reply with your pick-up and drop-off points, date, passengers and bags. We will check landing sites and send a quote.',
  winsub='Need a helicopter again?', win='If you have a trip, a shoot or a site job coming up, tell us where and when and we will check landing sites.',
  leadsub='Helicopter transfers', pitch='flies executives, event guests, film crews and site teams by helicopter, with landing sites checked in advance.', about='helicopter flights',
  arr_t='Driver arrived', arr='{company}: {technician} has arrived to take you to the helipad.', done_t='Flight done, rate us', done='{company}: your flight is complete. Thank you, {name}. How did we do? {link}',
  way_t='Transfer on the way', way='{company}: your transfer to the helipad is about {eta} away. Driver: {technician}.',
  news='Reply if you have a flight in mind.', offer='Reply with your route and date to book.',
  qf='If the sites, passengers or date have changed, tell us and we will re-quote.', qs='It lists flying time, positioning and landing fees.',
  ns_t='Missed flight', ns_sub='We missed you at the helipad today', ns='Your helicopter flight was due at {time} today and we could not reach you. Would you like to book another time?',
  remind='Please tell us each passenger weight and bag size if you have not already. The pilot will confirm the weather on the day.', r2h='{company}: your helicopter flight is at {time} today. Please arrive in time for the safety brief.',
  pack_t='Flight brief', pack='{company}: flight {order_no} lifts {date} {time} from {airport}. Passengers and bags at the pad by {cutoff} for weighing and the safety brief.'),
 {'trade_faq': ("Answers to common questions", C(
   "What if the weather is bad? The pilot makes every safety decision. If we cannot fly, we will [your weather policy].",
   "Can you land anywhere? Landing needs the owner's permission and must meet aviation rules. We check your site for you.",
   "How many passengers can you take? It depends on the aircraft and the bags. Tell us your group and we will match an aircraft.",
   "Do you do filming or survey work? Yes, subject to the permits the job needs. Describe the task and we will plan it.",
   "How much does it cost? It depends on flying time, positioning and landing fees. Your quote lists each one.")),
  'send_landing_site_approvals': det("Here is the landing site record we hold:", ["Site name: {f:site_name}","Coordinates: {f:coordinates}","Approach slope (deg): {f:approach_slope_deg}","Approved: {f:approved}","Obstacles noted: {f:obstacles_noted}"], "If anything on the site has changed, such as new wires, trees or buildings, reply and tell us before the flight.", "Landing site record: {f:site_name}", "Send: landing site approval"),
  'send_offshore_passenger_weights': det("Here are the passenger and freight weights for your offshore flight:", ["Flight reference: {f:flight_reference}","Passengers: {f:passengers}","Total body weight (kg): {f:total_body_weight_kg}","Freight (kg): {f:freight_kg}","HUET certified: {f:huet_certified}"], "If any weight or HUET status is wrong, reply before check-in so the load sheet is right.", "Offshore weights for {f:flight_reference}", "Send: offshore passenger weights"),
  'send_passenger_data_and_briefing_records': det("Here is the passenger and briefing record we hold:", ["Passenger: {f:full_name}","Record type: {f:record_type}","Date given: {f:given_on}","Consent status: {f:consent_status}","People covered: {f:people_covered}","Channel: {f:channel}","Expires on: {f:expires_on}"], "If any of this is wrong, or you want to change your consent, reply to this email.", "Your passenger and briefing record", "Send: passenger data and briefing record"),
  'trade_welcome': ("Welcome, in your words", E("Get there by helicopter, from the field next door", "Hello {name},\n\nWe fly executives, event organisers, film crews and site teams who need to skip the roads. Tell us where and when, and we will find a landing site and quote.\n\nWhat you get with us:\n- Landing sites checked for you: we confirm where we can land near your start and end point and arrange permissions.\n- The right aircraft for the job: passenger seats, camera mounts or underslung loads planned for your task.\n- Weather planned in: we tell you the weather limits up front and how a change affects the booking.\n- A safety brief you can follow: passengers get a clear safety and baggage brief before they fly.\n\nReply any time with a question.\n\n{company}")),
 })

T['air_ambulance'] = (dict(work='medical flight', works='medical flights', cust='client', ref='mission number', hold='refer the account for review', desk='coordination desk',
  renew='If your patient volumes or service needs have changed,', bday='We wish you a good year ahead.', review='how we coordinated the flight and kept you informed',
  thanks='trusting us with this medical flight', welcome='Your coordinator will keep you updated at each step. Reply to this email any time with questions about the patient transfer.',
  winsub='Planning a patient transfer?', win='If you have a patient who needs to travel, reply with where they are and where they need to go and a coordinator will call you.',
  leadsub='Air ambulance transfers', pitch='coordinates air ambulance and medical escort flights bed to bed for hospitals, insurers and families.', about='air ambulance transfers',
  arr_t='Ground crew arrived', arr='{company}: {technician} and the ground crew have arrived for the patient transfer.', done_t='Handover done, feedback', done='{company}: the patient has been handed over at the receiving hospital. Thank you, {name}. Feedback: {link}',
  way_t='Ground ambulance on the way', way='{company}: the ground ambulance is about {eta} away. Crew lead: {technician}.',
  news='Reply if you would like to talk to a coordinator about any of this.', offer='Reply to talk to a coordinator.',
  qf='If the patient details, dates or destination have changed, tell us and we will update it.', qs='It lists the aircraft, the medical crew, ground transfers and any waiting time.',
  ns_t='Transfer did not go ahead', ns_sub='The patient transfer did not go ahead today', ns='The transfer was planned for {time} today but did not go ahead. Reply and your coordinator will agree the next step with you and the hospital.',
  remind='Please have the medical summary and the patient documents ready. Your coordinator will confirm with both hospitals.', r2h='{company}: the patient transfer is set for {time} today. Your coordinator will update you at each step.',
  pack_t='Mission brief', pack='{company}: mission {order_no} departs {date} {time} from {airport}. Patient documents and one bag to the crew by {cutoff}.'),
 {'trade_faq': ("Answers to common questions", C(
   "How much does an air ambulance cost? It depends on distance, the aircraft and the medical crew needed. We send a written quote after a short call, and [your payment and insurance terms].",
   "How fast can you fly? It depends on the patient being cleared to fly and the receiving hospital accepting them. Our usual planning time is [your typical lead time].",
   "Can a family member travel with the patient? Often yes, depending on the aircraft and the patient's needs. Tell us and we will confirm.",
   "Do you work with insurers? We can send the quote and medical summary to the insurer you name. The insurer decides on cover.",
   "Which areas do you fly? We arrange flights across [your service area]. Ask us about any route.")),
  'send_commissioning_and_service_contracts': det("Here is a summary of your service contract with us:", ["Commissioner: {f:client}","Contract: {f:contract}","Annual value: {f:annual_value}","Start date: {f:starts_on}","Renewal date: {f:renewal_date}","Notice period: {f:notice_period}","Auto renews: {f:auto_renews}","Key terms: {f:key_terms}"], "If anything differs from your copy, reply and we will check it.", "Your service contract summary", "Send: commissioning and service contract"),
  'send_in_flight_patient_records': det("Here is the in-flight record for the patient, as logged by the medical crew:", ["Mission number: {f:mission_number}","Patient age: {f:patient_age}","Heart rate: {f:heart_rate}","SpO2 percent: {f:spo_percent}","Interventions: {f:interventions}"], "If anything in this record looks wrong, reply and we will check it with the crew.", "In-flight record for mission {f:mission_number}", "Send: in-flight patient record"),
  'trade_welcome': ("Welcome, in your words", E("Bringing your patient home with one team", "Hello {name},\n\nWe arrange medical flights for families, insurers and hospitals. Tell us where the patient is and where they need to go, and one coordinator plans it bed to bed.\n\nWhat you get with us:\n- One coordinator, bed to bed: the same person arranges the ground ambulance, the flight and the handover at the receiving hospital.\n- A crew matched to the patient: the medical team and equipment are planned around the condition your doctor describes, with [your qualifications] on board.\n- A quote that lists what is in it: aircraft, crew, ground transfers and any waiting time, line by line, before you agree.\n- Paperwork handled with you: we tell you which documents each hospital and country needs and help gather them.\n\nReply any time with a question.\n\n{company}")),
 })

T['airport_operations'] = (dict(art='an', work='airport service', works='airport services', cust='airline partner', ref='flight number or account reference', hold='review credit terms on your account', desk='airport operations desk',
  renew='If your schedule, fleet or terminal needs have changed,', bday='We look forward to working together this year.', review='slots, turnarounds and how our teams supported your flights',
  thanks='operating at our airport', welcome='Your account lead will be your contact for slots, charges, handling and terminal planning. Reply with your schedule and fleet to get started.',
  winsub='Planning a return to our airport?', win='If you are planning new routes or seasons, send us the aircraft and schedule and we will set out slots and charges.',
  leadsub='A new route', pitch='works with airlines and cargo carriers to launch and grow routes, with slots, handling and charges set out clearly.', about='a new route at our airport',
  arr_t='Airport team arrived', arr='{company}: {technician} from the airport team is at your stand.', done_t='Work done, rate us', done='{company}: the work at your stand is done. Thank you, {name}. How did we do? {link}',
  way_t='Airport team on the way', way='{company}: our airport team is about {eta} away. Contact: {technician}.',
  news='Your account lead can talk you through how this affects your operation.', offer='Reply to your account lead to discuss it.',
  qf='If your aircraft type or schedule has changed, tell us and we will update the charges.', qs='It sets out slots, charges and services for your aircraft type.',
  ns_t='Missed meeting', ns_sub='We missed you today', ns='We had you booked for {time} today. Would you like to set another time?',
  remind='Your account lead will have the slot and charges information ready.', r2h='{company}: see you at {time} today. Please report to the airport operations office.',
  pack_t='Arrival brief', pack='{company}: flight {order_no} is planned {date} {time} at {airport}. Final crew, passenger and stand details to ops by {cutoff}.'),
 {'trade_faq': ("Answers to common questions", C(
   "Do you have slots available? It depends on the season and time of day. Tell us your preferred times and we will check against [your slot coordination process].",
   "What do airport charges add up to? It depends on aircraft weight, passengers and parking time. We send a charges breakdown for your fleet with the proposal.",
   "Who handles ground operations? We explain which handlers work at the airport and help you set up agreements with them.",
   "Do you offer route incentives? Some routes qualify for [your incentive scheme]. We will tell you what applies to your plans.",
   "Can you take wide-body aircraft? Tell us the type and we will confirm runway, stand and terminal fit.")),
  'send_airline_and_concession_contracts': det("Here is a summary of your contract with the airport:", ["Counterparty: {f:party}","Contract type: {f:contract_type}","Annual value: {f:annual_value}","Start date: {f:starts_on}","Expiry date: {f:expires_on}","Termination notice: {f:termination_notice}","Legal reviewed: {f:legal_reviewed}","SLA terms: {f:sla_terms}"], "If anything differs from your copy, reply and we will check it.", "Your airport contract summary", "Send: airline and concession contract"),
  'send_airside_vehicle_permits': det("Here are the airside permit details for your vehicle:", ["Vehicle reg: {f:vehicle_reg}","Zone: {f:zone}","Issued on: {f:issued_on}","Permit days: {f:permit_days}","Inspected: {f:inspected}"], "The permit must be displayed while the vehicle is airside. If any detail is wrong, reply and we will reissue it.", "Airside permit for {f:vehicle_reg}", "Send: airside vehicle permit"),
  'send_passenger_data_and_cctv_requests': det("Here is the record of your data or CCTV request:", ["Requester: {f:full_name}","What for: {f:request_type}","Date given: {f:given_on}","Consent status: {f:consent_status}","People covered: {f:people_covered}","Captured by: {f:captured_by}","Review by: {f:review_by}"], "If any of this is wrong, reply to this email and we will correct it.", "Your data or CCTV request record", "Send: passenger data and CCTV request"),
  'trade_welcome': ("Welcome, in your words", E("Launch your new route with us", "Hello {name},\n\nWe work with airlines, charter operators and cargo carriers looking at a new service. Tell us your aircraft and schedule and we will send a clear proposal for slots, handling and charges.\n\nWhat you get with us:\n- One contact for the whole route: your account lead brings slots, handling, fuel, security and terminal planning into one conversation.\n- Charges you can model: landing, parking and passenger charges for your aircraft type, so you can run your route numbers.\n- Turnaround planning with the ground team: stand allocation, gate access and turnaround time for your fleet, walked through before your first flight.\n- Route launch support: what we can offer for launches, from local marketing to [your incentive scheme].\n\nReply any time with a question.\n\n{company}")),
 })

T['ground_handling'] = (dict(work='turnaround', works='handling services', cust='airline', ref='flight number', hold='review service on your account', desk='station control',
  renew='If your schedule, aircraft types or service levels have changed,', bday='Thank you for working with our station teams.', review='turnaround times, ramp and passenger service',
  thanks='using our handling team', welcome='Send us your schedule and procedures and your station manager will plan staff and equipment against them.',
  winsub='Back at our stations?', win='If you are adding flights or stations, send your schedule and we will propose services and rates.',
  leadsub='Ground handling', pitch='handles ramp, passenger, baggage and cargo for airlines, charter and cargo operators.', about='ground handling at your stations',
  arr_t='Ramp team arrived', arr='{company}: {technician} and the ramp team are at the stand.', done_t='Turnaround done, rate us', done='{company}: the turnaround is complete. Thank you, {name}. How did we do? {link}',
  way_t='Ramp team on the way', way='{company}: the ramp team is about {eta} from the stand. Lead: {technician}.',
  news='Reply if you want to discuss any of this for your flights.', offer='Reply to your station manager to discuss it.',
  qf='If your schedule or aircraft types have changed, tell us and we will update the proposal.', qs='It lists rates per turnaround by aircraft type and any extras.',
  ns_t='Missed meeting', ns_sub='We missed you today', ns='We had you booked for {time} today. Would you like to set another time?',
  remind='Your station manager will have the staffing and equipment plan ready.', r2h='{company}: see you at {time} today at the station.',
  pack_t='Turnaround brief', pack='{company}: flight {order_no} is due {date} {time} at {airport}. Load and passenger figures to station control by {cutoff}.'),
 {'trade_faq': ("Answers to common questions", C(
   "Which services do you offer? [your services], including passenger, ramp, baggage and cargo handling. Ask about others.",
   "Which stations do you cover? We operate at [your stations].",
   "Can you work with our systems? We can train staff on your departure control and load control systems. Tell us which you use.",
   "How are rates set? Per turnaround by aircraft type, plus extras for ad-hoc services. All are listed in the proposal.",
   "How fast can you start? It depends on staffing and training. We give a start date in the proposal.")),
  'trade_welcome': ("Welcome, in your words", E("Turn every flight on time at your station", "Hello {name},\n\nWe handle ramp, passenger and cargo work for airlines, charter and cargo operators. Send your schedule and we will propose services and rates.\n\nWhat you get with us:\n- Turnarounds to your standard: staff and equipment planned against your turnaround time, with crews briefed on your procedures.\n- Passenger, ramp and cargo in one contract: check-in, boarding, baggage, loading and cargo by one team you can call.\n- Delay codes you can check: each flight's timings and delay reasons are logged and shared with you.\n- A start-up plan for new stations: we train staff on your systems and run a walk-through before your first flight.\n\nReply any time with a question.\n\n{company}")),
 })

T['aviation_maintenance'] = (dict(work='maintenance check', works='maintenance work', cust='operator', ref='job card number', hold='hold new work on your account', desk='maintenance control',
  renew='If your fleet or maintenance programme has changed,', bday='Thank you for trusting us with your aircraft.', review='downtime, findings and the records we returned',
  thanks='bringing your aircraft to us', welcome='Send us the work package and tail number by reply and we will come back with a slot, planned downtime and a price.',
  winsub='Checks coming due?', win='If you have checks, inspections or repairs coming up, send the work package and we will offer a slot.',
  leadsub='Maintenance slots', pitch='carries out checks, inspections and repairs for operators, owners and flight schools.', about='maintenance slots for your aircraft',
  arr_t='Engineer arrived', arr='{company}: {technician} has arrived at the aircraft.', done_t='Work done, rate us', done='{company}: the work on your aircraft is complete. Thank you, {name}. How did we do? {link}',
  way_t='Engineer on the way', way='{company}: our engineer is about {eta} from your aircraft. Engineer: {technician}.',
  news='Reply if you want a slot for any upcoming check.', offer='Reply with the tail number and work package to book.',
  qf='If the work package has changed, tell us and we will update the price and downtime.', qs='It shows the planned downtime and the price for the work package.',
  ns_t='Aircraft not delivered', ns_sub='Your aircraft did not arrive today', ns='We had your aircraft booked in for {time} today but it did not arrive. Would you like us to offer another slot?',
  remind='Please send the aircraft with its tech log and any open defects listed.', r2h='{company}: we are ready to receive your aircraft at {time} today.',
  pack_t='Extra work approval', pack='{company}: we found {issue} on your aircraft. The repair costs {amount}. Reply YES to approve, or call us to discuss.'),
 {'common': ("Saved replies", C("Thanks, I am checking your aircraft's work now.", "Could you send your job card number so I can check?", "Sorry for the trouble. Here is what we will do: ...", "Glad that is sorted. Anything else on the aircraft?")),
  'trade_faq': ("Answers to common questions", C(
   "Which aircraft types do you work on? We work on [your aircraft types]. Tell us your type and we will confirm.",
   "How long will the check take? It depends on the check and what we find. We give a planned downtime in the quote and update you on any change.",
   "What if you find extra work? We send each finding with photos and a price. Nothing extra is done without your approval.",
   "Can you do AOG repairs? Contact us with the details. Response depends on staff and parts available during [your AOG support hours].",
   "Where are you based? Our hangar is at [your airport]. We can also discuss mobile teams for [your service area].")),
  'send_mro_customer_agreements': det("Here is a summary of your maintenance agreement with us:", ["Operator: {f:counterparty}","Contract: {f:contract}","Annual value: {f:annual_value}","Commenced: {f:commenced}","Renewal date: {f:renewal_date}","Termination notice: {f:termination_notice}","Signed copy held: {f:signed_copy}","Service levels: {f:service_levels}"], "If anything differs from your copy, reply and we will check it.", "Your maintenance agreement summary", "Send: MRO customer agreement"),
  'send_warranty_claims': det("Here is where your warranty claim stands:", ["Operator: {f:customer}","Claim date: {f:claim_date}","Component and serial: {f:component}","Issue: {f:issue}","Amount claimed: {f:claim_amount}","Outcome: {f:outcome}"], "If you have more evidence, such as a strip report, or anything here is wrong, reply to this email.", "Update on your warranty claim", "Send: warranty claim update"),
  'trade_welcome': ("Welcome, in your words", E("Your aircraft back in service on the planned date", "Hello {name},\n\nWe look after operators, owners and flight schools with checks, inspections or repairs due. Send the work package and we will reply with a slot, downtime and price.\n\nWhat you get with us:\n- Parts ordered before you land: we review the work package and order long-lead parts before the aircraft arrives.\n- Findings raised as they happen: you get each finding with photos and a price, and approve it before we carry on.\n- A downtime date you can plan around: we give you a return-to-service date and tell you if it moves.\n- Records ready for your auditor: work packs and certificates come back with the aircraft, signed off under [your approvals].\n\nReply any time with a question.\n\n{company}")),
  'abandoned': ("Parts order not finished", E("Your parts order is not finished", "Hello {name},\n\nYour parts request is saved but not sent. Finish it here: {basket_link}\n\n{company}")),
  'order_confirm': ("Parts order confirmed", E("Your order {order_no} is confirmed", "Hello {name},\n\nThank you for your order. We will tell you when the parts ship, with their certificates.\n\n{company}")),
  'shipped': ("Parts shipped", E("Your parts are on the way", "Hello {name},\n\nYour order {order_no} has shipped. Track it here: {tracking_link}\n\n{company}")),
 })

def build(c):
    V, extra = T[c]
    b = base(V); b.update(extra)
    src = json.load(open(os.path.join(ROOT, 'in', P + c + '.json'), encoding='utf-8'))
    out = []
    for r in src:
        title, body = b[r['key']]
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': title, 'body': body})
    json.dump(out, open(os.path.join(ROOT, 'out', P + c + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)

for c in (sys.argv[1:] or T): build(c)
