import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
P = 'environmental_22.waste_management.'

def E(title, subject, body): return (title, {'subject': subject, 'body': body})
def S(title, body): return (title, {'body': body})
def C(title, replies): return (title, {'replies': replies})

def send(title, subject, intro, fields, outro):
    return E(title, subject, "Hello {name},\n\n" + intro + "\n\n" + "\n".join(fields) + "\n\n" + outro + "\n\n{company}")

# ---------------------------------------------------------------- vocab per trade
V = {
 'industrial_waste_management': dict(
    svc='industrial waste collections', job='collection', jobs='collections', crew='driver',
    things='containers', check='a lift or container on it looks wrong, reply and we will check it against our transfer notes',
    docs='Your collection schedule and waste transfer notes are attached. Please keep the transfer notes on file for at least two years.',
    ref='your site name or a transfer note number', stop='we will stop further collections',
    plan='waste service plan', ready='Please have the container lids closed, labels on and the access clear.',
    pitch='{company} collects mixed, recyclable and general waste from factories and plants, with segregation set up at the line and one monthly report.',
    review='Other plant and facilities managers want to know if we lift on time and report clearly.',
    quote_tail='the containers, streams and lift schedule we suggest', quote_adj='We can change container sizes, streams or lift days to fit your production.',
    winback='If you have waste streams to clear again, mixed, recyclable or general, reply and we will review your site and send a quote.',
    newsend='As always, tell us if your production or waste volumes change.',
    done='your containers have been lifted', who_arr='to lift your containers', pack='{company}: collection at {site} is on {date}. Please leave the containers clear and easy to reach.'),
 'hazardous_waste_management': dict(
    svc='hazardous waste collections', job='collection', jobs='collections', crew='driver',
    things='drums and containers', check='a drum, container or waste code on it looks wrong, reply and we will check it against the consignment note',
    docs='Your collection schedule and copies of your consignment notes are attached. Please keep them on file for the period your local rules require.',
    ref='your site name or a consignment code', stop='we will stop further collections',
    plan='hazardous waste plan', ready='Please have the drums sealed and labelled, the safety data sheets to hand and the store open.',
    pitch='{company} collects hazardous waste from workshops, labs, factories and garages, with classification, containers and consignment notes handled for you.',
    review='Other workshops and labs want to know if we turn up when booked and get the paperwork right.',
    quote_tail='the waste streams, containers and paperwork it covers', quote_adj='We can change containers, streams or collection dates to fit what you store.',
    winback='If you have hazardous waste building up again, oils, solvents, chemicals or contaminated packaging, reply and we will send a quote with the paperwork handled.',
    newsend='As always, tell us if you start storing a new waste stream.',
    done='your hazardous waste has been collected', who_arr='to collect your hazardous waste', pack='{company}: hazardous waste collection at {site} is on {date}. Please have drums sealed, labelled and easy to reach.'),
 'medical_waste_management': dict(
    svc='clinical waste collections', job='collection', jobs='collections', crew='driver',
    things='bins and sharps containers', check='a bin, sharps container or collection on it looks wrong, reply and we will check it against the consignment note',
    docs='Your collection schedule and consignment notes are attached. Please keep them on file for inspections.',
    ref='your practice name or a consignment number', stop='we will stop further collections',
    plan='clinical waste plan', ready='Please have the bags tagged and sealed, sharps containers closed and the waste store open.',
    pitch='{company} collects sharps, clinical, pharmaceutical and offensive waste from clinics, practices, pharmacies and care homes on a fixed day, with containers supplied.',
    review='Other practice managers want to know if we collect on the right day and keep records that pass inspection.',
    quote_tail='the containers and collection frequency we suggest', quote_adj='We can change bin sizes, streams or how often we collect to fit how fast your practice fills them.',
    winback='If you need clinical waste collected again, sharps, clinical or pharmaceutical, reply and we will send a quote with a fixed collection day.',
    newsend='As always, tell us if your practice adds rooms, services or a new waste stream.',
    done='your clinical waste has been collected', who_arr='to collect your clinical waste', pack='{company}: clinical waste collection at {site} is on {date}. Please have sealed bags and closed sharps bins ready.'),
 'electronic_waste': dict(
    svc='IT and electronics collections', job='collection', jobs='collections', crew='driver',
    things='devices', check='a device count or certificate on it looks wrong, reply and we will check it against your intake batch',
    docs='Your collection details and waste transfer notes are attached. Data destruction certificates follow once each batch is processed.',
    ref='your company name or a batch number', stop='we will pause further collections and certificates',
    plan='IT recycling plan', ready='Please have the devices gathered in one place, with a rough count, and the access clear.',
    pitch='{company} collects old laptops, servers, phones and screens from offices and schools, wipes or destroys every drive and sends a certificate listing each serial.',
    review='Other IT managers want to know if we collect on time and send certificates they can rely on.',
    quote_tail='the collection, data destruction and certificates it covers', quote_adj='We can change the collection date, the destruction method or the items covered.',
    winback='If old devices are piling up again, reply and we will book a collection with data destruction and certificates.',
    newsend='As always, tell us when you have a device refresh coming up.',
    done='your devices have been collected', who_arr='to collect your devices', pack='{company}: IT collection at {site} is on {date}. Please have the devices gathered and easy to reach.'),
 'plastic_recycling': dict(
    svc='plastic collections', job='collection', jobs='collections', crew='driver',
    things='bales and bins', check='a weight, grade or price on it looks wrong, reply and we will check it against the weighbridge ticket',
    docs='Your collection schedule and recycling records are attached. Each load is weighed and you get the weight and destination.',
    ref='your site name or a load ticket number', stop='we will stop further collections',
    plan='plastic collection plan', ready='Please keep each polymer in its own bale or bin, free of other material, and the access clear.',
    pitch='{company} collects film, regrind and rigid plastics from moulders, packers and warehouses, priced by polymer and grade, with weights and destinations recorded.',
    review='Other moulders and warehouses want to know if we collect when we say and pay or price fairly by grade.',
    quote_tail='the price per tonne by polymer and the collection we suggest', quote_adj='We can change the grades covered, the bins or how often we collect.',
    winback='If you have plastic scrap building up again, film, regrind or rigid, reply with the polymer and rough tonnage and we will send an offer.',
    newsend='As always, tell us if your polymers or volumes change.',
    done='your plastic has been collected', who_arr='to collect your plastic', pack='{company}: plastic collection at {site} is on {date}. Please keep bales separated by grade and easy to reach.'),
 'metal_recycling': dict(
    svc='scrap metal collections', job='collection', jobs='collections', crew='driver',
    things='skips and cages', check='a weight, grade or price on it looks wrong, reply and we will check it against the weighbridge ticket',
    docs='Your collection details are attached. Every load is weighed and ticketed, and we need your ID on file before we can pay for scrap.',
    ref='your company name or a ticket number', stop='we will stop further collections',
    plan='scrap collection plan', ready='Please keep copper, brass, aluminium and steel apart where you can, and the access clear.',
    pitch='{company} collects scrap from workshops, builders and fabricators, with a price per tonne by grade agreed before we lift and a ticket for every load.',
    review='Other workshops and fabricators want to know if we weigh fairly and pay what we quoted.',
    quote_tail='the price per tonne by grade and the collection we suggest', quote_adj='We can change the grades, containers or collection day.',
    winback='If you have scrap to clear again, reply with what you have and we will send a price per tonne before anything is collected.',
    newsend='As always, tell us if you have a larger clear-out coming up.',
    done='your scrap has been collected and weighed', who_arr='to collect your scrap', pack='{company}: scrap collection at {site} is on {date}. Please keep the skip or cage clear and easy to reach.'),
 'paper_recycling': dict(
    svc='paper and cardboard collections', job='collection', jobs='collections', crew='driver',
    things='cages, bins and bales', check='a lift, bale or shredding visit on it looks wrong, reply and we will check it against our collection records',
    docs='Your collection schedule is attached. Shredding certificates come with each confidential collection; please keep them on file.',
    ref='your site name or a collection reference', stop='we will stop further collections',
    plan='paper collection plan', ready='Please keep cardboard flat and dry, confidential consoles locked and the access clear.',
    pitch='{company} collects cardboard and paper from shops, warehouses and offices, shreds confidential paper and sends a certificate every time.',
    review='Other shops and offices want to know if we collect on the right day and shred securely.',
    quote_tail='the bins, balers or shredding we suggest and how often we collect', quote_adj='We can change the bins, the baler option or how often we collect.',
    winback='If cardboard or confidential paper is building up again, reply and we will send a quote for collection or shredding.',
    newsend='As always, tell us if your deliveries or paper volumes change.',
    done='your paper and cardboard have been collected', who_arr='to collect your paper and cardboard', pack='{company}: paper and cardboard collection at {site} is on {date}. Please keep it dry and easy to reach.'),
 'organic_waste_processing': dict(
    svc='food and green waste collections', job='collection', jobs='collections', crew='driver',
    things='caddies and bins', check='a lift, load or contamination charge on it looks wrong, reply and we will check it against the delivery ticket',
    docs='Your collection schedule and a simple guide on what can go in the bins are attached. Please share the guide with your kitchen or site team.',
    ref='your site name or a ticket number', stop='we will stop further collections',
    plan='organics collection plan', ready='Please keep lids closed, no packaging or plastic in the bins, and the access clear.',
    pitch='{company} collects food and green waste from kitchens, food producers, growers and landscapers, priced separately so you pay less than general waste.',
    review='Other kitchens and growers want to know if we collect on time and explain what can go in the bins.',
    quote_tail='the bins and collection frequency we suggest', quote_adj='We can change the bins or how often we collect to match how fast your organics build up.',
    winback='If you need food or green waste collected again, reply and we will send a quote with a collection day that fits.',
    newsend='As always, tell us if your volumes change with the season.',
    done='your organic waste has been collected', who_arr='to collect your food and green waste', pack='{company}: organics collection at {site} is on {date}. Please keep lids closed and bins easy to reach.'),
 'waste_to_energy': dict(
    svc='waste deliveries', job='delivery slot', jobs='deliveries', crew='driver',
    things='loads', check='a tonnage, gate fee or rejected load on it looks wrong, reply and we will check it against the weighbridge tickets',
    docs='Your delivery slots and our waste acceptance criteria are attached. Please share the criteria with your drivers and yard staff.',
    ref='your account name or a weighbridge ticket number', stop='we will stop accepting further deliveries on your account',
    plan='supply agreement', ready='Please make sure the load meets our acceptance criteria and the paperwork travels with the driver.',
    pitch='{company} takes residual waste from carriers, councils and large producers at a known gate fee per tonne, with booked delivery slots and diversion records.',
    review='Other carriers and councils want to know if our slots run on time and our weighbridge is fair.',
    quote_tail='the gate fee per tonne by waste code and the acceptance criteria', quote_adj='We can change the tonnage, waste codes or delivery slots to fit your supply.',
    winback='If you have residual waste looking for an outlet again, reply with tonnages and waste codes and we will send a gate fee quote.',
    newsend='As always, tell us if your tonnages or waste codes change.',
    done='', who_arr='', pack=''),
}

