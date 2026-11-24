import json, os, copy
W = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(W, '..', '..'))
G = 'transportation_8.rail_transportation.'
P = json.load(open(os.path.join(W, 'passenger_in.json'), encoding='utf-8'))
D = json.load(open(os.path.join(W, 'diffs.json'), encoding='utf-8'))
PSEND = {'send_delay_repay', 'send_franchise_and_access_contracts', 'send_rail_cctv_and_smartcard_data_requests'}
k = lambda r: (r['module_key'], r['kind'], r['key'])

def build_in(t):
    if t == 'passenger_rail':
        return P
    rows = [r for r in P if r['key'] not in PSEND and not (t == 'railway_infrastructure' and k(r) == ('field', 'sms', 'pack_message'))]
    over = {k(r): r for r in D[t]}
    out = [over.pop(k(r), r) for r in rows]
    return out + list(over.values())

def E(title, subject, body): return {'title': title, 'body': {'subject': subject, 'body': body}}
def S(title, body): return {'title': title, 'body': {'body': body}}
def C(title, replies): return {'title': title, 'body': {'replies': replies}}

def sendmail(what, lines, outro):
    return ("Hello {name},\n\nHere is what we hold on " + what + ". Please check each line:\n\n" + "\n".join(lines)
            + "\n\n" + outro + " If anything is wrong, reply to this email and we will correct it.\n\n{company}")

