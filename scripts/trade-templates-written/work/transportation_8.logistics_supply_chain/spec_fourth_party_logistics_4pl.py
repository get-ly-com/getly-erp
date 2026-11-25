V = dict(
    job='shipment', jobs='logistics network', client='client', clients='supply chain and logistics directors',
    ref='shipment or tender reference', inv_cover='our management fee for the period, as set out in the agreement',
    pause_what='managing your providers and tenders', check_what='the shipment in the control tower',
    team='control tower team', agreement='logistics management agreement', change_what='lanes, volumes or providers',
    thanks_line='We hope it moved through the network as planned.',
    welcome_line='Our first step is to connect your carriers, forwarders and warehouses to our control tower so we can see every shipment in one place.',
    win_what='your logistics network', win_line='If your provider costs or service have slipped since then, a fresh review may be worth it.',
    pitch_line='runs logistics networks for companies with many carriers, forwarders and warehouses: one control tower, tenders run for you and provider invoices checked.',
    follow_what='managing your logistics providers', delivery='delivery', news_subject='Network news',
    quote_vars='lanes, volumes or provider count', quote_line='It is based on the network size and scope we discussed.',
    booking='review meeting', remind_line='We will bring the latest provider scorecards.',
    two_h_line='We will bring the latest scorecards.',
    visit='site review', cancel_line='We will hand over provider contacts, open tenders and shipment data before then.',
    service_noun='control tower service', plan_line='Our management fee on future invoices will follow this plan.',
)

FOOT = '\n\nIf anything here is wrong, reply to this email and we will correct it.\n\n{company}'
O = {
    'trade_faq': ('Answers to common questions', {'replies': [
        'How are you paid? Under [your commercial model], agreed in writing before we start.',
        'Do we keep our current providers? Where they perform well, yes. Where they do not, we may suggest a tender.',
        'What systems do you use? We use [your systems] and connect to your providers\' data feeds.',
        'How long does onboarding take? It depends on the size of your network. We give you a plan with dates after the review.',
        'Is our data safe? Your data is handled under [your data policy] and the terms of our contract.']}),
    'send_carrier_tender_events': ('Send: carrier tender', {
        'subject': 'Carrier tender {f:tender_ref}: where it stands',
        'body': 'Hello {name},\n\nHere is where the carrier tender we are running for you stands:\n\nTender reference: {f:tender_ref}\nLane type: {f:lane_type}\nClosing date: {f:closing_date}\nBids received: {f:bids_received}\nAwarded: {f:awarded}\n\nWe will send our recommendation once the bids are scored.' + FOOT}),
    'send_control_tower_exceptions': ('Send: control tower exception', {
        'subject': 'Exception on shipment {f:shipment}',
        'body': 'Hello {name},\n\nOur control tower has flagged an exception on one of your shipments:\n\nShipment: {f:shipment}\nException: {f:exception}\nOwner: {f:owner}\nHours to resolve: {f:hours_to_resolve}\n\nWe are chasing the provider and will update you when it is cleared.' + FOOT}),
    'send_freight_spend_tracker': ('Send: freight spend report', {
        'subject': 'Your freight spend for {f:month}',
        'body': 'Hello {name},\n\nHere is your freight spend against budget for the month:\n\nClient: {f:client}\nMonth: {f:month}\nFreight spend: {f:freight_spend}\nBudget: {f:budget}\nSavings: {f:savings}\n\nWe can go through the lanes behind these numbers at our next review.' + FOOT}),
    'send_logistics_provider_scorecards': ('Send: provider scorecard', {
        'subject': 'Scorecard for {f:provider}, {f:quarter}',
        'body': 'Hello {name},\n\nHere is the quarterly scorecard for one of your logistics providers:\n\nProvider: {f:provider}\nQuarter: {f:quarter}\nOn time (%): {f:on_time_percent}\nDamage claims: {f:damage_claims}\nCost per unit: {f:cost_per_unit}\n\nTell us if you want us to raise anything with the provider.' + FOOT}),
    'send_network_design_scenarios': ('Send: network design scenario', {
        'subject': 'Network scenario: {f:scenario}',
        'body': 'Hello {name},\n\nHere is one of the network design scenarios we modelled for you:\n\nScenario: {f:scenario}\nWarehouses: {f:warehouses}\nAnnual cost: {f:annual_cost}\nAverage lead time (days): {f:average_lead_time_days}\nSelected: {f:selected}\n\nWe are happy to walk you through the assumptions.' + FOOT}),
    'trade_welcome': ('Welcome, in your words', {
        'subject': 'One team running all your logistics providers',
        'body': 'Hello {name},\n\nWe work with companies that manage many carriers, forwarders and warehouses. We act as your control tower: we tender, manage and report on the whole network.\n\nWhat you get with us:\n- One control tower, with shipments from every provider in one view.\n- Carrier and warehouse tenders run for you against your service needs.\n- Provider invoices checked against agreed rates.\n- Provider-neutral advice, under [your commercial model].\n\nReply any time with a question.\n\n{company}'}),
    'pack_message': ('Receipt confirmed', {'body': '{company}: your warehouse provider received {units} units for {client}. Discrepancies: {issues}. We are following up.'}),
}