FAQ = {
 'industrial_waste_management': ["Will this cost more? Not necessarily. Your quote shows your current costs next to what we propose.", "What about our current contracts? We plan the switch around your notice periods so there is no gap in collections.", "Can you take hazardous streams too? [Say whether included or handled by a partner.]", "How do we get reports? [Your reporting method and how often.]", "Which areas do you cover? [Your area served.]"],
 'hazardous_waste_management': ["How is it priced? By waste type, volume and containers. You get a quote before we collect.", "Do you take unknown chemicals? Yes, after sampling and analysis. Tell us about them when you ask for a quote.", "How fast can you collect? Usually [your lead time]. Ask us about urgent collections.", "Who keeps the records? We send you copies of every consignment note. Keep them for [your local retention period].", "Which areas do you cover? [Your area served.]"],
 'medical_waste_management': ["How is it priced? By bin type, size and how often we collect. You get a quote before you sign.", "Is there a contract length? [Your contract terms.]", "Do you collect pharmaceutical waste? [Say which streams you take.]", "What if we need an extra collection? Ask and we will arrange one, usually within [your lead time].", "Which areas do you cover? [Your area served.]"],
 'electronic_waste': ["Is collection free? [Your pricing, for example free above a set volume.]", "Can you destroy drives on site? [Say whether you offer on-site shredding.]", "What items do you take? [List the devices you accept.]", "How soon can you come? Usually within [your lead time].", "Which areas do you cover? [Your area served.]"],
 'plastic_recycling': ["Do you pay for plastic? Clean, single-grade material often has value. Mixed or dirty loads may carry a charge.", "What forms do you take? [Bales, regrind, lumps, film or rigid, as applicable.]", "Is there a minimum load? [Your minimum.]", "Can you give us recycling records? Yes, with the weight of each load and where it went.", "Which areas do you cover? [Your area served.]"],
 'metal_recycling': ["How is the price set? It follows market rates for each grade. We confirm the price before we collect.", "Is there a minimum amount? [Your minimum for a collection.]", "How do you pay? [Your payment method and timing, within local rules.]", "What ID do you need? [Your ID requirements under local law.]", "Which areas do you collect from? [Your area served.]"],
 'paper_recycling': ["What does it cost? It depends on volume and the service. You get a quote before we start.", "Do you shred on site? [Say whether you shred on site or at your plant.]", "Can you rent us a baler? [Your baler options.]", "How often do you collect? As often as you need, from [your options].", "Which areas do you cover? [Your area served.]"],
 'organic_waste_processing': ["What can go in the bins? [List the materials you accept.]", "How often do you collect? We match it to your volume, from [your frequency options].", "Can we buy compost back? [Your policy.]", "What if a load is contaminated? We will tell you and help fix the cause. [Your surcharge policy.]", "Which areas do you cover? [Your area served.]"],
 'waste_to_energy': ["What is the gate fee? It depends on waste type and volume. We quote per tonne.", "What waste do you accept? [List the waste codes you accept.]", "Do you offer contracts? Yes, spot loads and term agreements. [Your terms.]", "Can you arrange haulage? [Say whether you offer transport.]", "Where is the plant? [Your site location and catchment.]"],
}

