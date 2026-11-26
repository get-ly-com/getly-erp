import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '..', '..'))
G = 'transportation_8.road_transportation.'

def build_inputs():
    base = json.load(open(os.path.join(ROOT, 'in', G + 'local_delivery.json'), encoding='utf-8'))
    bm = {r['key']: r for r in base}
    diff = json.load(open(os.path.join(HERE, 'diff.json'), encoding='utf-8'))
    for c, d in diff.items():
        dm = {r['key']: r for r in d['diff']}
        rows = [dm.get(k) or bm[k] for k in d['keys']]
        p = os.path.join(ROOT, 'in', G + c + '.json')
        json.dump(rows, open(p, 'w', encoding='utf-8'), ensure_ascii=False, separators=(',', ':'))

V = {}

V['local_delivery'] = dict(
 cust='customer', job='delivery', jobs='deliveries', ref='delivery number', drv='driver',
 intro='a local delivery firm running vans across [your area] for shops, merchants and wholesalers',
 faq=["How much is a local delivery? It is priced by distance and size, from [your price list].",
      "How quickly can you collect? Usually within [your collection window] of booking.",
      "Do you take bulky items? Yes, within [your size limits]. Tell us the size and weight when you book.",
      "Do you deliver at weekends? Our hours are [your hours].",
      "How do I pay? On a monthly account or per job, whichever suits you."],
 tw_subj='Deliveries across town today, without buying a van',
 tw_body="Thanks for setting up with us. We run local deliveries for shops, builders' merchants, florists and wholesalers in [your area], booked ahead or on the day.\n\nHow it works:\n- Our drivers know [your area] well.\n- Book by [your cut-off] for a same-day run.\n- Our vans take bulky loads, from building supplies to furniture.\n- You get one invoice a month for every drop.\n\nReply with your first collection and we will get it booked in.",
 pack=('Delivery attempted', "{company}: we called with your delivery today but no one was in. Pick a new day here: {link}"),
 welcome="Thanks for opening an account with {company}. Book a collection through your account or just reply to this email. Every drop comes with a tracking link and proof of delivery.",
 arrived="{company}: {technician} is outside with your delivery now.",
 on_way="{company}: your delivery is about {eta} away. Your driver today is {technician}.",
 done="{company}: your delivery is done. Thanks, {name}. How did we do? {link}",
 send={
  'send_customer_delivery_contracts': ('Send: delivery contract summary', 'Your delivery contract with {company}', 'Here is a summary of the delivery contract we hold for you:'),
  'send_drop_confirmations': ('Send: proof of delivery', 'Proof of delivery from {company}', 'Your delivery has been dropped. Here is the proof of delivery:'),
 })

def haul(**kw):
    d = dict(cust='shipper', job='load', jobs='loads', ref='trip number', drv='driver')
    d.update(kw); return d

V['long_distance_trucking'] = haul(
 intro='a long-distance trucking firm hauling full and part loads between cities',
 faq=["Which lanes do you run? We run [your lanes].",
      "How long will transit take? It depends on the distance and driving-hour rules. Your quote states the transit time.",
      "Is my freight insured? Yes, under [your cargo insurance terms].",
      "Do you take hazardous goods? Only where [your licences] allow. Tell us the class when you ask for a quote.",
      "Can I book regular loads? Yes. We agree contract rates for regular lanes."],
 tw_subj='Your freight across the country, tracked all the way',
 tw_body="Thanks for booking with us. We haul loads between cities and regions, with rates by lane and team drivers on the longer runs.\n\nHow it works:\n- Your loads go on [your fleet details], with our own drivers.\n- You get an update at each stage of the trip.\n- Rest stops are planned in, so transit times follow driving-hour rules.\n- You get clear lane rates for regular and one-off loads.\n\nReply with your next load and we will quote it.",
 pack=('Trip update', "{company}: truck {vehicle} is on route with your load. ETA {eta}."),
 welcome="Thanks for choosing {company}. Book a load through your account or by replying here. Every load gets a tracking link and a signed proof of delivery.",
 arrived="{company}: {technician} has arrived at the dock for your load.",
 on_way="{company}: your load is about {eta} away. Driver: {technician}.",
 done="{company}: your load has been delivered and signed for. Thanks, {name}. How did we do? {link}",
 send={
  'send_cargo_claims': ('Send: cargo claim update', 'Your cargo claim with {company}', 'Here is where your cargo claim stands:'),
  'send_lane_contracts_and_broker_agreements': ('Send: lane contract summary', 'Your lane agreement with {company}', 'Here is a summary of the lane contract or broker agreement we hold for you:'),
 })

