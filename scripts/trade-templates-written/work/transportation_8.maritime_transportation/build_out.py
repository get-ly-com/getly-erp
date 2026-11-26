"""Write out/<code>.json for the maritime group. Text written per trade; shared shape only."""
import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, '..', '..')
G = 'transportation_8.maritime_transportation.'

def send(title, subject, intro, lines, close):
    return {'title': title, 'subject': subject,
            'body': "Hello {name},\n\n" + intro + "\n\n" + "\n".join(lines) + "\n\n" + close + "\n\n{company}"}

P = {}

P['container_shipping'] = dict(
 cust='shipper', job='booking', jobs='bookings', ref='booking',
 inv="for freight and charges on your container bookings",
 fin="we will hold release of further bookings and may pass the debt to collection",
 work="further bookings",
 review="how your boxes moved with {company}: space, rates, notices and how we handled any changes",
 thanks="Thank you for shipping your containers with us. If anything about the booking, the sailing or the release did not go as planned, reply and tell us.",
 welcome="Thank you for choosing {company}. Send booking requests through your account or by reply. Every booking gets a confirmation, a tracking link and a release note at destination.",
 winback="It has been a while since your last booking with us. Our services and sailings have changed since then. Reply with your next lane and we will send space and an all-in rate.",
 ty_sms="{company}: thanks for shipping with us, {name}. Reply here if anything on your booking needs sorting.",
 renew="Your service contract with {company} renews on {renewal_date}. If your volumes, lanes or equipment needs have changed, reply before then and we will review the terms.",
 news="Here is this month's update from {company}: {news}.\n\nReply with any lanes you want space on.",
 quote="Thank you for the enquiry. Rate quote {quote_no} for {total} is attached, valid until {valid_until}. It shows freight, surcharges and free time by port. Reply or click accept to book.",
 quotef="Did rate quote {quote_no} work for you? If the lane, equipment or volume has changed, reply and I will re-quote.",
 first="I noticed {reason}. {company} moves full containers on [your services] with confirmed space and all-in rates. Would a short call this week help?",
 svc_conf=("Your {f} is booked", "Your {f} is booked for {date} at {time}. Use the link below to add it to your calendar or change it."),
 trip_noun='cargo cut-off',
 noshow="We had you booked for {time} today and did not see your box at the terminal. Reply and we will find the next sailing with space.",
 recall="It is time to book your next {service}. Pick a sailing that suits you here: {link}",
 rem="A reminder of your {service} on {date} at {time}.\n\nIf the cargo will not be ready, reply now so we can roll the booking before cut-off.",
 r24="{company}: your cargo cut-off is tomorrow at {time}. Reply C to confirm or R to roll the booking.",
 r2h="{company}: cut-off at {time} today. Gate in your box before then.",
 arrived="{company}: {technician} has arrived at the terminal to inspect your container.",
 done="{company}: your container is discharged and released. Thank you, {name}. How did we do? {link}",
 on_way="{company}: your container is about {eta} away. Haulier: {technician}.",
 pack=("Haulage update", "{company}: truck {vehicle} has your container on route, ETA {eta}."),
 auto="Thanks for your message to {company}. Our bookings desk is closed now and will reply when we open at {open_time}.",
 offer_sms="{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.",
 common=["Thanks, I am checking the booking now.","Could you send your booking number so I can check?","Sorry about this. Here is what we will do with your box: ...","Glad that is sorted. Anything else on this shipment?"],
 faq=["Which ports do you call? [your port rotation].","Do you take reefers and special equipment? [your equipment types]. Tell us the cargo and we will confirm.","How much free time do I get? It is stated in each quote, port by port.","Can I get a contract rate? Yes, for regular volume over [your contract period].","Can you carry dangerous goods? It depends on the class and the vessel. Send the DG details before booking."],
 sends={
  'send_cargo_damage_claims': send("Send: cargo damage claim","Your cargo damage claim with {company}","Here is where your cargo damage claim stands:",["BL number: {f:bl_number}","Cause: {f:cause}","Claim date: {f:claim_date}","Claim amount: {f:claim_amount}","Settled: {f:settled}"],"If any of this does not match your records, reply and we will check it."),
  'send_container_bookings': send("Send: container booking","Your container booking with {company}","Here are the details of your container booking:",["Booking number: {f:booking_number}","Port of loading: {f:port_of_loading}","Port of discharge: {f:port_of_discharge}","Container type: {f:container_type}","TEU: {f:teu}"],"Please check them against your shipping instructions. Reply if anything needs changing before cut-off."),
  'send_container_demurrage': send("Send: container demurrage","Demurrage on your container from {company}","Here is how demurrage was worked out on your container:",["Container number: {f:container_number}","Returned on: {f:returned_on}","Free days: {f:free_days}","Days used: {f:days_used}","Demurrage charged: {f:demurrage_charged}"],"If your dates are different, reply with the gate-in record and we will look again."),
  'send_service_contracts_and_slot_agreements': send("Send: service contract or slot agreement","Your service contract with {company}","Here is a summary of your service contract or slot agreement:",["Shipper or carrier: {f:counterparty}","Contract: {f:contract}","Total value: {f:total_value}","Commenced: {f:commenced}","End date: {f:ends_on}","Break notice: {f:break_notice}","Signed copy held: {f:signed_copy}","Service levels: {f:service_levels}"],"Reply if any of this differs from your signed copy."),
  'send_vgm_declarations': send("Send: VGM declaration","Your VGM declaration with {company}","Here is the verified gross mass we hold for your container:",["Container number: {f:container_number}","Method: {f:method}","Declared on: {f:declared_on}","Gross mass (kg): {f:gross_mass_kg}","Shipper signed: {f:shipper_signed}"],"A box cannot be loaded without a correct VGM. Reply straight away if any figure is wrong."),
 },
 tw=("Your boxes on the sailing you booked","For importers, exporters and forwarders moving full containers. Clear rates, confirmed space, and early word if a sailing changes.",["Confirmed space: Allocation for regular shippers on [your services].","All-in rates: Freight and surcharges shown together.","Free time up front: Demurrage and detention terms are in the quote.","Early notice: You hear about roll-overs and delays from us first."]),
)