WELCOME = {
 'industrial_waste_management': ("Cut your waste bill by sorting it at the source", "We work with factories and plants that pay several contractors for mixed waste. We walk your site, look at each stream and quote one service with segregation built in.\n\nWhat you get with us:\n- Streams separated at the line: bins and bays set up where the waste is made, labelled for your staff.\n- Value from recyclables: metals, cardboard and plastics sent to outlets that pay or cost less.\n- One invoice, one report: a monthly report by stream and by site.\n- Lifts that match production: collections that follow your shifts and volumes."),
 'hazardous_waste_management': ("Hazardous waste off your site, safely and on paper", "We work with workshops, labs, factories and garages that store hazardous waste. Tell us what you have and we will quote a collection with all the paperwork handled.\n\nWhat you get with us:\n- Classification done for you: we code your waste from the labels and safety data sheets.\n- Paperwork complete: consignment notes and returns prepared for every collection.\n- The right containers: approved drums, IBCs and packs for each stream.\n- Scheduled or one-off: regular collections or a single clear-out."),
 'medical_waste_management': ("Clinical waste collected on time, records that pass", "We work with clinics, dental and vet practices, pharmacies and care homes. Tell us what you produce and we will set a schedule and quote, with containers supplied.\n\nWhat you get with us:\n- Containers for each stream: sharps, clinical, pharmaceutical and offensive waste bins.\n- Collections on a fixed day: set to how fast your practice fills its bins.\n- Records for inspections: consignment notes and waste records kept and shared with you.\n- Help for your staff: simple segregation guides for each room."),
 'electronic_waste': ("Clear old IT kit without worrying about the data", "We work with offices, schools and IT teams that have old devices piling up. We collect them, wipe or destroy every drive and send you a certificate for each serial.\n\nWhat you get with us:\n- Data destroyed, with proof: drives wiped or shredded, with a certificate listing each serial.\n- Collection that fits your office: booked slots, and staff to carry kit from your floor.\n- Reuse before recycling: working kit refurbished where possible, with any value [shared or credited, per your policy].\n- Paperwork for compliance: waste transfer and recycling records for your files."),
 'plastic_recycling': ("Turn your plastic scrap into something we pay for", "We work with moulders, packers and warehouses that have film, regrind or rigid plastics. Tell us the polymer and form and we will send an offer per tonne or a collection price.\n\nWhat you get with us:\n- Priced by polymer and grade: separate offers for PE film, PP, PET and other grades.\n- Help keeping grades clean: bins and labels at the machine.\n- Traceable outlets: we tell you where your material goes.\n- Closed-loop options: ask about buying back regrind or recycled pellet [if offered]."),
 'metal_recycling': ("A fair, clear price for your scrap metal", "We work with workshops, builders, fabricators and factories that have scrap to clear. Tell us what you have and we will give you a price per tonne before anything is collected.\n\nWhat you get with us:\n- Prices before collection: a price per tonne by grade, agreed before we lift.\n- Weighed and ticketed: every load weighed on [your certified scales] with a printed ticket.\n- Paid for each grade: we sort copper, brass, aluminium and steel so you are not paid at mixed rates.\n- Containers on site: skips or cages left with regular customers."),
 'paper_recycling': ("Clear cardboard and paper for less than general waste", "We work with shops, warehouses and offices. We collect cardboard and paper, shred confidential papers and send you a certificate.\n\nWhat you get with us:\n- Cardboard out of your bins: cages, bins or baler collections that cost less than general waste.\n- Confidential paper shredded: locked consoles, with a certificate after each shred.\n- Rebates on clean bales: [your rebate policy] for clean, baled cardboard.\n- Collections that fit your deliveries: lifts timed around your stock deliveries."),
 'organic_waste_processing': ("Stop paying general waste rates for food waste", "We work with kitchens, food producers, growers and landscapers. Keep your organics separate and pay less than general waste, with collections matched to how fast it builds up.\n\nWhat you get with us:\n- Lower cost than general waste: organics priced on their own, so you pay less per lift.\n- Caddies and bins that suit kitchens: sealed containers for prep areas and back doors.\n- Clear contamination rules: simple guides so loads are accepted first time.\n- Compost or energy reporting: we tell you where your waste went and how much."),
 'waste_to_energy': ("Divert residual waste from landfill at a known fee", "We work with waste carriers, councils and large producers with residual waste. Tell us your tonnages and waste codes and we will quote a gate fee with clear acceptance criteria.\n\nWhat you get with us:\n- A clear gate fee: a price per tonne by waste code, agreed in writing.\n- Acceptance criteria upfront: you know what we accept before loads leave your site.\n- Booked delivery slots: regular slots so your trucks are not queuing.\n- Diversion records: reports of tonnes recovered for your own reporting."),
}