V['refrigerated_transport'] = haul(
 intro='a refrigerated haulier moving chilled and frozen loads in reefer trucks',
 faq=["Which temperatures can you hold? We run at [your temperature ranges].",
      "Do you carry pharma? Yes, where [your licences] allow.",
      "What if the temperature goes out of range? Our team is alerted and follows the procedure we agreed with you.",
      "Which areas do you cover? We cover [your service area].",
      "Do you take part loads? Yes, if your product needs the same temperature as the rest of the load."],
 tw_subj='Chilled and frozen loads at the right temperature',
 tw_body="Thanks for booking with us. We move chilled and frozen goods for food producers, wholesalers and pharma distributors, with temperatures logged from loading to delivery.\n\nHow it works:\n- Trucks are pre-cooled before we load.\n- You get the temperature log after every delivery.\n- Chilled and frozen can go in one load where the trailer allows.\n- Our drivers are trained in [your handling standards].\n\nReply with your next load and the temperature it needs.",
 pack=('Trip update', "{company}: reefer {vehicle} is on route with your load. ETA {eta}."),
 welcome="Thanks for choosing {company}. Book a load through your account or by replying here. Every load gets a tracking link, a temperature log and proof of delivery.",
 arrived="{company}: {technician} has arrived with the reefer for your load.",
 on_way="{company}: your chilled load is about {eta} away. Driver: {technician}.",
 done="{company}: your load has been delivered with its temperature log. Thanks, {name}. How did we do? {link}",
 send={
  'send_atp_certificates': ('Send: ATP certificate details', 'ATP certificate details from {company}', 'Here are the ATP certificate details for the trailer carrying your goods:'),
  'send_cold_load_manifests': ('Send: cold load manifest', 'Your cold load manifest from {company}', 'Here is the manifest for your chilled load, with the temperatures at loading:'),
 })

V['heavy_haulage'] = haul(cust='client', job='move', jobs='moves',
 intro='a heavy haulage firm moving abnormal loads, plant and machinery',
 faq=["How long do permits take? It depends on the authorities and the route. We give you a timeline in the quote.",
      "What sizes can you move? Our capacity is [your capacity].",
      "Is my load insured? Yes, under [your insurance terms].",
      "Do you supply cranes? We can arrange the lift with our lifting partners.",
      "Which areas do you cover? We cover [your service area]."],
 tw_subj='Your abnormal load moved safely, permits sorted',
 tw_body="Thanks for working with us. We move abnormal loads for plant hire, construction, energy and machinery firms, with the route survey, permits, escorts and lift planned together.\n\nHow it works:\n- We survey the route first: bridges, bends and weight limits.\n- We apply for the permits and book the escort vehicles.\n- Your load goes on [your trailer types] suited to its weight and length.\n- Cranes and loading are planned with [your lifting partners].\n\nReply with the load dimensions and we will start planning.",
 pack=('Move update', "{company}: {vehicle} is on route with your load and escort. ETA {eta}."),
 welcome="Thanks for choosing {company}. Send us the load size, weight and both addresses by reply or through your account, and we will plan the route and permits.",
 arrived="{company}: {technician} and the trailer have arrived on site for your move.",
 on_way="{company}: your load is about {eta} away. Driver: {technician}.",
 done="{company}: your load is delivered and offloaded. Thanks, {name}. How did we do? {link}",
 send={
  'send_abnormal_load_contracts': ('Send: abnormal load contract summary', 'Your abnormal load contract with {company}', 'Here is a summary of the abnormal load contract we hold for you:'),
  'send_damage_claims': ('Send: damage claim update', 'Your damage claim with {company}', 'Here is where your damage claim stands:'),
  'send_oversize_permits': ('Send: oversize permit details', 'Your oversize permit from {company}', 'Here are the permit details for your move:'),
  'send_route_surveys': ('Send: route survey results', 'Your route survey from {company}', 'We have surveyed the route for your move. Here is what we found:'),
 })