P['bulk_shipping'] = dict(
 cust='charterer', job='voyage', jobs='voyages', ref='voyage',
 inv="for freight on your voyage",
 fin="we will have to stop further fixtures with you and may pass the debt to collection",
 work="further fixtures",
 review="how your voyage went with {company}: the vessel, the updates and how laytime was handled",
 thanks="Thank you for fixing your cargo with us. If anything at loading, on passage or at discharge fell short, reply and tell us.",
 welcome="Thank you for choosing {company}. Send cargo enquiries through your account or by reply with cargo, quantity, ports and laycan. Every voyage gets position updates and a laytime statement.",
 winback="It has been a while since your last voyage with us. If you have a cargo coming up, send the ports and laycan and we will come back with a vessel and terms.",
 ty_sms="{company}: thanks for the voyage, {name}. Reply here if anything on laytime or freight needs sorting.",
 renew="Your contract of affreightment with {company} renews on {renewal_date}. If your cargo volumes or ports are changing, reply before then and we will review the terms.",
 news="Here is this month's update from {company}: {news}.\n\nReply with any cargoes you want us to look at.",
 quote="Thank you for the enquiry. Freight offer {quote_no} for {total} is attached, valid until {valid_until}. It sets out freight, laytime and demurrage terms. Reply or click accept to fix.",
 quotef="Did freight offer {quote_no} work for you? If the cargo, ports or laycan have moved, reply and I will rework it.",
 first="I noticed {reason}. {company} carries dry bulk on [your trading areas] with clear main terms. Would a short call this week help?",
 svc_conf=("Your {f} is booked", "Your {f} is booked for {date} at {time}. Use the link below to add it to your calendar or change it."),
 trip_noun='loading',
 noshow="We had the vessel ready for {time} today and the cargo was not at the berth. Reply so we can agree new timings and how laytime runs.",
 recall="It is time to plan your next {service}. Pick a laycan that suits you here: {link}",
 rem="A reminder of your {service} on {date} at {time}.\n\nIf the cargo or berth is not ready, reply now so we can update the vessel.",
 r24="{company}: loading starts tomorrow at {time}. Reply C to confirm cargo is ready or R to rearrange.",
 r2h="{company}: vessel due alongside at {time} today.",
 arrived="{company}: {technician} has boarded to survey for your cargo.",
 done="{company}: discharge is complete. Thank you, {name}. How did we do? {link}",
 on_way="{company}: the vessel is about {eta} from the load port. Agent: {technician}.",
 pack=("Voyage update", "{company}: vessel {vehicle} is on passage, ETA {eta}."),
 auto="Thanks for your message to {company}. Our chartering desk is closed now and will reply when we open at {open_time}.",
 offer_sms="{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.",
 common=["Thanks, I am checking the voyage now.","Could you send your voyage number so I can check?","Sorry about this. Here is what we will do: ...","Glad that is sorted. Anything else on this voyage?"],
 faq=["Which cargoes do you carry? [your cargoes].","What vessel sizes do you have? [your fleet or vessel sizes].","How is demurrage handled? Rate and laytime are agreed in the charter party before fixing.","Can you lift regular cargoes? Yes, under a contract of affreightment.","Where do you trade? [your trading areas]."],
 sends={
  'send_laytime_statements': send("Send: laytime statement","Laytime statement from {company}","Here is the laytime statement for your voyage:",["Charter party reference: {f:charter_party_reference}","Laytime allowed (hours): {f:laytime_allowed_hours}","Laytime used (hours): {f:laytime_used_hours}","Demurrage: {f:demurrage}","Despatch: {f:despatch}"],"If your statement of facts shows different times, reply with it and we will recheck."),
  'send_off_hire_claims': send("Send: off-hire claim","Off-hire claim from {company}","Here are the details of the off-hire period:",["Voyage reference: {f:voyage_ref}","Reason: {f:reason}","Start date: {f:start_date}","Off-hire hours: {f:off_hire_hours}","Agreed: {f:agreed}"],"Reply if you see the period differently and we will go through the logs together."),
  'send_voyage_charters': send("Send: voyage charter","Your voyage charter with {company}","Here are the main terms of your voyage charter:",["Charter party reference: {f:charter_party_reference}","Cargo: {f:cargo}","Laycan start: {f:laycan_start}","Tonnes: {f:tonnes}","Freight rate: {f:freight_rate}"],"Please check them against the fixture recap and reply if anything differs."),
 },
 tw=("Your cargo lifted in your laycan","For traders, miners, mills and producers shipping dry bulk. Tell us the cargo and ports and we come back with a vessel and terms.",["Vessels matched to your ports: Size, draft and gear checked against the load and discharge ports.","Clear main terms: Freight, laytime, demurrage and payment set out plainly.","Voyage updates: Positions and ETAs from loading to discharge.","Contracts of affreightment: Regular cargoes covered under [your COA terms]."]),
)

P['oil_tankers'] = dict(
 cust='charterer', job='voyage', jobs='voyages', ref='voyage',
 inv="for freight on your tanker voyage",
 fin="we will have to stop further fixtures with you and may pass the debt to collection",
 work="further fixtures",
 review="how your voyage went with {company}: vetting, the vessel, the updates and the demurrage claim",
 thanks="Thank you for fixing your cargo with us. If anything at the load terminal, on passage or at discharge fell short, reply and tell us.",
 welcome="Thank you for choosing {company}. Send enquiries through your account or by reply with grade, quantity, terminals and laycan. Every voyage gets position updates and a clear laytime calculation.",
 winback="It has been a while since your last voyage with us. If you have a cargo coming up, send the grade, terminals and laycan and we will offer a vetted vessel.",
 ty_sms="{company}: thanks for the voyage, {name}. Reply here if anything on freight or demurrage needs sorting.",
 renew="Your time charter or contract with {company} renews on {renewal_date}. If your requirements are changing, reply before then and we will review the terms.",
 news="Here is this month's update from {company}: {news}.\n\nReply with any cargoes you want us to look at.",
 quote="Thank you for the enquiry. Freight offer {quote_no} for {total} is attached, valid until {valid_until}. It sets out freight, laytime, demurrage and heating terms. Reply or click accept to fix.",
 quotef="Did freight offer {quote_no} work for you? If the grade, terminals or laycan have moved, reply and I will rework it.",
 first="I noticed {reason}. {company} carries crude and products on [your trading areas] with vetting checked before fixing. Would a short call this week help?",
 svc_conf=("Your {f} is booked", "Your {f} is booked for {date} at {time}. Use the link below to add it to your calendar or change it."),
 trip_noun='loading',
 noshow="We had the tanker ready to load at {time} today and the terminal was not ready for us. Reply so we can agree new timings and how laytime runs.",
 recall="It is time to plan your next {service}. Pick a laycan that suits you here: {link}",
 rem="A reminder of your {service} on {date} at {time}.\n\nIf the cargo or terminal slot changes, reply now so we can update the vessel.",
 r24="{company}: loading starts tomorrow at {time}. Reply C to confirm the terminal slot or R to rearrange.",
 r2h="{company}: tanker due alongside at {time} today.",
 arrived="{company}: {technician} has boarded to inspect for your cargo.",
 done="{company}: discharge is complete. Thank you, {name}. How did we do? {link}",
 on_way="{company}: the tanker is about {eta} from the terminal. Agent: {technician}.",
 pack=("Voyage update", "{company}: tanker {vehicle} is on passage, ETA {eta}."),
 auto="Thanks for your message to {company}. Our chartering desk is closed now and will reply when we open at {open_time}.",
 offer_sms="{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.",
 common=["Thanks, I am checking the voyage now.","Could you send your voyage number so I can check?","Sorry about this. Here is what we will do: ...","Glad that is sorted. Anything else on this voyage?"],
 faq=["Which grades do you carry? [your cargo grades].","Where do you trade? [your trading areas].","How is demurrage charged? At the rate and laytime agreed before fixing.","Do you offer time charters? Yes, when a vessel is available.","Is my enquiry kept confidential? Yes."],
 sends={
  'send_charter_parties': send("Send: charter party","Your charter party with {company}","Here is a summary of your charter party:",["Charterer: {f:party}","Agreement type: {f:agreement_type}","Total value: {f:total_value}","Commenced: {f:commenced}","Renewal date: {f:renewal_date}","Termination notice: {f:termination_notice}","Signed copy held: {f:signed_copy}","Service levels: {f:service_levels}"],"Reply if any of this differs from your signed copy."),
 },
 tw=("The right tanker on your laycan","For traders, refiners and distributors shipping crude or clean products. Vessels vetted, terms clear, voyages followed closely.",["Vetting checked first: Vessel approvals reviewed against your terminals before fixing.","Clean and dirty tonnage: [your vessel types] for crude and products.","Clear terms: Freight, laytime, demurrage and heating stated plainly.","Voyage tracking: Positions and ETAs shared until discharge."]),
)