SEND = {
 'industrial_waste_management': {
  'send_customer_service_agreements': send('Send: waste service agreement', 'Your waste service agreement from {company}', 'Here is a summary of the waste service agreement we hold for your site:', ['Customer: {f:customer}', 'Service: {f:service}', 'Lifts per month: {f:lifts_per_month}', 'Annual value: {f:annual_value}', 'Duty of care annex signed: {f:duty_of_care_annex}', 'Renewal date: {f:renewal_date}'], 'If any of this does not match your copy, reply to this email and we will put it right.'),
  'send_duty_of_care_checks': send('Send: carrier licence check', 'Carrier licence check from {company}', 'As part of our duty of care, here is the carrier licence check we made:', ['Carrier: {f:carrier}', 'Licence number: {f:licence_number}', 'Licence expiry: {f:licence_expiry}', 'Vehicles checked: {f:vehicles_checked}'], 'Please keep this with your waste records. If anything is wrong, reply to this email.'),
  'send_site_permit_returns': send('Send: site permit tonnage return', 'Site permit tonnage return from {company}', 'Here is the tonnage return for our permitted site for this quarter:', ['Quarter: {f:quarter}', 'Tonnes received: {f:tonnes_received}', 'Tonnes removed: {f:tonnes_removed}', 'Submitted: {f:submitted}'], 'If the figures do not match your records, reply to this email and we will go through them.'),
  'send_skip_and_container_hires': send('Send: skip or container hire', 'Your skip and container hire from {company}', 'Here are the details of the skip or container on your site:', ['Container ID: {f:container_id}', 'Container type: {f:container_type}', 'Placed on: {f:placed_on}', 'Lifts this month: {f:lifts_this_month}'], 'If you need more lifts or a different container, reply to this email and we will arrange it.'),
  'send_transfer_notes': send('Send: waste transfer note', 'Your waste transfer note from {company}', 'Here is the waste transfer note for your latest collection:', ['Transfer note number: {f:transfer_note_number}', 'Carrier: {f:carrier}', 'Transfer date: {f:transfer_date}', 'Weight (t): {f:weight_t}'], 'Please keep this on file with your waste records. If anything is wrong, reply to this email.'),
  'send_waste_profiles': send('Send: waste stream profile', 'Your waste stream profile from {company}', 'Here is the profile we hold for one of your waste streams. We use it to route the waste to the right outlet:', ['Waste stream: {f:waste_stream}', 'EWC code: {f:ewc_code}', 'Physical form: {f:physical_form}', 'Annual volume (t): {f:annual_volume_t}'], 'If the stream or volume has changed, reply to this email so we can update it.'),
 },
 'hazardous_waste_management': {
  'send_consignment_notes': send('Send: consignment note', 'Your consignment note from {company}', 'Here is the consignment note for your hazardous waste collection:', ['Consignment code: {f:consignment_code}', 'UN number: {f:un_number}', 'Hazard class: {f:hazard_class}', 'Collected on: {f:collected_on}', 'Quantity (kg): {f:quantity_kg}'], 'Please keep this with your hazardous waste records. If anything is wrong, reply to this email and we will correct it.'),
  'send_producer_service_agreements': send('Send: producer service agreement', 'Your service agreement from {company}', 'Here is a summary of the service agreement we hold for your site:', ['Producer: {f:producer}', 'Waste streams covered: {f:streams}', 'Collections per year: {f:collections_per_year}', 'Emergency response (hours): {f:response_hours}', 'Annual value: {f:annual_value}', 'Renewal date: {f:renewal_date}'], 'If any of this does not match your copy, or you have a new waste stream, reply to this email.'),
  'send_treatment_certificates': send('Send: treatment certificate', 'Your treatment certificate from {company}', 'Your hazardous waste has been treated. Here is the certificate:', ['Certificate number: {f:certificate_number}', 'Method: {f:method}', 'Issued on: {f:issued_on}', 'Tonnes treated: {f:tonnes_treated}'], 'Please keep this with your records. If anything is wrong, reply to this email.'),
 },
 'medical_waste_management': {
  'send_clinical_waste_bags': send('Send: clinical waste bag record', 'Clinical waste bag record from {company}', 'Here is the record for a clinical waste bag we collected from you:', ['Bag tag: {f:bag_tag}', 'Bag category: {f:category}', 'Weight (kg): {f:weight_kg}', 'Seal intact: {f:seal_intact}'], 'If anything is wrong, reply to this email and we will check it with the driver.'),
  'send_healthcare_producer_contracts': send('Send: collection contract and service levels', 'Your collection contract from {company}', 'Here is a summary of the collection contract and service levels we hold for your practice:', ['Hospital, clinic or practice: {f:producer}', 'Type: {f:producer_type}', 'Collections per week: {f:collections_per_week}', 'Missed collection recovery (hours): {f:missed_collection_hours}', 'Annual value: {f:annual_value}', 'Renewal date: {f:renewal_date}'], 'If any of this does not match your copy, reply to this email and we will put it right.'),
  'send_sharps_container_pickups': send('Send: sharps container pickup', 'Sharps container pickup from {company}', 'Here are the details of the sharps containers we picked up:', ['Facility ward: {f:facility_ward}', 'Container size: {f:container_size}', 'Pickup date: {f:pickup_date}', 'Containers collected: {f:containers_collected}'], 'If the count or ward looks wrong, reply to this email and we will check it.'),
  'send_waste_transfer_notes': send('Send: clinical waste consignment note', 'Your consignment note from {company}', 'Here is the consignment note for your clinical waste collection:', ['Consignment number: {f:consignment_no}', 'EWC code: {f:ewc_code}', 'Receiving facility: {f:receiving_facility}', 'Kg collected: {f:kg_collected}'], 'Please keep this on file for inspections. If anything is wrong, reply to this email.'),
 },
 'electronic_waste': {
  'send_data_destruction_certificates': send('Send: data destruction certificate', 'Your data destruction certificate from {company}', 'The drives from your collection have been destroyed. Here is your certificate:', ['Certificate number: {f:certificate_no}', 'Method: {f:method}', 'Drives destroyed: {f:drives_destroyed}', 'Customer witnessed: {f:witnessed}'], 'Please keep this for your data protection records. If the drive count looks wrong, reply to this email.'),
  'send_intake_batches': send('Send: intake batch', 'Your devices have arrived at {company}', 'Your devices have arrived at our facility and been logged as one batch:', ['Batch number: {f:batch_number}', 'Batch category: {f:category}', 'Received on: {f:received_on}', 'Units received: {f:units_received}'], 'If the unit count does not match what you sent, reply to this email and we will recount.'),
  'send_itad_service_agreements': send('Send: IT disposal agreement', 'Your IT disposal agreement from {company}', 'Here is a summary of the IT asset disposal agreement and service levels we hold for you:', ['Customer: {f:customer}', 'Devices per year: {f:devices_per_year}', 'Certificate turnaround (days): {f:certificate_days}', 'Erasure standard: {f:erasure_standard}', 'Annual value: {f:annual_value}', 'Renewal date: {f:renewal_date}'], 'If any of this does not match your copy, reply to this email and we will put it right.'),
  'send_refurb_warranty_returns': send('Send: refurbished device return', 'Your device return with {company}', 'Here are the details of the refurbished device you returned under warranty:', ['Customer: {f:customer}', 'Device and serial: {f:device}', 'Fault: {f:fault}', 'Returned on: {f:returned}', 'Refund given: {f:refund}', 'Outcome: {f:outcome}'], 'If anything is wrong, reply to this email and we will look at it again.'),
  'send_weee_compliance_returns': send('Send: WEEE compliance return', 'WEEE compliance return from {company}', 'Here is the WEEE return for this quarter:', ['Quarter: {f:quarter}', 'Return category: {f:category}', 'Tonnes treated: {f:tonnes_treated}', 'Evidence issued: {f:evidence_issued}'], 'If the figures do not match your records, reply to this email and we will go through them.'),
 },
 'plastic_recycling': {
  'send_pellet_supply_agreements': send('Send: pellet supply agreement', 'Your pellet supply agreement from {company}', 'Here is a summary of the recycled pellet supply agreement and spec we hold for you:', ['Converter or brand owner: {f:customer}', 'Polymer: {f:polymer}', 'Tonnes per month: {f:tonnes_per_month}', 'Agreed spec (MFI, IV, colour): {f:spec}', 'Contract value: {f:contract_value}', 'Renewal date: {f:renewal_date}'], 'If the spec or tonnage does not match your copy, reply to this email and we will put it right.'),
  'send_rejected_pellet_loads': send('Send: pellet lot rejection', 'Your rejected pellet lot with {company}', 'We have logged the pellet lot you rejected:', ['Customer: {f:customer}', 'Pellet lot: {f:lot}', 'Reason: {f:reason}', 'Returned on: {f:returned}', 'Tonnes rejected: {f:tonnes}', 'Credit note value: {f:credit}'], 'We are checking the lot against our test records. If any of this is wrong, reply to this email.'),
 },
 'metal_recycling': {
  'send_mill_supply_contracts': send('Send: mill or foundry supply contract', 'Your supply contract from {company}', 'Here is a summary of the scrap supply contract we hold with you:', ['Mill, foundry or trader: {f:buyer}', 'Grade: {f:grade}', 'Contracted tonnes: {f:tonnes}', 'Price basis: {f:price_basis}', 'Delivery by: {f:delivery_by}'], 'If any of this does not match your copy, reply to this email and we will put it right.'),
  'send_outbound_loads': send('Send: outbound load', 'Your load from {company} is on its way', 'A load of scrap has left our yard for you:', ['Load number: {f:load_number}', 'Grade: {f:grade}', 'Dispatched on: {f:dispatched_on}', 'Weight (t): {f:weight_t}'], 'If the weight or grade on arrival does not match, reply to this email.'),
  'send_scrap_purchases': send('Send: scrap ticket', 'Your scrap ticket from {company}', 'Thank you for bringing your scrap to us. Here is your ticket:', ['Ticket number: {f:ticket_number}', 'Grade: {f:grade}', 'Net weight (kg): {f:net_weight_kg}', 'Price per kg: {f:price_per_kg}', 'ID checked: {f:id_checked}'], 'If the weight or grade looks wrong, reply to this email and we will check it.'),
  'send_seller_id_verification': send('Send: seller ID record', 'Your seller ID record at {company}', 'The law requires us to keep ID on file for everyone we buy scrap from. Here is what we hold for you:', ['Seller name: {f:seller_name}', 'ID type: {f:id_type}', 'Transactions: {f:transactions}', 'Cashless payment: {f:cash_free}'], 'If any of this is wrong or your ID has changed, reply to this email.'),
 },
 'paper_recycling': {
  'send_mill_load_rejections': send('Send: mill load rejection', 'Load rejection logged by {company}', 'We have logged the load the mill rejected:', ['Mill: {f:mill}', 'Load reference: {f:load_ref}', 'Reason: {f:reason}', 'Rejected on: {f:rejected}', 'Tonnes rejected: {f:tonnes}', 'Claim value: {f:claim}'], 'We are checking the load against our bale records. If any of this is wrong, reply to this email.'),
  'send_mill_offtake_contracts': send('Send: mill offtake contract', 'Your offtake contract from {company}', 'Here is a summary of the paper offtake contract we hold with you:', ['Mill: {f:mill}', 'EN 643 grade: {f:grade}', 'Tonnes per month: {f:tonnes_per_month}', 'Contract value: {f:contract_value}', 'Quality claims clause: {f:quality_claims_clause}', 'Renewal date: {f:renewal_date}'], 'If any of this does not match your copy, reply to this email and we will put it right.'),
  'send_mill_shipments': send('Send: mill shipment', 'Your shipment from {company} is on its way', 'A shipment of baled paper has left our site for your mill:', ['Shipment number: {f:shipment_number}', 'Mill: {f:mill}', 'Ship date: {f:ship_date}', 'Tonnes shipped: {f:tonnes_shipped}'], 'If the tonnage on arrival does not match, reply to this email.'),
 },
 'organic_waste_processing': {
  'send_abp_compliance': send('Send: animal by-product record', 'Animal by-product record from {company}', 'Here is the animal by-product record for your delivery:', ['Supplier: {f:supplier}', 'ABP category: {f:category}', 'Commercial document ref: {f:commercial_doc}', 'Tonnes: {f:tonnes}'], 'Please keep this with your records. If anything is wrong, reply to this email.'),
  'send_feedstock_deliveries': send('Send: feedstock delivery ticket', 'Your delivery ticket from {company}', 'Here is the ticket for the organic waste we took in from you:', ['Ticket number: {f:ticket_number}', 'Delivery type: {f:type}', 'Tonnes received: {f:tonnes_received}', 'Contamination noted: {f:contamination_noted}'], 'If contamination was noted, we will talk to you about the cause. If anything is wrong, reply to this email.'),
  'send_gate_fee_contracts': send('Send: gate fee contract', 'Your gate fee contract from {company}', 'Here is a summary of the feedstock gate fee contract we hold with you:', ['Council or food producer: {f:supplier}', 'Feedstock: {f:feedstock}', 'Tonnes per year: {f:tonnes_per_year}', 'Gate fee per tonne: {f:gate_fee}', 'Contract value: {f:contract_value}', 'Renewal date: {f:renewal_date}'], 'If any of this does not match your copy, reply to this email and we will put it right.'),
 },
 'waste_to_energy': {
  'send_waste_acceptance': send('Send: waste acceptance check', 'Waste acceptance check from {company}', 'Here is the result of the acceptance check on your load at our tipping hall:', ['Vehicle: {f:vehicle_reg}', 'Rejected items: {f:rejected_items}', 'Tonnes: {f:tonnes}', 'Load inspected: {f:inspected}'], 'If items were rejected, please check the acceptance criteria with your drivers. If anything is wrong, reply to this email.'),
  'send_waste_supply_contracts': send('Send: waste supply contract', 'Your waste supply contract from {company}', 'Here is a summary of the waste supply contract we hold with you:', ['Council or merchant: {f:supplier}', 'Guaranteed minimum tonnes: {f:tonnes_per_year}', 'Gate fee per tonne: {f:gate_fee}', 'Put or pay clause: {f:put_or_pay}', 'Contract value: {f:contract_value}', 'Expiry date: {f:expiry_date}'], 'If any of this does not match your copy, reply to this email and we will put it right.'),
 },
}