V['tanker_transport'] = haul(
 intro='a tanker haulier moving bulk liquids and powders',
 faq=["Which products do you carry? We carry [your product classes].",
      "Do you hold hazardous goods licences? Yes: [your licences].",
      "How is cleaning handled? Tanks are washed between loads and you get the wash certificate.",
      "Which areas do you cover? We cover [your service area].",
      "Is the cargo insured? Yes, under [your insurance terms]."],
 tw_subj='Your bulk loads in the right tank, on time',
 tw_body="Thanks for booking with us. We move bulk liquids and powders for fuel distributors, chemical makers and food producers, in tankers matched to your product.\n\nHow it works:\n- Your product goes in [your tanker types] suited to fuel, chemicals or food.\n- Every load comes with its wash certificate.\n- Our drivers are trained for [your product classes].\n- Regular flows can run on a fixed schedule.\n\nReply with your product and volumes and we will plan the first load.",
 pack=('Trip update', "{company}: tanker {vehicle} is on route with your product. ETA {eta}."),
 welcome="Thanks for choosing {company}. Book a load through your account or by replying here. Every load comes with its bill of lading, seal numbers and wash certificate.",
 arrived="{company}: {technician} has arrived with the tanker for your load.",
 on_way="{company}: your tanker is about {eta} away. Driver: {technician}.",
 done="{company}: your product has been discharged. Thanks, {name}. How did we do? {link}",
 send={
  'send_bulk_haulage_contracts': ('Send: bulk haulage contract summary', 'Your bulk haulage contract with {company}', 'Here is a summary of the bulk haulage contract we hold for you:'),
  'send_delivery_claims': ('Send: short delivery or contamination claim', 'Your delivery claim with {company}', 'Here is where your short delivery or contamination claim stands:'),
  'send_tanker_loadings': ('Send: tanker loading record', 'Your tanker loading record from {company}', 'Your product is loaded and sealed. Here is the loading record:'),
 })

V['passenger_buses'] = dict(cust='group organiser', job='trip', jobs='trips', ref='booking number', drv='driver',
 intro='a coach and bus operator running group hire, tours and staff shuttles',
 faq=["How many seats do you have? Our vehicles are [your vehicle sizes].",
      "Can we stop on the way? Yes. Plan your stops with us when you book.",
      "What is included in the price? The driver, fuel and tolls unless the quote says otherwise. Any extras are listed.",
      "Do your coaches have seat belts and wheelchair access? [your vehicle features].",
      "What if we need to cancel? Our cancellation terms are [your cancellation terms]."],
 tw_subj='Your whole group there together, on time',
 tw_body="Thanks for booking with us. We run coach hire for schools, clubs, companies and event organisers, from day trips and tours to staff shuttles.\n\nHow it works:\n- We send a vehicle sized to your group, from a minibus to a full coach.\n- Driver hours are planned into the itinerary.\n- Your quote lists the driver, fuel, tolls and any waiting time.\n- Regular shuttles can run on a contract for workplaces and schools.\n\nReply with your date, pick-up point and group size and we will quote.",
 pack=None,
 welcome="Thanks for choosing {company}. Book your trip by replying here with the date, pick-up point, destination and group size. We will confirm the vehicle and driver before the day.",
 arrived="{company}: your coach is at the pick-up point. Driver: {technician}.",
 on_way="{company}: your coach is about {eta} away. Driver: {technician}.",
 done="{company}: thanks for travelling with us, {name}. How was the trip? {link}",
 send={
  'send_fare_refunds': ('Send: fare refund', 'Your fare refund from {company}', 'Your fare refund has been processed. Here are the details:'),
  'send_passenger_cctv_and_data_requests': ('Send: CCTV and data request', 'Your CCTV or data request with {company}', 'Here is where your request for CCTV footage or passenger data stands:'),
  'send_tendered_route_contracts': ('Send: tendered route contract summary', 'Your route contract with {company}', 'Here is a summary of the tendered route contract we hold with you:'),
 })