P['lng_carriers'] = dict(
 cust='charterer', job='cargo', jobs='cargoes', ref='cargo',
 inv="for hire and costs on your LNG voyage",
 fin="we will have to stop further voyages with you and may pass the debt to collection",
 work="further voyages",
 review="how your LNG voyage went with {company}: terminal fit, boil-off reporting and the operator's updates",
 thanks="Thank you for moving your cargo with us. If anything at loading, on passage or at discharge fell short, reply and tell us.",
 welcome="Thank you for choosing {company}. Send voyage or charter enquiries through your account or by reply with terminals, dates and volume. Every voyage has a named operator and a custody transfer record.",
 winback="It has been a while since your last cargo with us. If you have volume to move, send the terminals and window and we will look at vessel options.",
 ty_sms="{company}: thanks for the voyage, {name}. Reply here if anything on hire or measurement needs sorting.",
 renew="Your charter with {company} renews on {renewal_date}. If your portfolio or delivery plan is changing, reply before then and we will review the terms.",
 news="Here is this month's update from {company}: {news}.\n\nReply with any cargoes you want us to look at.",
 quote="Thank you for the enquiry. Indicative terms {quote_no} for {total} are attached, valid until {valid_until}. They cover hire, boil-off, cool-down and positioning. Reply or click accept to proceed.",
 quotef="Did indicative terms {quote_no} work for you? If the terminals, dates or duration have changed, reply and I will rework them.",
 first="I noticed {reason}. {company} offers LNG carrier capacity for spot voyages and time charters. Would a short call this week help?",
 svc_conf=("Your {f} is booked", "Your {f} is booked for {date} at {time}. Use the link below to add it to your calendar or change it."),
 trip_noun='loading window',
 noshow="We had the vessel ready at {time} today and the terminal was not ready to load. Reply so we can agree a new window.",
 recall="It is time to plan your next {service}. Pick a window that suits you here: {link}",
 rem="A reminder of your {service} on {date} at {time}.\n\nIf the terminal slot changes, reply now so we can update the vessel.",
 r24="{company}: your loading window opens tomorrow at {time}. Reply C to confirm or R to rearrange.",
 r2h="{company}: vessel due at the terminal at {time} today.",
 arrived="{company}: {technician} has boarded to witness custody transfer for your cargo.",
 done="{company}: discharge is complete and measured. Thank you, {name}. How did we do? {link}",
 on_way="{company}: the vessel is about {eta} from the terminal. Agent: {technician}.",
 pack=("Voyage update", "{company}: LNG carrier {vehicle} is on passage, ETA {eta}."),
 auto="Thanks for your message to {company}. Our commercial team is offline now and will reply when we open at {open_time}.",
 offer_sms="{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.",
 common=["Thanks, I am checking with the operator now.","Could you send your cargo number so I can check?","Sorry about this. Here is what we will do: ...","Glad that is sorted. Anything else on this cargo?"],
 faq=["What vessels do you have? [your fleet details].","Do you do short-term voyages? Yes, when a vessel is available.","Who handles terminal approvals? We work with you and the terminal on compatibility and vetting.","How are terms set? By duration, vessel and market. We send indicative terms first.","Is my enquiry kept confidential? Yes."],
 sends={
  'send_charter_and_spa_contracts': send("Send: charter or SPA contract","Your charter contract with {company}","Here is a summary of your charter or SPA contract:",["Counterparty: {f:counterparty}","Agreement type: {f:agreement_type}","Contract value: {f:contract_value}","Start date: {f:starts_on}","End date: {f:ends_on}","Termination notice: {f:termination_notice}","Legal reviewed: {f:legal_reviewed}","SLA terms: {f:sla_terms}"],"Reply if any of this differs from your signed copy."),
  'send_custody_transfer_measurements': send("Send: custody transfer measurement","Custody transfer record from {company}","Here is the custody transfer measurement for your cargo:",["Cargo reference: {f:cargo_reference}","Terminal: {f:terminal}","Surveyor: {f:surveyor}","Volume (cubic metres): {f:volume_m}","Gross heating value: {f:gross_heating_value}"],"If the surveyor's figures on your side differ, reply and we will compare reports."),
 },
 tw=("LNG capacity lined up before your cargo is ready","For LNG traders, portfolio players and project developers. Spot voyages, multi-cargo deals and time charters with one commercial team.",["Terminal fit checked early: Compatibility with your load and discharge terminals reviewed first.","Clear commercial terms: Hire, boil-off, cool-down and positioning set out plainly.","Spot, series or time charter: Options sized to your portfolio.","A named operator: One operational contact for each voyage."]),
)

P['passenger_shipping'] = dict(
 cust='client', job='charter', jobs='charters', ref='booking',
 inv="for your vessel charter",
 fin="we will release your future charter dates and may pass the debt to collection",
 work="further charters",
 review="how your charter went with {company}: the vessel, the crew and how the day ran for your guests",
 thanks="Thank you for taking your guests out with us. If anything about the vessel, the crew or the timings fell short, reply and tell us.",
 welcome="Thank you for choosing {company}. Send charter requests through your account or by reply with date, guest numbers and route. Every booking gets a written plan and a crew briefing.",
 winback="It has been a while since your last charter with us. If you have an event or tour coming up, send the date and guest numbers and we will suggest a vessel.",
 ty_sms="{company}: thanks for sailing with us, {name}. Reply here if you need anything after the charter.",
 renew="Your charter agreement with {company} renews on {renewal_date}. If your dates or guest numbers are changing, reply before then and we will update it.",
 news="Here is this month's news from {company}: {news}.\n\nReply if you have dates in mind.",
 quote="Thank you for asking. Charter quote {quote_no} for {total} is attached, valid until {valid_until}. It shows the vessel, crew and any extras. Reply or click accept to hold the date.",
 quotef="Did charter quote {quote_no} suit your plans? If the date, route or guest numbers have changed, reply and I will update it.",
 first="I noticed {reason}. {company} runs private charters for parties, tours and transfers on [your waters]. Would a short call this week help?",
 svc_conf=("Your {f} is booked", "Your {f} is booked for {date} at {time}. Use the link below to add it to your calendar or change it."),
 trip_noun='charter',
 noshow="We had the vessel ready for your group at {time} today and did not see you at the pier. Reply and we will talk about a new date.",
 recall="It is time to book your next {service}. Pick a date that suits you here: {link}",
 rem="A reminder of your {service} on {date} at {time}.\n\nPlease have guests at the pier before boarding. Reply if numbers have changed.",
 r24="{company}: your charter is tomorrow at {time}. Reply C to confirm or R to rearrange.",
 r2h="{company}: boarding at {time} today. The crew is getting the vessel ready.",
 arrived="{company}: {technician} and the crew are alongside and ready for boarding.",
 done="{company}: your guests are safely ashore. Thank you, {name}. How did we do? {link}",
 on_way="{company}: the vessel is about {eta} from the pickup pier. Skipper: {technician}.",
 pack=("Charter update", "{company}: vessel {vehicle} is under way, ETA {eta}."),
 auto="Thanks for your message to {company}. The office is closed now and we will reply when we open at {open_time}.",
 offer_sms="{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.",
 common=["Thanks, I am looking into this now.","Could you send your booking number so I can check?","Sorry about this. Here is what we will do: ...","Glad that is sorted. Anything else for your charter?"],
 faq=["How many guests can you take? It depends on the vessel. [your vessel capacities].","What is included? The vessel, crew and fuel. Catering and extras are listed separately.","What if the weather is bad? The skipper decides on safety, and [your weather policy] applies.","What deposit do you need? [your deposit terms].","Where do you sail? [your waters]."],
 sends={
  'send_cabin_allocations': send("Send: cabin allocation","Your cabin allocation from {company}","Here is the cabin we have allocated for your booking:",["Booking reference: {f:booking_reference}","Cabin number: {f:cabin_number}","Cabin class: {f:cabin_class}","Berths: {f:berths}"],"Reply if you need a change before sailing."),
  'send_passenger_data_consents': send("Send: passenger data consent","Your passenger consent record at {company}","Here is the consent we hold for this passenger:",["Passenger: {f:person}","Consent type: {f:consent_type}","Date received: {f:received_on}","Status: {f:status}","Forms signed: {f:forms_signed}","Channel: {f:channel}","Review by: {f:review_by}"],"Reply if you want to change or withdraw it."),
  'send_refunds_compensation': send("Send: refund or compensation","Your refund or compensation from {company}","Here is where your refund or compensation stands:",["Date received: {f:received}","Passenger: {f:customer}","Issue: {f:issue}","Booking reference: {f:reference}","Refund or compensation: {f:compensation}","Resolved: {f:resolved}"],"If this does not match what you were told, reply and we will check it."),
 },
 tw=("The whole vessel for you and your guests","For event planners, tour operators and companies moving groups by water. Private charters for parties, tours and transfers.",["Vessels sized to your group: From small boats to larger passenger vessels.","Your route, your timing: Pickup and drop-off planned around your event.","Catering and setup: Food, drinks and layout arranged with [your partners].","A briefed crew: The crew knows your plan before you board."]),
)