def generic(t, v):
    W = t == 'waste_to_energy'
    job, jobs, svc = v['job'], v['jobs'], v['svc']
    g = {}
    g[('accounting','email','invoice_sent')] = E('Invoice for your ' + jobs, 'Invoice {invoice_no} from {company}', "Hello {name},\n\nHere is invoice {invoice_no} for {total}, covering your " + svc + ". It is due on {due_date}.\n\nYou can pay online with the link below. If " + v['check'] + ".\n\nThank you,\n{company}")
    g[('accounting','email','receipt')] = E('Payment received', 'Payment received, thank you', "Hello {name},\n\nThank you. We received {amount} on {date} against invoice {invoice_no}. Your balance with us is now {balance}.\n\nYour " + jobs + " carry on as normal.\n\n{company}")
    g[('accounting','email','reminder_1')] = E('Friendly payment reminder', 'Reminder: invoice {invoice_no} is due', "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} for your " + svc + " is due on {due_date}. If you have already paid, thank you, and please ignore this.\n\n{company}")
    g[('accounting','email','reminder_2')] = E('Invoice overdue', 'Invoice {invoice_no} is now overdue', "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today, or reply if there is a problem with the invoice so we can sort it out.\n\n{company}")
    g[('accounting','email','reminder_final')] = E('Final notice', 'Final notice: invoice {invoice_no}', "Hello {name},\n\nWe still have not received payment for invoice {invoice_no} ({total}). If it is not paid within 7 days, " + v['stop'] + " and may pass the debt to a collection agency.\n\nPlease reply now if there is a problem.\n\n{company}")
    g[('accounting','sms','pack_message')] = S('Unusual tonnage alert', "{company}: deliveries on your account this month are {pct}% above your usual level. Reply if that is expected or if we should check the tickets.")
    who = 'the weighbridge team' if W else 'the driver'
    g[('chat','canned','common')] = C('Quick replies', ["Thanks, I am checking this with " + who + " now.", "Could you send " + v['ref'] + " so I can find it?", "Sorry about that. Here is what we will do: ...", "Good to hear it is sorted. Tell us if you need anything else for your " + jobs + "."])
    g[('chat','canned','trade_faq')] = C('Answers to common questions', FAQ[t])
    g[('chat','sms','auto_reply')] = S('Out-of-hours reply', "{company}: thanks for your message. The office is closed now and we will reply when we open at {open_time}.")
    g[('contracts','email','renewal_due')] = E('Agreement renewal coming up', 'Your agreement renews on {renewal_date}', "Hello {name},\n\nYour agreement with {company} for " + svc + " renews on {renewal_date}. If you want to change anything before then, reply to this email.\n\n{company}")
    g[('crm','email','birthday')] = E('Birthday greeting', 'Happy birthday from {company}', "Hello {name},\n\nHappy birthday from everyone at {company}. We hope you have a good day.\n\n{company}")
    g[('crm','email','review_ask')] = E('Ask for a review', 'How are we doing?', "Hello {name},\n\nCould you take a minute to leave a short review of {company}? " + v['review'] + " It helps a business like ours a lot.\n\nThank you,\n{company}")
    tw = WELCOME[t]
    g[('crm','email','trade_welcome')] = E('Welcome, in your words', tw[0], "Hello {name},\n\n" + tw[1] + "\n\nReply any time if you have a question.\n\n{company}")
    g[('crm','email','welcome')] = E('Welcome new ' + ('supplier' if W else 'customer'), 'Welcome to {company}', "Hello {name},\n\nWelcome to {company}. " + v['docs'] + "\n\nReply if you have any questions.\n\n{company}")
    g[('crm','email','thank_you')] = E('Thank you after a ' + ('delivery' if W else 'collection'), 'Thank you from {company}', "Hello {name},\n\nThank you for choosing {company} for your " + svc + ". If anything was not right, reply any time and we will sort it.\n\n{company}")
    g[('crm','email','win_back')] = E('Win back a former ' + ('supplier' if W else 'customer'), ('Residual waste looking for an outlet?' if W else 'Need us to collect again?'), "Hello {name},\n\nIt has been a while since we last worked together. " + v['winback'] + "\n\n{company}")
    g[('crm','sms','thank_you_sms')] = S('Thank-you text', "{company}: thanks for choosing us for your " + jobs + ", {name}. Reply here if you need anything.")
    g[('discovery','email','first_touch')] = E('First touch to a lead', ('Residual waste outlet for {lead_company}' if W else 'Waste collections for {lead_company}'), "Hello {name},\n\nI noticed {reason}. " + v['pitch'] + " Would a short call this week be useful?\n\n{company}")
    g[('discovery','email','follow_up')] = E('Lead follow-up', 'Following up on your ' + ('residual waste' if W else svc), "Hello {name},\n\nJust following up on my last note about your " + ('residual waste' if W else svc) + ". If now is not the right time, reply and I will check back later.\n\n{company}")
    if not W:
        g[('field','sms','arrived')] = S('Driver arrived', "{company}: {technician} has arrived " + v['who_arr'] + ".")
        g[('field','sms','done')] = S('Collection done, rate us', "{company}: " + v['done'] + ". Thank you, {name}. How did we do? {link}")
        g[('field','sms','on_way')] = S('Driver on the way', "{company}: {technician} is on the way " + v['who_arr'] + " and should arrive around {eta}.")
        g[('field','sms','pack_message')] = S('Collection day', v['pack'])
        g[('field','sms','missed')] = S('Missed collection', "{company}: we could not collect today because {reason}. We will come back on {date}.")
    else:
        g[('field','sms','missed')] = S('Delivery not accepted', "{company}: we could not accept your delivery today because {reason}. We can take it on {date}.")
    g[('marketing','email','newsletter')] = E('Monthly newsletter', 'News from {company} this month', "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\n" + v['newsend'] + "\n\n{company}")
    g[('marketing','email','offer')] = E('Seasonal offer', '{offer_title} at {company}', "Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}. Reply to this email to add it to your " + jobs + ".\n\n{company}")
    g[('marketing','sms','offer_sms')] = S('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.")
    g[('revenue','email','quote_follow')] = E('Quote follow-up', 'Any questions about your quote?', "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. " + v['quote_adj'] + "\n\n{company}")
    g[('revenue','email','quote_sent')] = E('Quote sent', 'Your quote from {company}', "Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached, with " + v['quote_tail'] + ". It is valid until {valid_until}.\n\nReply or click accept to go ahead" + (" and we will book your delivery slots." if W else " and we will book your first collection.") + "\n\n{company}")
    if W:
        g[('scheduler','email','confirmed')] = E('Delivery slot booked', 'Your delivery slot is booked for {date}', "Hello {name},\n\nYour delivery slot is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.\n\n" + v['ready'] + "\n\n{company}")
        g[('scheduler','email','no_show')] = E('Missed delivery slot', 'Your delivery did not arrive today', "Hello {name},\n\nWe had a delivery slot booked for you at {time} today, but no vehicle arrived. Would you like to book another slot?\n\n{company}")
        g[('scheduler','email','reminder')] = E('Delivery slot reminder email', 'Reminder: {service} on {date}', "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}. " + v['ready'] + "\n\nIf you need to change or cancel, reply to this email.\n\n{company}")
        g[('scheduler','sms','reminder_24h')] = S('Reminder 24 hours before', "{company}: your delivery slot is tomorrow at {time}. Reply C to confirm or R to rearrange.")
        g[('scheduler','sms','reminder_2h')] = S('Reminder 2 hours before', "{company}: your delivery slot is at {time} today. Please have paperwork with the driver.")
    else:
        g[('scheduler','email','confirmed')] = E('Collection booked', 'Your collection is booked for {date}', "Hello {name},\n\nYour collection is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.\n\n" + v['ready'] + "\n\n{company}")
        g[('scheduler','email','no_show')] = E('Could not collect', 'We could not collect today', "Hello {name},\n\nOur driver called for your booked collection at {time} today but could not collect. Would you like to book another time?\n\n{company}")
        g[('scheduler','email','reminder')] = E('Collection reminder email', 'Reminder: {service} on {date}', "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}. " + v['ready'] + "\n\nIf you need to change or cancel, reply to this email.\n\n{company}")
        g[('scheduler','sms','reminder_24h')] = S('Reminder 24 hours before', "{company}: your collection is tomorrow at {time}. Reply C to confirm or R to rearrange.")
        g[('scheduler','sms','reminder_2h')] = S('Reminder 2 hours before', "{company}: our driver will be with you at {time} today. Please have the " + v['things'] + " ready.")
    g[('scheduler','email','recall')] = E('Time to book again', 'Time to book your next {service}', "Dear {name},\n\nIt is time to book your next {service}. Pick a day that suits you here: {link}\n\n{company}")
    plan = v['plan']
    g[('subscriptions','email','cancel')] = E('Plan cancelled', 'Your ' + plan + ' has been cancelled', "Hello {name},\n\nYour {plan} " + plan + " ends on {end_date}." + ("" if W else " We will arrange to pick up our " + v['things'] + " after that if any are on site.") + " We are sorry to see you go; reply to tell us why if you have a moment.\n\n{company}")
    g[('subscriptions','email','failed')] = E('Payment failed', 'We could not take your payment', "Hello {name},\n\nYour payment for your {plan} " + plan + " did not go through. Please update your card here so your " + jobs + " carry on: {link}\n\n{company}")
    g[('subscriptions','email','plan_change')] = E('Plan changed', 'Your {company} plan has changed', "Hi {name},\n\nYour " + plan + " with {company} is now {plan} at {amount}.\n\nThank you for staying with us.\n\n{company}")
    g[('subscriptions','email','renewal')] = E('Renewal notice', 'Your plan renews on {renewal_date}', "Hello {name},\n\nYour {plan} " + plan + " renews on {renewal_date} for {amount}. You do not need to do anything; your " + jobs + " carry on as normal.\n\n{company}")
    g[('subscriptions','email','trial_ending')] = E('Trial ending', 'Your trial ends on {end_date}', "Hi {name},\n\nYour trial of the {plan} " + plan + " with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep your " + jobs + ".\n\nIf you would rather not continue, you can cancel before then.\n\n{company}")
    return g


def build(t):
    code = P + t
    src = json.load(open(os.path.join(ROOT, 'in', code + '.json'), encoding='utf-8'))
    g = generic(t, V[t])
    out = []
    for r in src:
        k = (r['module_key'], r['kind'], r['key'])
        if r['key'].startswith('send_'):
            title, body = SEND[t][r['key']]
        else:
            title, body = g[k]
        out.append({'module_key': k[0], 'kind': k[1], 'key': k[2], 'title': title, 'body': body})
    json.dump(out, open(os.path.join(ROOT, 'out', code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(code, len(out))

for t in (sys.argv[1:] or V.keys()):
    build(t)