V['taxis'] = dict(cust='passenger', job='ride', jobs='rides', ref='booking reference', drv='driver',
 intro='a local taxi firm running pre-booked rides, airport runs and account work',
 faq=["How much is a ride? It is metered or a fixed price, under [your fare rules].",
      "Do you do airport runs? Yes, at fixed prices for [your airport routes].",
      "Are your drivers licensed? Yes, by [your licensing authority].",
      "Do you have wheelchair accessible cars? [your accessible vehicles].",
      "Can I pay by card? Yes, by card or on account."],
 tw_subj='A taxi when you need it, booked and billed simply',
 tw_body="Thanks for opening an account with us. We drive for businesses, hotels, care homes and regulars in [your area].\n\nHow it works:\n- Book ahead for airport runs, appointments and early starts.\n- Our drivers are licensed for [your area].\n- Airport runs have set prices for [your airport routes].\n- Every ride goes on one monthly invoice.\n\nReply with your first booking and we will confirm it.",
 pack=None,
 welcome="Thanks for choosing {company}. Book a ride by replying here or through your account with the pick-up address, time and number of passengers.",
 arrived="{company}: your taxi is outside. Driver: {technician}.",
 on_way="{company}: your taxi is about {eta} away. Driver: {technician}.",
 done="{company}: thanks for riding with us, {name}. How was your ride? {link}",
 send={
  'send_passenger_data_and_in_car_cctv_notices': ('Send: passenger data and in-car CCTV notice', 'Your data and CCTV notice from {company}', 'Here is the record we hold of your consent for passenger data and in-car CCTV:'),
  'send_taxi_bookings': ('Send: taxi booking', 'Your taxi booking with {company}', 'Your taxi is booked. Here are the details:'),
 })

V['ride_hailing'] = dict(cust='rider', job='ride', jobs='rides', ref='trip number', drv='driver',
 intro='a ride service with business accounts for staff and guest rides',
 faq=["Is there a fee for a business account? [your account fees].",
      "Where do you operate? We cover [your service area].",
      "Can we limit who rides and when? Yes. Set limits by time, area and budget for each team.",
      "How do we pay? By monthly invoice or a company card.",
      "Are your drivers vetted? Yes, under [your driver checks]."],
 tw_subj='Staff and guest rides on one bill, your rules',
 tw_body="Thanks for setting up a business account. Your team can book rides for late shifts, client visits and guests, all billed centrally.\n\nHow it works:\n- Every ride goes on one monthly invoice.\n- You set the times, areas and limits for each team.\n- You can send a ride to a client or visitor.\n- Reports show spend by team and person.\n\nReply if you want help adding your team.",
 pack=None,
 welcome="Thanks for choosing {company}. Your account is ready. Book a ride in the app or by replying here, and every trip will show on your monthly statement.",
 arrived="{company}: your driver {technician} has arrived at the pick-up point.",
 on_way="{company}: your ride is about {eta} away. Driver: {technician}.",
 done="{company}: you have arrived. Thanks, {name}. Rate your ride: {link}",
 send={
  'send_trip_earnings': ('Send: weekly trip earnings', 'Your weekly earnings from {company}', 'Here is your earnings summary for the week:'),
 })