P['cruise_operations'] = dict(
 cust='guest', job='cruise', jobs='cruises', ref='booking',
 inv="for your cruise booking",
 fin="we may have to release your cabin and pass the balance to collection",
 work="further bookings",
 review="your cruise with {company}: the ship, your cabin, the food and the shore days",
 thanks="Thank you for sailing with us. We hope the cruise was everything you planned. If anything fell short, reply and tell us.",
 welcome="Thank you for choosing {company}. You can manage your cruise booking, cabin and excursions through your account or by reply. Your tickets and travel documents are sent before you sail.",
 winback="It has been a while since your last cruise with us. New sailings are open for the coming season. Reply with your dates and we will suggest a few.",
 ty_sms="{company}: thanks for cruising with us, {name}. Reply here if you need anything after your trip.",
 renew="Your agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.",
 news="Here is this month's news from {company}: {news}.\n\nReply if a sailing catches your eye.",
 quote="Thank you for asking. Cruise quote {quote_no} for {total} is attached, valid until {valid_until}. It lists your cabin and what is included. Reply or click accept to book.",
 quotef="Did cruise quote {quote_no} suit you? If your dates, cabin or party size have changed, reply and I will update it.",
 first="I noticed {reason}. {company} plans group cruises with clear prices and cabin advice. Would a short call this week help?",
 svc_conf=("Your {f} is booked", "Your {f} is booked for {date} at {time}. Use the link below to add it to your calendar or change it."),
 trip_noun='boarding',
 noshow="We had you booked for {time} today and did not see you. Reply and we will see what can be rebooked.",
 recall="It is time to book your next {service}. Pick a sailing that suits you here: {link}",
 rem="A reminder of your {service} on {date} at {time}.\n\nPlease bring your travel documents. Reply if you need to change anything.",
 r24="{company}: boarding is tomorrow at {time}. Reply C to confirm or R if your plans have changed.",
 r2h="{company}: see you at the terminal at {time} today. Have your documents ready.",
 on_way="{company}: your transfer is about {eta} away. Driver: {technician}.",
 pack=("Travel documents", "{company}: your tickets and vouchers for {trip} are attached. Have a lovely cruise."),
 auto="Thanks for your message to {company}. Our team is away now and will reply when we open at {open_time}.",
 offer_sms="{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.",
 common=["Thanks, I am looking into this now.","Could you send your booking number so I can check?","Sorry for the trouble. Here is what we will do: ...","Glad that is sorted. Anything else before you sail?"],
 faq=["What is included in the price? Each option lists meals, drinks, taxes and gratuities. Extras are named.","What deposit do I pay? [your deposit terms].","Can I cancel? [your cancellation terms], shown before you book.","Is it suitable for children or limited mobility? Tell us your needs and we will suggest suitable ships and cabins.","Do I need travel insurance? We recommend it, but the cover you choose is up to you."],
 sends={
  'send_guest_data_and_medical_consents': send("Send: guest data and medical consent","Your consent record at {company}","Here is the consent we hold for this guest:",["Guest: {f:person}","What for: {f:request_type}","Date given: {f:given_on}","Consent status: {f:consent_status}","Records covered: {f:records_covered}","Method: {f:method}","Expires on: {f:expires_on}"],"Reply if you want to change or withdraw it."),
  'send_guest_folio_charges': send("Send: on-board account charge","Your on-board account from {company}","Here is a charge on your on-board account:",["Cabin number: {f:cabin_number}","Outlet: {f:outlet}","Charge date: {f:charge_date}","Amount: {f:amount}"],"If you do not recognise it, reply or ask at guest services."),
  'send_guest_medical_visits': send("Send: medical centre visit","Your medical centre visit on board","Here is the record of your visit to the ship's medical centre:",["Guest: {f:guest_name}","Complaint: {f:complaint}","Visit date: {f:visit_date}","Fee: {f:fee}","Isolated: {f:isolated}"],"Keep this for any insurance claim. Reply if a detail is wrong."),
  'send_shore_excursion_bookings': send("Send: shore excursion booking","Your shore excursion from {company}","Here is your shore excursion booking:",["Cabin number: {f:cabin_number}","Excursion: {f:excursion}","Port: {f:port}","Guests: {f:guests}","Price per guest: {f:price_per_guest}"],"Reply if you need to change numbers before the port day."),
  'send_shore_excursion_operator_contracts': send("Send: excursion operator contract","Your excursion contract with {company}","Here is a summary of your shore excursion contract with us:",["Operator: {f:client}","Agreement type: {f:agreement_type}","Annual value: {f:annual_value}","Commenced: {f:commenced}","End date: {f:ends_on}","Termination notice: {f:termination_notice}","Auto renews: {f:auto_renews}","Service levels: {f:service_levels}"],"Reply if any of this differs from your signed copy."),
 },
 tw=("A cruise that fits your dates, budget and pace","For couples, families and groups planning a cruise. Tell us what matters to you and we find sailings with clear prices and honest cabin advice.",["Sailings matched to you: Options picked for your dates, ports and travel style.","Cabin advice: Which cabins are quieter, steadier or closer to what you need.","What is included, in writing: Meals, drinks, gratuities and excursions listed clearly.","One contact: The same person helps with changes before you sail."]),
)