def common(v):
    n = v['noun']
    r = {
     'invoice_sent': E('Invoice sent', 'Invoice {invoice_no} from {company}',
        "Hello {name},\n\nInvoice {invoice_no} for " + v['inv'] + " is attached. The total is {total}, due on {due_date}.\n\nYou can pay online with the link below. If a line does not match what you booked, reply and we will check it.\n\n{company}"),
     'receipt': E('Payment receipt', 'Payment received for invoice {invoice_no}',
        "Hello {name},\n\nThank you. We received {amount} on {date} against invoice {invoice_no}. Your balance with us is now {balance}.\n\nKeep this email for your records.\n\n{company}"),
     'reminder_1': E('Payment reminder (friendly)', 'Invoice {invoice_no} is due on {due_date}',
        "Hello {name},\n\nA reminder that invoice {invoice_no} for {total} is due on {due_date}. It covers " + v['inv'] + ".\n\nIf you have already paid, thank you, and please ignore this.\n\n{company}"),
     'reminder_2': E('Payment reminder (overdue)', 'Invoice {invoice_no} is {days_overdue} days overdue',
        "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.\n\nPlease pay today. If there is a problem with the invoice, reply and tell us what it is so we can sort it.\n\n{company}"),
     'reminder_final': E('Final notice', 'Final notice: invoice {invoice_no}',
        "Hello {name},\n\nWe still have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause " + v['pause'] + " and may pass the debt to collection.\n\nIf you are disputing the invoice, reply now so we can talk it through.\n\n{company}"),
     'common': C('Saved replies', ["Thanks, I am checking this for you now.",
        "Could you send me your " + v['ref'] + " so I can look it up?",
        "Sorry about this. Here is what we will do: ...",
        "Good, that is sorted. Is there anything else on " + v['your'] + "?"]),
     'auto_reply': S('Out-of-hours reply', "{company}: thanks for your message. The office is closed now. We will reply when we open at {open_time}."),
     'renewal_due': E('Renewal coming up', 'Your ' + v['agree'] + ' renews on {renewal_date}',
        "Hello {name},\n\nYour " + v['agree'] + " with {company} renews on {renewal_date}.\n\nIf you want to change anything before then, such as " + v['change'] + ", reply to this email and we will go through it with you.\n\n{company}"),
     'birthday': E('Birthday greeting', 'Happy birthday from {company}',
        "Hello {name},\n\nEveryone at {company} wishes you a happy birthday. Thank you for " + v['bday'] + ".\n\n{company}"),
     'review_ask': E('Ask for a review', 'How did we do on ' + v['your'] + '?',
        "Hello {name},\n\nWould you take a minute to say how " + v['your'] + " went with {company}? A short review helps other " + v['others'] + " decide, and tells us what to keep and what to fix.\n\nThank you.\n\n{company}"),
     'thank_you': E('Thank you after ' + v['Noun'], 'Thank you from {company}',
        "Hello {name},\n\nThank you for " + v['your'] + " with us. We hope " + v['hope'] + ".\n\nIf anything fell short, reply to this email and tell us. We read every reply.\n\n{company}"),
     'welcome': E('Welcome new ' + v['Cust'], 'Welcome to {company}',
        "Hello {name},\n\nThank you for choosing {company}. " + v['welcome'] + "\n\nReply to this email with any question and the team will pick it up.\n\n{company}"),
     'win_back': E('Win back a lapsed ' + v['Cust'], 'It has been a while, {name}',
        "Hello {name},\n\nIt has been a while since your last " + n + " with {company}. " + v['winback'] + "\n\nReply to this email and we will start planning it.\n\n{company}"),
     'thank_you_sms': S('Thank-you text', "{company}: thanks for your " + n + ", {name}. Reply here if you need anything."),
     'first_touch': E('First touch to a lead', 'A quick idea for {lead_company}',
        "Hello {name},\n\nI noticed {reason}. {company} " + v['pitch'] + "\n\nWould a short call this week be useful?\n\n{company}"),
     'follow_up': E('Lead follow-up', 'Following up',
        "Hello {name},\n\nFollowing up on my last note about " + v['topic'] + ". If now is not the right time, reply and I will check back later.\n\n{company}"),
     'arrived': S(v['arr_t'], v['arrived']),
     'done': S(v['done_t'], v['done']),
     'on_way': S(v['way_t'], v['on_way']),
     'newsletter': E('Monthly newsletter', 'News from {company} this month',
        "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nIf any of it affects " + v['your'] + ", reply and we will talk it through.\n\n{company}"),
     'offer': E('Seasonal offer', '{offer_title} at {company}',
        "Hello {name},\n\n{offer_text}\n\nThe offer ends {end_date}. Reply to this email to " + v['offer_cta'] + ".\n\n{company}"),
     'offer_sms': S('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
     'quote_follow': E('Quote follow-up', 'Any questions about quote {quote_no}?',
        "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. If " + v['adjust'] + " has changed, tell me and I will update it.\n\n{company}"),
     'quote_sent': E('Quote sent', 'Your quote from {company}',
        "Hello {name},\n\nThank you for asking. Quote {quote_no} for " + v['quote'] + " is attached. The total is {total} and it is valid until {valid_until}.\n\nTo go ahead, reply or click accept.\n\n{company}"),
     'confirmed': E('Booking confirmed', 'Your ' + v.get('conf',n) + ' is booked for {date}',
        "Hello {name},\n\nYour " + v.get("conf", n) + " is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.\n\n{company}"),
     'no_show': E('Missed booking', 'We missed you at {time} today',
        "Hello {name},\n\n" + v['noshow'] + " Would you like us to book another time? Reply and we will look at dates.\n\n{company}"),
     'recall': E('Time to book again', 'Time to book your next {service}',
        "Dear {name},\n\nIt is time to book your next {service}. " + v['recall'] + " Pick a date that suits you here: {link}\n\n{company}"),
     'reminder': E('Appointment reminder email', 'Reminder: {service} on {date}',
        "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}. " + v['remind'] + "\n\nIf you need to change or cancel, please reply to this email.\n\n{company}"),
     'reminder_24h': S('Reminder 24 hours before', "{company}: your " + n + " is tomorrow at {time}. Reply C to confirm or R to rearrange."),
     'reminder_2h': S('Reminder 2 hours before', "{company}: see you at {time} today. " + v['two_h']),
    }
    return r

V = {}
V['passenger_rail'] = dict(noun='group trip', Noun='Group trip', Cust='Group organiser', ref='booking reference', your='your group trip',
  inv='your group rail booking', pause='further group bookings', agree='group travel agreement', change='travel dates or group sizes',
  bday='travelling with us', others='group organisers', hope='the group travelled well and the seats worked out', welcome="Send us your dates, route and group size and we will come back with seats and a group fare. Names can be confirmed closer to travel.",
  winback='If you have a school trip, tour or team day coming up, we can reserve seats together again.', pitch='books groups onto trains with seats reserved together and one booking to manage.',
  topic='group rail travel', arr_t='Group host arrived', arrived='{company}: {technician} is at the station meeting point for your group.',
  done_t='Trip done, rate us', done='{company}: your group has arrived. Thank you, {name}. How did we do? {link}', way_t='Host on the way',
  on_way='{company}: your group host {technician} is about {eta} away from the meeting point.', offer_cta='hold seats for your group',
  adjust='the group size or travel date', quote='your group rail trip', noshow='We had your group booked for {time} today and did not see you at the station.',
  recall='Groups that book early have the best chance of seats together.', remind='Please have the group at the station meeting point in good time.',
  two_h='Please bring your booking reference.')
V['freight_rail'] = dict(conf='train slot', noun='freight booking', Noun='Freight booking', Cust='Shipper', ref='booking or wagon number', your='your freight booking',
  inv='your rail freight movements', pause='further train paths and wagons for your account', agree='rail freight contract', change='volumes, terminals or wagon types',
  bday='moving your freight by rail with us', others='shippers', hope='the train ran to plan and the cargo arrived as booked', welcome="Book trains through your account or by reply. Tell us your commodity, tonnes and terminals and we will plan wagons and a path.",
  winback='If you have a new flow or extra tonnes coming up, we can look at wagons and paths again.', pitch='moves bulk and heavy freight by rail between terminals, with road links for the first and last mile.',
  topic='moving your freight by rail', arr_t='Crew at the siding', arrived='{company}: {technician} is at your siding for the wagon placement.',
  done_t='Delivery done, rate us', done='{company}: your consignment has been delivered. Thank you, {name}. How did we do? {link}', way_t='Train on the way',
  on_way='{company}: your train is about {eta} from the terminal. Driver: {technician}.', offer_cta='book wagons at this rate',
  adjust='the tonnage, terminal or timing', quote='your rail freight flow', noshow='We had a wagon slot for your loading at {time} today and the cargo was not ready.',
  recall='Booking early gives us the best chance of the wagons and paths you need.', remind='Please have the cargo and paperwork ready at the terminal.',
  two_h='Please have the consignment ready for loading.')
V['high_speed_rail'] = dict(noun='trip', Noun='Trip', Cust='Corporate account', ref='booking reference', your='your team’s travel'.replace('’', "'"),
  inv='your team\'s high-speed rail travel', pause='new bookings on your corporate account', agree='corporate travel agreement', change='who can book or your fare terms',
  bday='travelling with us', others='businesses', hope='the trip was on time and your team could work on board', welcome="Your team can now book on your corporate account. All travel goes on one monthly invoice, and changes follow the terms of your account.",
  winback='If your team has city trips coming up, your corporate fares are ready to use.', pitch='runs fast city centre to city centre trains with corporate fares and one monthly invoice.',
  topic='corporate rail travel', arr_t='Host at the station', arrived='{company}: {technician} is at the station to meet your party.',
  done_t='Trip done, rate us', done='{company}: thanks for travelling, {name}. How was the trip? {link}', way_t='Host on the way',
  on_way='{company}: {technician} is about {eta} away to meet your party.', offer_cta='add this to your account',
  adjust='the routes or the number of travellers', quote='your corporate travel account', noshow='Your booking was for the {time} train today and we did not see you on board.',
  recall='Booking ahead gives your team the widest choice of trains.', remind='Please have your ticket ready at the gates.',
  two_h='Please have your ticket ready at the gates.')
V['urban_rail'] = dict(conf='pass session', noun='pass application', Noun='Pass application', Cust='Employer', ref='scheme or pass number', your='your staff pass scheme',
  inv='your staff commuter passes', pause='new pass applications under your scheme', agree='staff pass scheme', change='eligible staff or pass types',
  bday='running a commuter pass scheme with us', others='employers', hope='your staff are settled with their new passes', welcome="Your staff can now apply for passes through the online portal. We handle the passes and send you a payroll report for each deduction.",
  winback='If new starters are joining, we can open the scheme to them.', pitch='runs commuter pass schemes for employers, with the cost spread through payroll.',
  topic='a commuter pass scheme for your staff', arr_t='Scheme adviser arrived', arrived='{company}: {technician} has arrived for your staff pass session.',
  done_t='Session done, rate us', done='{company}: the staff pass session is finished. Thank you, {name}. How did we do? {link}', way_t='Adviser on the way',
  on_way='{company}: {technician} is about {eta} away for your staff pass session.', offer_cta='open it to your staff',
  adjust='the number of staff or pass types', quote='your staff commuter pass scheme', noshow='We had a pass session booked with you for {time} today.',
  recall='New starters can join at the next scheme window.', remind='Please have the list of staff applying ready.',
  two_h='Please have your staff list ready.')
V['metro_systems'] = dict(noun='campaign', Noun='Campaign', Cust='Advertiser', ref='booking reference', your='your campaign',
  inv='your station advertising and retail space', pause='new site bookings on your account', agree='advertising or retail agreement', change='sites, formats or dates',
  bday='advertising in our stations', others='advertisers', hope='the sites performed well and the installs went to plan', welcome="Tell us your dates, stations and formats and we will send a proposal with available sites.",
  winback='New sites and screens are available across the network if you are planning your next campaign.', pitch='sells poster, digital screen and kiosk space in busy metro stations.',
  topic='station advertising', arr_t='Installer arrived', arrived='{company}: {technician} has arrived at the station to install your campaign.',
  done_t='Install done, rate us', done='{company}: your campaign is installed and live. Thank you, {name}. How did we do? {link}', way_t='Installer on the way',
  on_way='{company}: {technician} is about {eta} away to install your artwork.', offer_cta='hold these sites',
  adjust='the stations, formats or dates', quote='your station campaign', noshow='We had a site visit booked with you at {time} today and did not see you.',
  recall='The best sites book up early.', remind='Please meet us at the station entrance.',
  two_h='Please meet us at the station entrance.')
V['tram_systems'] = dict(noun='tram hire', Noun='Tram hire', Cust='Hirer', ref='booking reference', your='your tram hire',
  inv='your private tram hire', pause='further hire bookings', agree='tram hire agreement', change='the date, route or numbers',
  bday='hiring a tram with us', others='people planning an event', hope='everyone enjoyed the ride and the photo stops', welcome="Send us your date, guest numbers and the stops you would like and we will come back with a route and a price.",
  winback='If you have a wedding, party or company event coming up, a tram can be yours for the day.', pitch='hires out whole trams for weddings, parties and company events, on your own route.',
  topic='a private tram hire', arr_t='Tram crew arrived', arrived='{company}: {technician} and your tram are at the pick-up stop.',
  done_t='Hire done, rate us', done='{company}: thank you for riding with us, {name}. How did we do? {link}', way_t='Tram on the way',
  on_way='{company}: your tram is about {eta} from the pick-up stop. Driver: {technician}.', offer_cta='hold the date',
  adjust='the guest numbers or route', quote='your private tram hire', noshow='Your tram was waiting at {time} today and we did not see your group.',
  recall='Popular dates go early, so it is worth booking ahead.', remind='Please have your guests at the pick-up stop a little early.',
  two_h='Please have your guests at the pick-up stop.')
V['railway_infrastructure'] = dict(noun='works', Noun='Works', Cust='Client', ref='works order or possession number', your='your rail works',
  inv='the track and civils works', pause='further works', agree='works agreement', change='the scope or possession dates',
  bday='working with us', others='network owners and contractors', hope='the works were handed back as planned', welcome="Send us the section, scope and your possession windows and we will plan the works around them.",
  winback='If you have renewals or maintenance planned, we can plan them around your next possessions.', pitch='plans and delivers track, civils and maintenance works inside your possession windows.',
  topic='track and civils works', arr_t='Site team arrived', arrived='{company}: {technician} has arrived on site and is signing in.',
  done_t='Works done, rate us', done='{company}: the works are complete and handed back. Thank you, {name}. How did we do? {link}', way_t='Site team on the way',
  on_way='{company}: our site team is about {eta} away. Lead: {technician}.', offer_cta='book it in',
  adjust='the scope or possession dates', quote='the works', noshow='We had a site visit with you booked for {time} today.',
  recall='Booking early helps us fit the work into your possession plan.', remind='Please confirm site access and any permits before the day.',
  two_h='Please confirm site access.')

SPEC = {
 'passenger_rail': {
  'trade_faq': C('Answers to common questions', ["How many people count as a group? [your minimum group size].",
     "Can we change numbers after booking? Yes, under the terms in your booking confirmation.",
     "Will the group sit together? We reserve seats together where we can and tell you before travel if not.",
     "Can you help passengers who need assistance? Yes. Tell us their needs when you book and we arrange it.",
     "How do we pay? [your payment terms]."]),
  'trade_welcome': E('Welcome, in your words', 'Your whole group seated together, on one fare',
     "Hello {name},\n\nWe book schools, tour operators, clubs and companies onto trains with one booking to manage.\n\nWhat you get with us:\n- Seats together: reserved in the same coach where available.\n- One group fare: one price for the group, under [your group fares].\n- Help at the station: assistance for groups on request.\n- Flexible names: confirm who is travelling closer to the day.\n\nReply with your dates and numbers and we will start.\n\n{company}"),
  'send_delay_repay': E('Send: delay repay claim', 'Your delay repay claim from {company}',
     sendmail('your delay repay claim', ["Passenger: {f:passenger}", "Travel date: {f:journey}", "Service: {f:service}", "Delay (minutes): {f:delay_minutes}", "Ticket type: {f:ticket_type}", "Compensation paid: {f:refund_amount}"], "We are sorry the train was late.")),
  'send_franchise_and_access_contracts': E('Send: franchise and access contract', 'Your franchise and access contract details',
     sendmail('your franchise and access contract', ["Counterparty: {f:client}", "Agreement type: {f:agreement_type}", "Annual value: {f:annual_value}", "Effective from: {f:effective_from}", "End date: {f:ends_on}", "Break notice: {f:break_notice}", "Auto renews: {f:auto_renews}", "Service levels: {f:service_levels}"], "This is a summary, not the signed contract.")),
  'send_rail_cctv_and_smartcard_data_requests': E('Send: CCTV and smartcard data request', 'Your CCTV and smartcard data request',
     sendmail('your CCTV and smartcard data request', ["Requester: {f:full_name}", "Request for: {f:request_type}", "Date received: {f:received_on}", "Consent status: {f:consent_status}", "Records covered: {f:records_covered}", "Logged by: {f:captured_by}", "Renew by: {f:renew_by}"], "We will contact you when the request is complete.")),
  'pack_message': S('Train update', '{company}: your group train, unit {vehicle}, is running. Expected at your station at {eta}.'),
 },
 'freight_rail': {
  'trade_faq': C('Answers to common questions', ["Which routes do you serve? [your network].",
     "What cargo can you move? [your cargo types].",
     "Do I need my own rail siding? Not always. We can load and unload at public terminals.",
     "How are rates set? By route, tonnage and the wagons your cargo needs.",
     "How fast can you start? It depends on train paths and wagon availability. We give you a start date in the quote."]),
  'trade_welcome': E('Welcome, in your words', 'Move heavy freight by rail, off congested roads',
     "Hello {name},\n\nWe work with producers, ports and shippers who have regular heavy or bulk flows, and plan trains around your volumes and terminals.\n\nWhat you get with us:\n- Regular trains for regular flows: services planned for your weekly tonnes.\n- Wagons for your cargo: [your wagon types] for bulk, containers or heavy loads.\n- First and last mile: road links to and from terminals arranged.\n- Lower emissions per load: ask us how rail compares with road for your flow.\n\nReply any time with a question.\n\n{company}"),
  'send_customer_claims': E('Send: freight claim', 'Your freight claim details from {company}',
     sendmail('your freight claim', ["Customer: {f:customer}", "Date lodged: {f:lodged}", "Consignment reference: {f:reference}", "Claim type: {f:type}", "Amount claimed: {f:claim_amount}", "Outcome: {f:outcome}"], "We will keep you updated until the claim is closed.")),
  'send_rail_freight_bookings': E('Send: freight booking', 'Your rail freight booking from {company}',
     sendmail('your rail freight booking', ["Booking reference: {f:booking_reference}", "Commodity: {f:commodity}", "Origin terminal: {f:origin_terminal}", "Destination terminal: {f:destination_terminal}", "Tonnes: {f:tonnes}"], "Please check the tonnes and terminals before loading.")),
  'send_rail_freight_contracts': E('Send: freight contract', 'Your rail freight contract summary',
     sendmail('your rail freight contract', ["Customer: {f:counterparty}", "Agreement type: {f:agreement_type}", "Contract value: {f:contract_value}", "Started: {f:commenced}", "End date: {f:ends_on}", "Notice period: {f:notice_period}", "Signed copy held: {f:signed_copy}", "Key terms: {f:key_terms}"], "This is a summary, not the signed contract.")),
  'send_siding_demurrage': E('Send: siding demurrage', 'Demurrage on wagon {f:wagon_number}',
     sendmail('demurrage at your siding', ["Siding: {f:siding}", "Wagon number: {f:wagon_number}", "Hours held: {f:hours_held}", "Charge: {f:charge}"], "This covers the time the wagon was held beyond the agreed free time.")),
  'pack_message': S('Train update', '{company}: your train, loco {vehicle}, is on route. ETA at the terminal {eta}.'),
 },
 'high_speed_rail': {
  'trade_faq': C('Answers to common questions', ["Is there a minimum spend? [your minimum spend].",
     "Can tickets be changed? Yes, under the terms of your corporate account.",
     "How do employees book? Online or through [your booking channels].",
     "Is there wifi on board? [your onboard services].",
     "Which routes do you run? [your routes]."]),
  'trade_welcome': E('Welcome, in your words', 'City to city, centre to centre, working the whole way',
     "Hello {name},\n\nWe look after companies whose people travel between cities often, with corporate fares, flexible changes and one monthly invoice.\n\nWhat you get with us:\n- Corporate fares: based on how much your team travels, under [your corporate programme].\n- Flexible tickets: changes and refunds under clear terms.\n- One monthly invoice: all travel billed to your company.\n- Travel reports: spend by team and route.\n\nReply any time with a question.\n\n{company}"),
  'send_booking_and_loyalty_data_consents': E('Send: booking and loyalty data consent', 'Your data consent record from {company}',
     sendmail('your booking and loyalty data consent', ["Passenger: {f:person}", "Consent type: {f:consent_type}", "Date received: {f:received_on}", "Consent status: {f:consent_status}", "Records covered: {f:records_covered}", "Logged by: {f:captured_by}", "Expires on: {f:expires_on}"], "You can change or withdraw this consent at any time by replying.")),
  'pack_message': S('Train update', '{company}: train {vehicle} is running. Expected arrival {eta}.'),
 },
 'urban_rail': {
  'trade_faq': C('Answers to common questions', ["Is there a cost to employers? [your employer fees].",
     "Which passes are covered? [your pass types].",
     "What happens if an employee leaves? Any remaining balance is handled under [your scheme terms].",
     "Are there tax benefits? Rules vary by country. Please check with your own adviser.",
     "Which lines are included? [your network]."]),
  'trade_welcome': E('Welcome, in your words', 'Help your team commute for less, without the car park fight',
     "Hello {name},\n\nWe run commuter pass schemes for employers. Staff get annual or monthly passes and pay through payroll, under [your scheme terms].\n\nWhat you get with us:\n- Passes paid through payroll: staff spread the cost.\n- Simple for HR: one online portal for applications.\n- A benefit staff use: a practical help with the daily commute.\n- Fewer cars on site: less pressure on parking.\n\nReply any time with a question.\n\n{company}"),
  'send_passenger_cctv_and_fare_data_requests': E('Send: CCTV and fare data request', 'Your CCTV and fare data request',
     sendmail('your CCTV and fare data request', ["Requester: {f:full_name}", "Consent type: {f:consent_type}", "Date signed: {f:signed_on}", "Consent status: {f:consent_status}", "Forms signed: {f:forms_signed}", "Method: {f:method}", "Renew by: {f:renew_by}"], "We will contact you when the request is complete.")),
  'pack_message': S('Service update', '{company}: train {vehicle} is running. Expected at your station at {eta}.'),
 },
 'metro_systems': {
  'trade_faq': C('Answers to common questions', ["How much does it cost? It depends on the sites, format and length of the campaign. Rates are in your proposal.",
     "How long do campaigns run? [your campaign periods].",
     "Are there rules on artwork? Yes, [your advertising policy] applies to every campaign.",
     "Can we rent a kiosk? Yes, subject to availability and [your lease terms].",
     "Which stations are available? [your stations]."]),
  'trade_welcome': E('Welcome, in your words', 'Put your brand in front of commuters every day',
     "Hello {name},\n\nWe work with brands, agencies and retailers who want to reach people on their daily commute, with advertising and retail space in [your stations].\n\nWhat you get with us:\n- Sites in busy stations: platforms, concourses and entrances across [your network].\n- Formats for every budget: posters, digital screens and station takeovers.\n- Retail units: kiosks and units on [your lease terms].\n- Audience information: footfall data we can share on request.\n\nReply any time with a question.\n\n{company}"),
  'send_passenger_cctv_and_card_data_requests': E('Send: CCTV and card data request', 'Your CCTV and card data request',
     sendmail('your CCTV and card data request', ["Requester: {f:subject_name}", "Record type: {f:record_type}", "Date signed: {f:signed_on}", "Consent status: {f:consent_status}", "People covered: {f:people_covered}", "Logged by: {f:captured_by}", "Review by: {f:review_by}"], "We will contact you when the request is complete.")),
  'pack_message': S('Install update', '{company}: install van {vehicle} is on route to the station, ETA {eta}.'),
 },
 'tram_systems': {
  'trade_faq': C('Answers to common questions', ["How many people can ride? [your tram capacity].",
     "Can we decorate the tram? Yes, within [your decoration rules].",
     "Can we eat and drink on board? That depends on [your onboard rules].",
     "What is the price? It depends on the route and time. We send you a price before you book.",
     "What if we need to cancel? [your cancellation terms]."]),
  'trade_welcome': E('Welcome, in your words', 'Your own tram for the day, through [your city]',
     "Hello {name},\n\nWe hire out whole trams for weddings, parties, company events and tours, with your own route and stops.\n\nWhat you get with us:\n- A tram to yourselves: your group only, decorated if you like.\n- Your route and stops: within [your network], at times that suit you.\n- Food and drink: catering arranged with [your partners].\n- Photo stops: time for photos at landmarks on the route.\n\nReply with your date and numbers and we will start planning.\n\n{company}"),
  'send_passenger_cctv_requests': E('Send: CCTV request', 'Your CCTV request from {company}',
     sendmail('your CCTV request', ["Requester: {f:person}", "Consent type: {f:consent_type}", "Date given: {f:given_on}", "Outcome: {f:outcome}", "People covered: {f:people_covered}", "Method: {f:method}", "Review by: {f:review_by}"], "We will contact you if we need anything else.")),
  'pack_message': S('Tram update', '{company}: your tram, number {vehicle}, is on route. ETA at the pick-up stop {eta}.'),
 },
 'railway_infrastructure': {
  'trade_faq': C('Answers to common questions', ["What works do you do? [your capabilities].",
     "Do you hold the required approvals? [your accreditations].",
     "Can you work nights and weekends? Yes, we plan work to suit your possessions.",
     "How do you price? Lump sum or rates, set out in the proposal.",
     "Which regions do you cover? [your service area]."]),
  'trade_welcome': E('Welcome, in your words', 'Rail works delivered inside your possession',
     "Hello {name},\n\nWe work for network owners, industrial siding owners and contractors, planning track, civils and maintenance around your possessions.\n\nWhat you get with us:\n- Possession planning: work sequenced to fit your possession windows.\n- Track and civils: [your capabilities], from track renewals to drainage.\n- Safety managed: work under [your safety accreditations].\n- Clear handback: inspections and records ready at handback.\n\nReply any time with a question.\n\n{company}"),
  'send_possession_planning': E('Send: possession plan', 'Possession {f:possession_number}: plan details',
     sendmail('the possession plan', ["Possession number: {f:possession_number}", "Section: {f:section}", "Start date: {f:start_date}", "Hours: {f:hours}", "Isolations required: {f:isolations_required}"], "Please confirm the isolations with your control team.")),
  'pack_message': S('Variation approval', '{company}: variation {ref} for {amount} needs your approval before we carry on with that part of the works. Reply to approve or ask.'),
 },
}

for t in V:
    code = G + t
    src = build_in(t)
    json.dump(src, open(os.path.join(ROOT, 'in', code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    rw = common(V[t]); rw.update(SPEC[t])
    out = []
    for r in src:
        n = copy.deepcopy(r); w = rw[r['key']]
        n['title'] = w['title']; n['body'] = w['body']
        out.append(n)
    json.dump(out, open(os.path.join(ROOT, 'out', code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
print('built')