V['school_transport'] = dict(cust='parent', job='school run', jobs='school runs', ref='fee invoice number', drv='driver',
 intro='a school transport firm running daily school runs and trips',
 faq=["How are your drivers checked? Under [your driver checks].",
      "Is there an escort on board? [your escort policy].",
      "What if my child misses the bus? We follow the procedure agreed with the school.",
      "Do the vehicles have seat belts? [your vehicle features].",
      "What does it cost? It is charged per term or per trip. We send the price with your child's travel plan."],
 tw_subj='Children to school and home again, safely',
 tw_body="Thanks for choosing us. We run daily school runs and trips for schools, parent groups and councils.\n\nHow it works:\n- Every driver is vetted under [your driver checks].\n- Pick-up points are agreed with you and the school.\n- We message parents if a bus is running late.\n- We also cover sports fixtures and day trips.\n\nReply with your child's school and home stop and we will set up their place.",
 pack=('Term travel plan', "{company}: {student}’s school transport plan for {term} is on the parent portal."),
 welcome="Thanks for choosing {company}. Your child's place on the school run is being set up. Reply here with any changes to pick-up points or contacts.",
 on_way="{company}: the school bus is about {eta} away from your stop. Driver: {technician}.",
 send={
  'send_parent_consents_and_pupil_data': ('Send: parent consent record', 'Your consent record with {company}', 'Here is the consent and pupil data record we hold for your child:'),
 })

V['last_mile_delivery'] = dict(cust='retailer', job='delivery', jobs='deliveries', ref='tracking number', drv='courier',
 intro='a last-mile delivery firm taking parcels and bulky goods to homes',
 faq=["Which areas do you cover? We deliver across [your delivery area].",
      "Do you deliver bulky items? Yes, with two-person crews.",
      "Can customers choose a slot? Yes, from [your delivery slots].",
      "What happens if nobody is home? We follow your instruction: re-deliver, leave in a safe place or return.",
      "How is pricing set? Per drop, by parcel size and service."],
 tw_subj='Your customers get their order in the slot they booked',
 tw_body="Thanks for setting up with us. We deliver to homes for retailers and brands, from small parcels to furniture.\n\nHow it works:\n- Your customers pick a delivery slot that suits them.\n- They get a message with the courier's arrival time.\n- Bulky items go with a two-person crew, placed in the room they choose.\n- Every drop has a photo and signature as proof of delivery.\n\nReply with your expected volumes and we will plan your first collection.",
 pack=('Delivery attempted', "{company}: we tried to deliver your parcel today but could not leave it. Choose a new day here: {link}"),
 welcome="Thanks for choosing {company}. Book collections through your account or by reply. Every parcel gets a tracking number and proof of delivery.",
 arrived="{company}: {technician} is at your door with your parcel.",
 on_way="{company}: your parcel is about {eta} away. Courier: {technician}.",
 done="{company}: your parcel has been delivered. Thanks, {name}. How did we do? {link}",
 send={
  'send_cash_on_delivery_collections': ('Send: cash on delivery summary', 'Cash on delivery summary from {company}', 'Here is the cash on delivery summary for the day:'),
  'send_courier_stop_scans': ('Send: parcel scan history', 'Parcel scan update from {company}', 'Here is the latest scan for your parcel:'),
  'send_lost_and_damaged_parcels': ('Send: lost or damaged parcel claim', 'Your parcel claim with {company}', 'Here is where your lost or damaged parcel claim stands:'),
  'send_pickup_point_drop_offs': ('Send: pickup point drop-off', 'Parcels dropped at your pickup point', 'We have dropped parcels at your pickup point. Here are the details:'),
  'send_recipient_data_and_safe_place_consents': ('Send: safe place consent record', 'Your safe place consent with {company}', 'Here is the safe place and data consent we hold for you:'),
 })