P['ferry_services'] = dict(
 cust='passenger', job='crossing', jobs='crossings', ref='booking',
 inv="for your group or freight crossings",
 fin="we will pause bookings on your account and may pass the debt to collection",
 work="further bookings on your account",
 review="your crossing with {company}: booking, boarding and time on board",
 thanks="Thank you for crossing with us. If anything at check-in, on board or at arrival fell short, reply and tell us.",
 welcome="Thank you for choosing {company}. Book group or freight crossings through your account or by reply. Every booking gets a confirmation and boarding details.",
 winback="It has been a while since your last crossing with us. If you have a group trip or regular trailers coming up, reply and we will hold space.",
 ty_sms="{company}: thanks for crossing with us, {name}. Reply here if you need anything.",
 renew="Your freight or group account with {company} renews on {renewal_date}. Reply before then if your routes or volumes are changing.",
 news="Here is this month's news from {company}: {news}.\n\nReply if you want space on a sailing.",
 quote="Thank you for asking. Quote {quote_no} for {total} is attached, valid until {valid_until}. It covers the crossings, vehicles and passengers listed. Reply or click accept to book.",
 quotef="Did quote {quote_no} work for your trip? If the dates, vehicles or numbers have changed, reply and I will update it.",
 first="I noticed {reason}. {company} runs group and freight crossings on [your routes]. Would a short call this week help?",
 svc_conf=("Your {f} is booked", "Your {f} is booked for {date} at {time}. Use the link below to add it to your calendar or change it."),
 trip_noun='crossing',
 noshow="You were booked on the {time} sailing today and did not check in. Reply and we will move you to another crossing under your booking terms.",
 recall="It is time to book your next {service}. Pick a sailing here: {link}",
 rem="A reminder of your {service} on {date} at {time}.\n\nPlease arrive at check-in in good time. Reply if you need to change the booking.",
 r24="{company}: your crossing is tomorrow at {time}. Reply C to confirm or R to change sailing.",
 r2h="{company}: your sailing leaves at {time} today. Please head to check-in.",
 arrived="{company}: {technician} is at check-in to meet your group.",
 done="{company}: your crossing is complete. Thank you, {name}. How did we do? {link}",
 on_way="{company}: the ferry is about {eta} from arrival. Contact on board: {technician}.",
 pack=("Sailing update", "{company}: vessel {vehicle} is on the crossing, ETA {eta}."),
 auto="Thanks for your message to {company}. Our bookings team is closed now and will reply when we open at {open_time}.",
 offer_sms="{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.",
 common=["Thanks, I am checking your booking now.","Could you send your booking number so I can check?","Sorry about this. Here is what we will do: ...","Glad that is sorted. Anything else for your crossing?"],
 faq=["Which routes do you run? [your routes].","How many count as a group? [your minimum group size].","Can I change vehicles or names? Yes, under the terms in your booking.","What if the crossing is cancelled for weather? We move you to the next available crossing under [your disruption policy].","Do you offer freight accounts? Yes, for regular hauliers."],
 sends={
  'send_ferry_passenger_data_and_cctv_requests': send("Send: passenger data or CCTV request","Your data or CCTV request with {company}","Here is where your passenger data or CCTV request stands:",["Passenger: {f:person}","What for: {f:request_type}","Date signed: {f:signed_on}","Status: {f:status}","People covered: {f:people_covered}","Method: {f:method}","Review by: {f:review_by}"],"Reply if any of this is wrong."),
  'send_ferry_ticket_sales': send("Send: ticket summary","Your ticket summary from {company}","Here is the ticket summary for your sailing:",["Sailing: {f:sailing}","Ticket type: {f:ticket_type}","Tickets: {f:tickets}","Revenue: {f:revenue}"],"Reply if the numbers do not match your booking."),
 },
 tw=("Your group or trailer on the crossing you need","For coach operators, school groups, hauliers and event organisers. Group and freight rates on [your routes], with space held for you.",["Space held for your group: Seats, lanes or lounges reserved on your crossing.","Freight accounts: Regular trailers on account, booked online.","One contact: A bookings team that knows your trip.","Clear change terms: Name and vehicle changes confirmed in writing."]),
)

P['port_operations'] = dict(
 cust='client', job='vessel call', jobs='calls', ref='vessel call',
 inv="for terminal and port services on your vessel call",
 fin="we may hold further cargo releases and pass the debt to collection",
 work="further cargo releases",
 review="how your vessel call went at {company}: berth window, productivity and cargo release",
 thanks="Thank you for working your vessel with us. If anything on the berth, in the yard or at the gate fell short, reply and tell us.",
 welcome="Thank you for choosing {company}. Book berth windows and services through your account or by reply. Every call gets a berth confirmation and a completion report.",
 winback="It has been a while since your last call with us. If you are planning a new service or cargo, reply and we will send a berth and tariff proposal.",
 ty_sms="{company}: thanks for calling with us, {name}. Reply here if anything on the call needs sorting.",
 renew="Your terminal service agreement with {company} renews on {renewal_date}. If your call pattern or volumes are changing, reply before then and we will review it.",
 news="Here is this month's update from {company}: {news}.\n\nReply if you want to talk about berth windows.",
 quote="Thank you for the enquiry. Proposal {quote_no} for {total} is attached, valid until {valid_until}. It sets out berth, stevedoring and storage charges. Reply or click accept to go ahead.",
 quotef="Did proposal {quote_no} cover what you need? If the vessel, cargo or call pattern has changed, reply and I will update it.",
 first="I noticed {reason}. {company} offers berth windows, stevedoring and storage at [your port]. Would a short call this week help?",
 svc_conf=("Your {f} is booked", "Your {f} is booked for {date} at {time}. Use the link below to add it to your calendar or change it."),
 trip_noun='berth window',
 noshow="We held a berth for you at {time} today and the vessel did not arrive. Reply with the new ETA and we will plan the next window.",
 recall="It is time to book your next {service}. Request a window here: {link}",
 rem="A reminder of your {service} on {date} at {time}.\n\nPlease send any ETA change as soon as you have it.",
 r24="{company}: your berth window opens tomorrow at {time}. Reply C to confirm ETA or R to rearrange.",
 r2h="{company}: berth ready for your vessel at {time} today.",
 arrived="{company}: {technician} has boarded your vessel at the pilot station.",
 done="{company}: cargo operations are complete and the vessel has sailed. Thank you, {name}. How did we do? {link}",
 on_way="{company}: your cargo is about {eta} from the gate. Haulier: {technician}.",
 auto="Thanks for your message to {company}. Our customer desk is closed now and will reply when we open at {open_time}.",
 offer_sms="{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.",
 common=["Thanks, I am checking with the terminal now.","Could you send your container or shipment number so I can check?","Sorry about this. Here is what we will do: ...","Glad that is sorted. Anything else on this call?"],
 faq=["What cargo do you handle? [your cargo types].","What draft can you take? [your maximum draft].","Can you offer berth windows? For regular calls, under [your berthing policy].","How are tariffs worked out? By vessel, cargo and services. It is all in the proposal.","Is there rail access? [your hinterland links]."],
 sends={
  'send_gate_transactions': send("Send: gate transaction","Gate record from {company}","Here is the gate record for your container:",["Truck registration: {f:truck_registration}","Container number: {f:container_number}","Direction: {f:direction}","Turn time (minutes): {f:turn_time_minutes}"],"Reply if the gate times do not match your haulier's records."),
  'send_pilotage_and_towage': send("Send: pilotage and towage","Pilotage and towage for your vessel","Here are the pilotage and towage details for your vessel:",["Vessel: {f:vessel_name}","Pilot: {f:pilot}","Movement: {f:movement}","Movement date: {f:movement_date}","Tugs used: {f:tugs_used}","Billed: {f:billed}"],"Reply if any of this differs from the master's log."),
  'send_terminal_damage_claims': send("Send: terminal damage claim","Your terminal damage claim with {company}","Here is where your cargo damage claim stands:",["Shipping line or cargo owner: {f:customer}","Date lodged: {f:lodged}","Consignment reference: {f:reference}","Claim type: {f:type}","Amount claimed: {f:claim_amount}","Outcome: {f:outcome}"],"Reply if you have more photos or survey reports to add."),
  'send_terminal_service_agreements': send("Send: terminal service agreement","Your terminal agreement with {company}","Here is a summary of your terminal service agreement:",["Shipping line: {f:party}","Agreement type: {f:agreement_type}","Annual value: {f:annual_value}","Effective from: {f:effective_from}","Renewal date: {f:renewal_date}","Notice period: {f:notice_period}","Signed copy held: {f:signed_copy}","SLA terms: {f:sla_terms}"],"Reply if any of this differs from your signed copy."),
 },
 tw=("Quick turnarounds and cargo that keeps moving","For shipping lines, cargo owners and forwarders. Berth windows, stevedoring, storage and road and rail links in one proposal.",["Berth windows: Planned windows for regular calls.","Stevedoring and storage: Loading, discharge and yard storage in one place.","Clear tariffs: Charges set out for your vessel and cargo type.","Hinterland links: Road and rail connections from the terminal."]),
 subs=dict(
  cancel=("Your storage plan has been cancelled","Your {plan} plan ends on {end_date}. Please arrange collection of any cargo still in the yard before then. If you have a moment, reply and tell us why you are leaving."),
  failed=("We could not take your payment","Your payment for the {plan} plan did not go through. Please update your card here: {link}\n\nReply if you need help with it."),
  plan_change=("Your {company} plan has changed","Your plan with {company} is now {plan} at {amount}.\n\nThank you for keeping your cargo with us."),
  renewal=("Your plan renews on {renewal_date}","Your {plan} plan renews on {renewal_date} for {amount}. You do not need to do anything."),
  trial_ending=("Your trial ends on {end_date}","Your trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep it.\n\nIf you would rather stop, cancel before then."),
 ),
 sc_pack=("Cargo received","{company}: we received {units} units for {client}. Discrepancies: {issues}."),
)

P['ship_management'] = dict(
 cust='owner', job='year', jobs='vessels', ref='vessel',
 inv="for the management fee and operating costs on your vessel",
 fin="we will have to review our services under the management agreement and may pass the debt to collection",
 work="further services",
 review="how {company} has managed your vessel: crew, budget reporting, inspections and the superintendent",
 thanks="Thank you for trusting us with your vessel. If anything in our reporting, crewing or technical support has fallen short, reply and tell us.",
 welcome="Thank you for choosing {company}. Your superintendent will contact you about handover. Monthly budget reports and inspection updates come to you by email.",
 winback="It has been a while since we last managed a vessel for you. If you are adding tonnage or reviewing your manager, reply and we will talk it through.",
 ty_sms="{company}: thank you, {name}. Reply here if you need anything on your vessel.",
 renew="Your ship management agreement with {company} renews on {renewal_date}. Reply before then if you want to review the fee, budget or scope.",
 news="Here is this month's update from {company}: {news}.\n\nReply if you want to discuss your vessel.",
 quote="Thank you for asking. Management proposal {quote_no} for {total} is attached, valid until {valid_until}. It sets out the fee and the operating budget. Reply or click accept to go ahead.",
 quotef="Did management proposal {quote_no} answer your questions? If the vessel or scope has changed, reply and I will update it.",
 first="I noticed {reason}. {company} provides technical, crew and compliance management for small fleets. Would a short call this week help?",
 svc_conf=("Your {f} is booked", "Your {f} is booked for {date} at {time}. Use the link below to add it to your calendar or change it."),
 trip_noun='vessel visit',
 noshow="We had you booked for {time} today. Would you like to set another time?",
 recall="It is time to book your next {service}. Pick a time here: {link}",
 rem="A reminder of your {service} on {date} at {time}.\n\nReply if you need to change it.",
 r24="{company}: your vessel visit is tomorrow at {time}. Reply C to confirm or R to rearrange.",
 r2h="{company}: see you on board at {time} today.",
 arrived="{company}: {technician} has boarded your vessel for the inspection.",
 done="{company}: the inspection is done and the report will follow. Thank you, {name}. How did we do? {link}",
 on_way="{company}: your superintendent is about {eta} away. Name: {technician}.",
 pack=("Vessel update", "{company}: vessel {vehicle} is on passage, ETA {eta}."),
 auto="Thanks for your message to {company}. The office is closed now and will reply when we open at {open_time}. For an emergency on board, use [your emergency line].",
 offer_sms="{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.",
 common=["Thanks, I am checking with the superintendent now.","Could you send the vessel name so I can check?","Sorry about this. Here is what we will do: ...","Glad that is sorted. Anything else on the vessel?"],
 faq=["What types do you manage? [your vessel types].","How is the fee set? A management fee per vessel, plus the agreed operating budget.","Can we keep our crew? Yes. We review the crew with you and keep who you want.","How long does handover take? We agree a handover plan with you before we start.","Do you handle dry dockings? Yes, planning and supervision."],
 sends={
  'send_ship_management_agreements': send("Send: ship management agreement","Your management agreement with {company}","Here is a summary of your ship management agreement:",["Owner: {f:counterparty}","Agreement type: {f:agreement_type}","Contract value: {f:contract_value}","Commenced: {f:commenced}","Renewal date: {f:renewal_date}","Notice period: {f:notice_period}","Signed copy held: {f:signed_copy}","Key terms: {f:key_terms}"],"Reply if any of this differs from your signed copy."),
 },
 tw=("Your vessels run safely and on budget","For owners of one vessel or a small fleet. Technical, crew and compliance management with an operating budget you can follow.",["An agreed budget: Operating costs agreed and reported monthly.","Crew sourced and trained: Crew managed under [your manning standards].","Compliance followed: Class, flag and inspection readiness tracked.","A named superintendent: One technical contact for your vessel."]),
)