def rows_for(c, src):
    v = V[c]
    cust, job, jobs, ref = v['cust'], v['job'], v['jobs'], v['ref']
    J = job[0].upper() + job[1:]
    out = {}
    E = lambda t, s, b: (t, {'subject': s, 'body': b})
    S = lambda t, b: (t, {'body': b})
    out['invoice_sent'] = E('Invoice sent', 'Invoice {invoice_no} from {company}',
        "Hello {name},\n\nHere is invoice {invoice_no} for %s, totalling {total} and due on {due_date}. You can pay online with the link below.\n\nThanks for your work with us.\n\n{company}" % ('your recent ' + jobs))
    out['receipt'] = E('Payment receipt', 'Payment received for invoice {invoice_no}',
        "Hello {name},\n\nThank you. We received {amount} on {date} against invoice {invoice_no}. Your balance with us is now {balance}.\n\n{company}")
    out['reminder_1'] = E('Payment reminder (friendly)', 'Invoice {invoice_no} is due on {due_date}',
        "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you, and please ignore this.\n\n{company}")
    out['reminder_2'] = E('Payment reminder (overdue)', 'Invoice {invoice_no} is now overdue',
        "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today, or reply if something on the invoice looks wrong and we will check it.\n\n{company}")
    out['reminder_final'] = E('Final notice', 'Final notice: invoice {invoice_no}',
        "Hello {name},\n\nWe still have not received payment for invoice {invoice_no} ({total}). If it is not paid within 7 days we will pause further %s on your account and may pass the debt to collection.\n\nIf there is a problem, reply today so we can sort it out.\n\n{company}" % jobs)
    out['common'] = ('Saved replies', {'replies': [
        "Thanks, I am checking that now.",
        "Could you send me your %s so I can look it up?" % ref,
        "Sorry about that. Here is what we will do: ...",
        "Glad that is sorted. Is there anything else I can help with?"]})
    out['trade_faq'] = ('Answers to common questions', {'replies': v['faq']})
    out['auto_reply'] = S('Out-of-hours reply', "{company}: thanks for your message. The office is closed now. We will reply when we open at {open_time}.")
    out['renewal_due'] = E('Agreement renewal coming up', 'Your agreement renews on {renewal_date}',
        "Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. If you want to change anything before then, such as volumes, routes or contacts, just reply to this email.\n\n{company}")
    out['birthday'] = E('Birthday greeting', 'Happy birthday from {company}',
        "Hello {name},\n\nEveryone at {company}, from the office to the drivers, wishes you a happy birthday.\n\n{company}")
    out['review_ask'] = E('Ask for a review', 'How did we do on your %s?' % job,
        "Hello {name},\n\nWould you take a minute to say how your %s with {company} went? A short review helps other %ss decide who to trust, and it helps a small firm like ours a lot.\n\nThank you.\n\n{company}" % (job, cust))
    out['thank_you'] = E('Thank you after %s' % J, 'Thank you from {company}',
        "Hello {name},\n\nThank you for your %s with us. We hope it all went to plan. If anything was not right, reply and tell us.\n\n{company}" % job)
    out['trade_welcome'] = E('Welcome, in your words', v['tw_subj'], "Hello {name},\n\n" + v['tw_body'] + "\n\n{company}")
    out['welcome'] = E('Welcome new %s' % (cust[0].upper() + cust[1:]), 'Welcome to {company}', "Hello {name},\n\n" + v['welcome'])
    out['win_back'] = E('Win back a lapsed %s' % (cust[0].upper() + cust[1:]), 'It has been a while, {name}',
        "Hello {name},\n\nIt has been a while since your last %s with {company}. If anything put you off, we would like to hear it. If you have %s coming up, reply and we will get them booked in.\n\n{company}" % (job, jobs))
    out['thank_you_sms'] = S('Thank-you text', "{company}: thanks for your %s, {name}. Reply here if you need anything." % job)
    out['first_touch'] = E('First touch to a lead', 'A quick idea for {lead_company}',
        "Hello {name},\n\nI noticed {reason}. We are %s, and we help firms like yours with this. Would a short call this week be useful?\n\n{company}" % v['intro'])
    out['follow_up'] = E('Lead follow-up', 'Following up',
        "Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.\n\n{company}")
    if 'arrived' in v: out['arrived'] = S('Driver arrived', v['arrived'])
    if 'done' in v: out['done'] = S('%s done, rate us' % J, v['done'])
    out['on_way'] = S('Driver on the way', v['on_way'])
    if v.get('pack'):
        out['pack_message'] = S(v['pack'][0], v['pack'][1])
    else:
        out['pack_message'] = S('Running late' if c != 'passenger_buses' else 'Trip update', None)
    out['newsletter'] = E('Monthly newsletter', 'News from {company} this month',
        "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nIf any of it affects your %s, reply and we will talk it through.\n\n{company}" % jobs)
    out['offer'] = E('Seasonal offer', '{offer_title} at {company}',
        "Hello {name},\n\n{offer_text}\n\nThe offer ends {end_date}. Reply to this email to book.\n\n{company}")
    out['offer_sms'] = S('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.")
    out['quote_follow'] = E('Quote follow-up', 'Any questions about quote {quote_no}?',
        "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. If the dates, route or details have changed, tell me and I will update it.\n\n{company}")
    out['quote_sent'] = E('Quote sent', 'Your quote {quote_no} from {company}',
        "Hello {name},\n\nThanks for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. To go ahead, reply or click accept and we will book it in.\n\n{company}")
    out['confirmed'] = E('Booking confirmed', 'Your %s is booked for {date}' % job,
        "Hello {name},\n\nYour %s is booked for {date} at {time}. Add it to your calendar with the link below. If you need to change it, use the same link.\n\n{company}" % job)
    out['no_show'] = E('Missed booking', 'We missed you today',
        "Hello {name},\n\nWe had your %s booked for {time} today but could not complete it. Reply and we will find another time that works.\n\n{company}" % job)
    out['recall'] = E('Time to book again', 'Time to book your next {service}',
        "Dear {name},\n\nIt is time to book your next {service} with us. Pick a date that suits you here: {link}\n\n{company}")
    out['reminder'] = E('Booking reminder email', 'Reminder: {service} on {date}',
        "Dear {name},\n\nThis is a reminder of your {service} with us on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}")
    out['reminder_24h'] = S('Reminder 24 hours before', "{company}: your %s is booked for tomorrow at {time}. Reply C to confirm or R to rearrange." % job)
    out['reminder_2h'] = S('Reminder 2 hours before', "{company}: a reminder that your %s is today at {time}." % job)

    # per-trade fixes for rows without a pack message or special vocab
    if c == 'passenger_buses':
        out['pack_message'] = S('Trip update', None)
    rows = []
    for r in src:
        k = r['key']
        if k.startswith('send_'):
            t, subj, intro = v['send'][k]
            lines = [l for l in r['body']['body'].split('\n') if '{f:' in l]
            body = "Hello {name},\n\n" + intro + "\n\n" + "\n".join(lines) + "\n\nIf anything here is wrong, reply to this email and we will correct it.\n\n{company}"
            rows.append(dict(module_key=r['module_key'], kind=r['kind'], key=k, title=t, body={'subject': subj, 'body': body}))
            continue
        t, b = out[k]
        if k == 'pack_message' and b['body'] is None:
            # keep source placeholders: write from source text per trade
            b = {'body': PACK_FALLBACK[c]}
            t = PACK_TITLE[c]
        rows.append(dict(module_key=r['module_key'], kind=r['kind'], key=k, title=t, body=b))
    return rows

PACK_FALLBACK = {
 'passenger_buses': "{company}: there is a change to your coach trip. See the latest pick-up details here: {link}",
 'taxis': "{company}: your driver could not find you at the pick-up point. Rebook your taxi here: {link}",
 'ride_hailing': "{company}: your driver could not find you at the pick-up point. Book a new ride here: {link}",
}
PACK_TITLE = {'passenger_buses': 'Trip change', 'taxis': 'Missed pick-up', 'ride_hailing': 'Missed pick-up'}

if __name__ == '__main__':
    build_inputs()
    for c in sys.argv[1:]:
        src = json.load(open(os.path.join(ROOT, 'in', G + c + '.json'), encoding='utf-8'))
        rows = rows_for(c, src)
        json.dump(rows, open(os.path.join(ROOT, 'out', G + c + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
        print(c, len(rows))