P['shipbuilding'] = dict(
 cust='customer', job='newbuild', jobs='newbuilds', ref='hull',
 inv="for the build milestone on your vessel",
 fin="we may have to pause work on the build and pass the debt to collection",
 work="work on the build",
 review="building your vessel with {company}: design, schedule, change control and delivery",
 thanks="Thank you for building your vessel with us. If anything in the build, the sea trials or the handover fell short, reply and tell us.",
 welcome="Thank you for choosing {company}. Your project manager will send the build schedule and milestone plan. Progress reports and change orders come to you in writing.",
 winback="It has been a while since your last build with us. If you are planning new tonnage, reply and we will talk through design and yard slots.",
 ty_sms="{company}: thank you, {name}. Reply here if you need anything on your vessel.",
 renew="Your agreement with {company} renews on {renewal_date}. Reply before then if you want to change the scope of support.",
 news="Here is this month's update from the yard at {company}: {news}.\n\nReply if you are planning a new vessel.",
 quote="Thank you for the enquiry. Build offer {quote_no} for {total} is attached, valid until {valid_until}. It includes the specification, schedule and payment milestones. Reply or click accept to go ahead.",
 quotef="Did build offer {quote_no} answer your questions? If the specification has changed, reply and I will rework it.",
 first="I noticed {reason}. {company} designs and builds workboats, ferries and specialised vessels. Would a short call this week help?",
 svc_conf=("Your {f} is booked", "Your {f} is booked for {date} at {time}. Use the link below to add it to your calendar or change it."),
 trip_noun='yard visit',
 noshow="We had you booked for {time} today at the yard. Would you like to set another time?",
 recall="It is time to book your next {service}. Pick a time here: {link}",
 rem="A reminder of your {service} on {date} at {time}.\n\nPlease bring safety boots for the yard. Reply if you need to change it.",
 r24="{company}: your yard visit is tomorrow at {time}. Reply C to confirm or R to rearrange.",
 r2h="{company}: see you at the yard gate at {time} today.",
 on_way="{company}: your vessel is about {eta} from the delivery port. Delivery master: {technician}.",
 auto="Thanks for your message to {company}. The yard office is closed now and will reply when we open at {open_time}.",
 offer_sms="{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.",
 common=["Thanks, I am checking with the project team now.","Could you send your hull or order number so I can check?","Sorry about this. Here is what we will do: ...","Glad that is sorted. Anything else on the build?"],
 faq=["What types do you build? [your vessel types].","How long does a build take? It depends on type and size. The offer includes a schedule.","Can you build to our design? Yes, or we can design it with you.","How are payments staged? Against build milestones.","Who classes the vessel? The class society you choose."],
 sends={
  'send_guarantee_claims': send("Send: guarantee claim","Your guarantee claim with {company}","Here is where your guarantee period claim stands:",["Hull number: {f:hull}","Claim date: {f:claim_date}","System: {f:system}","Defect: {f:claim}","Repair cost: {f:repair_cost}","Accepted by yard: {f:accepted}"],"Reply with photos or reports if you have more to add."),
 },
 tw=("Your new vessel, built around how you work","For operators, ports and authorities planning workboats, ferries or specialised vessels. Design, build and delivery with one yard.",["Design around your work: Layout and equipment shaped by how you operate.","A clear build schedule: Milestones you can follow.","Change control: Changes priced and agreed before work starts.","Support after delivery: Warranty and service under [your warranty terms]."]),
 sc_pack=("Vessel ready","{company}: order {order_no} is ready for delivery on {date}."),
)

P['ship_repair'] = dict(
 cust='owner', job='repair', jobs='repairs', ref='job',
 inv="for the repair work on your vessel",
 fin="we may hold further work and the vessel's release and pass the debt to collection",
 work="further work",
 review="your vessel's time at {company}: planning, daily reporting, extras and redelivery",
 thanks="Thank you for bringing your vessel to us. If anything in the docking, the repairs or redelivery fell short, reply and tell us.",
 welcome="Thank you for choosing {company}. Send your repair specification through your account or by reply. Every job gets a job card, daily reports and a completion list.",
 winback="It has been a while since your vessel was last with us. If a docking or survey is coming up, send the spec and we will offer a slot.",
 ty_sms="{company}: thanks for bringing your vessel to us, {name}. Reply here if anything needs attention.",
 renew="Your agreement with {company} renews on {renewal_date}. Reply before then if you want to change rates or scope.",
 news="Here is this month's update from the yard at {company}: {news}.\n\nReply if you have a docking coming up.",
 quote="Thank you for the specification. Repair quote {quote_no} for {total} is attached, valid until {valid_until}. It sets out the work, days in dock and unit rates for extras. Reply or click accept to book the slot.",
 quotef="Did repair quote {quote_no} cover your specification? If items have changed, reply and I will re-quote.",
 first="I noticed {reason}. {company} carries out dry docking and afloat repairs. Would a short call this week help?",
 svc_conf=("Your {f} is booked", "Your {f} is booked for {date} at {time}. Use the link below to add it to your calendar or change it."),
 trip_noun='docking',
 noshow="We had the dock ready for your vessel at {time} today and she did not arrive. Reply with a new ETA and we will see what slot we can hold.",
 recall="It is time to book your next {service}. Request a slot here: {link}",
 rem="A reminder of your {service} on {date} at {time}.\n\nPlease confirm the ETA and any changes to the spec.",
 r24="{company}: your docking is tomorrow at {time}. Reply C to confirm ETA or R to rearrange.",
 r2h="{company}: dock ready for your vessel at {time} today.",
 arrived="{company}: {technician} has boarded your vessel to start the job.",
 done="{company}: the job is complete and the vessel is ready to sail. Thank you, {name}. How did we do? {link}",
 on_way="{company}: our riding squad is about {eta} away. Lead: {technician}.",
 pack=("Extra work approval", "{company}: we found {issue} on your vessel. The repair costs {amount}. Reply YES to approve."),
 auto="Thanks for your message to {company}. The yard office is closed now and will reply when we open at {open_time}.",
 offer_sms="{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.",
 common=["Thanks, I am checking with the yard now.","Could you send your job number so I can check?","Sorry about this. Here is what we will do: ...","Glad that is sorted. Anything else on the vessel?"],
 faq=["What size vessels can you take? [your dock dimensions].","How long will repairs take? The quote gives an estimate, and we update it daily.","Can you do emergency repairs? Ask us. It depends on [your capacity].","How are extras charged? At agreed unit rates, approved before work starts.","Where is the yard? [your location]."],
 sends={
  'send_dry_dock_bookings': send("Send: dry dock booking","Your dry dock booking at {company}","Here are the details of your dry dock booking:",["Vessel: {f:vessel}","Dock: {f:dock}","Survey type: {f:survey_type}","Docking date: {f:docking_date}","Days in dock: {f:days_in_dock}"],"Reply if the ETA or survey scope changes."),
  'send_guarantee_claims': send("Send: repair guarantee claim","Your repair guarantee claim with {company}","Here is where your repair guarantee claim stands:",["Owner or vessel: {f:owner}","Claim date: {f:claim_date}","Work item: {f:work}","Defect: {f:defect}","Repair cost: {f:repair_cost}","Accepted by yard: {f:accepted}"],"Reply with photos or reports if you have more to add."),
  'send_repair_specifications': send("Send: repair specification","Your repair specification at {company}","Here is a summary of the repair specification we are working to:",["Vessel: {f:vessel}","Job number: {f:job_number}","Steel renewal (kg): {f:steel_renewal_kg}","Hours quoted: {f:hours_quoted}","Class witnessed: {f:class_witnessed}"],"Reply if this differs from your superintendent's spec."),
  'send_repair_variation_orders': send("Send: variation order","Variation order for your vessel","Here is a variation order for extra work on your vessel:",["Vessel: {f:vessel_name}","Reason: {f:reason}","Raised on: {f:raised_on}","Amount: {f:amount}","Owner approved: {f:owner_approved}"],"We only start this work once you approve it. Reply to approve or ask questions."),
 },
 tw=("Back at sea on the date in your schedule","For owners and managers planning dry docks or needing repairs afloat. Slot, duration and price agreed before your vessel arrives.",["Materials ready on arrival: Steel and long-lead parts ordered from your spec.","Extras priced before work: Each extra job priced and approved by your superintendent.","Daily progress: Daily reports and meetings with your team.","Afloat and in dock: Afloat repairs and riding squads as well as dry docking."]),
 ecom=dict(
  abandoned=("Your repair request is not finished","Your repair request is saved but not sent. Finish your job card here: {basket_link}"),
  order_confirm=("Job card {order_no} is confirmed","Thank you. Your job card is confirmed and the yard is planning the work. We will update you when it is under way."),
  shipped=("Your job card is complete","Your job card {order_no} is complete. Follow the redelivery here: {tracking_link}"),
 ),
)

SVC = {'container_shipping':'cargo cut-off','bulk_shipping':'loading','oil_tankers':'loading','lng_carriers':'loading window','passenger_shipping':'charter','cruise_operations':'boarding day','ferry_services':'crossing','port_operations':'berth window','ship_management':'vessel visit','shipbuilding':'yard visit','ship_repair':'docking'}


def row_text(p, r, code):
    k, mk, kind = r['key'], r['module_key'], r['kind']
    cap = lambda s: s[0].upper() + s[1:]
    if k in p['sends']:
        s = p['sends'][k]; return s['title'], {'subject': s['subject'], 'body': s['body']}
    if k == 'trade_faq': return 'Answers to common questions', {'replies': p['faq']}
    if k == 'common': return 'Saved replies', {'replies': p['common']}
    if k == 'trade_welcome':
        sub, intro, bl = p['tw']
        return 'Welcome, in your words', {'subject': sub, 'body': "Hello {name},\n\n" + intro + "\n\nWhat you get with us:\n" + "\n".join('- ' + b for b in bl) + "\n\nReply any time with a question.\n\n{company}"}
    if mk == 'subscriptions':
        sub, body = p['subs'][k]; return r['title'], {'subject': sub, 'body': "Hello {name},\n\n" + body}
    if mk == 'ecommerce':
        sub, body = p['ecom'][k]; titles = {'abandoned':'Unfinished repair request','order_confirm':'Job card confirmed online','shipped':'Job card complete'}
        return titles[k], {'subject': sub, 'body': "Hello {name},\n\n" + body + "\n\n{company}"}
    if mk == 'supply_chain' and k == 'pack_message':
        t, b = p['sc_pack']; return t, {'body': b}
    j, c = p['job'], p['cust']
    E = lambda s, b: {'subject': s, 'body': "Hello {name},\n\n" + b + "\n\n{company}"}
    if k == 'invoice_sent': return 'Invoice sent', E('Invoice {invoice_no} from {company}', f"Please find invoice {{invoice_no}} {p['inv']}. The total is {{total}}, due on {{due_date}}.\n\nYou can pay online with the link below. Reply if anything on it needs checking.")
    if k == 'receipt': return 'Payment receipt', E('Payment received for invoice {invoice_no}', "Thank you. We received {amount} on {date} against invoice {invoice_no}. Your balance with us is now {balance}.")
    if k == 'reminder_1': return 'Payment reminder (friendly)', E('Reminder: invoice {invoice_no} is due', "A short reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you, and please ignore this.")
    if k == 'reminder_2': return 'Payment reminder (overdue)', E('Invoice {invoice_no} is now overdue', "Invoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today, or reply if something on the invoice is holding it up.")
    if k == 'reminder_final': return 'Final notice', E('Final notice: invoice {invoice_no}', f"We still have not received payment for invoice {{invoice_no}} ({{total}}). If it is not paid within 7 days, {p['fin']}.\n\nIf there is a problem with the invoice, reply now so we can sort it.")
    if k == 'auto_reply': return 'Out-of-hours reply', {'body': p['auto']}
    if k == 'renewal_due': return 'Renewal coming up', E('Your agreement renews on {renewal_date}', p['renew'])
    if k == 'birthday': return 'Birthday greeting', E('Happy birthday from {company}', "Everyone at {company} wishes you a happy birthday. Thank you for working with us.")
    if k == 'review_ask': return 'Ask for a review', E('How did we do?', f"Would you take a minute to write a short review of {p['review']}? It helps other {p['cust']}s decide, and it helps us improve.")
    if k == 'thank_you': return f"Thank you after the {j}", E('Thank you from {company}', p['thanks'])
    if k == 'welcome': return f"Welcome a new {c}", E('Welcome to {company}', p['welcome'].replace('Thank you for choosing {company}. ', 'Thank you for choosing us. '))
    if k == 'win_back': return f"Win back a lapsed {c}", E('It has been a while, from {company}', p['winback'])
    if k == 'thank_you_sms': return 'Thank-you text', {'body': p['ty_sms']}
    if k == 'first_touch': return 'First touch to a lead', E('A quick idea for {lead_company}', p['first'])
    if k == 'follow_up': return 'Lead follow-up', E('Following up', "Just following up on my last note. If the timing is wrong, reply and I will check back later.")
    if k == 'arrived': return 'On board or on site', {'body': p['arrived']}
    if k == 'done': return 'Job done, rate us', {'body': p['done']}
    if k == 'on_way': return 'On the way', {'body': p['on_way']}
    if k == 'pack_message': t, b = p['pack']; return t, {'body': b}
    if k == 'newsletter': return 'Monthly newsletter', E('News from {company} this month', p['news'])
    if k == 'offer': return 'Seasonal offer', E('{offer_title} at {company}', "{offer_text}\n\nThis offer ends {end_date}. Reply to take it up.")
    if k == 'offer_sms': return 'Offer text', {'body': p['offer_sms']}
    if k == 'quote_follow': return 'Quote follow-up', E('Any questions about quote {quote_no}?', p['quotef'])
    if k == 'quote_sent': return 'Quote sent', E('Your quote from {company}', p['quote'])
    sv = SVC[code]
    if k == 'confirmed':
        return 'Booking confirmed', E(f"Your {sv} is booked for {{date}}", f"Your {sv} is booked for {{date}} at {{time}}. Use the link below to add it to your calendar or to change it.")
    if k == 'no_show': return 'Missed booking', E('We missed you today', p['noshow'])
    if k == 'recall': return 'Time to book again', E('Time to book your next {service}', p['recall'])
    if k == 'reminder': return 'Reminder email', E('Reminder: {service} on {date}', p['rem'])
    if k == 'reminder_24h': return 'Reminder 24 hours before', {'body': p['r24']}
    if k == 'reminder_2h': return 'Reminder 2 hours before', {'body': p['r2h']}
    raise SystemExit(f'{code}: no text for {mk}/{k}')


def main(codes):
    for code in codes:
        src = json.load(open(os.path.join(ROOT, 'in', G + code + '.json'), encoding='utf-8'))
        out = []
        for r in src:
            t, b = row_text(P[code], r, code)
            out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': t, 'body': b})
        json.dump(out, open(os.path.join(ROOT, 'out', G + code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
        print(code, len(out))

if __name__ == '__main__':
    main(sys.argv[1:] or list(P))
