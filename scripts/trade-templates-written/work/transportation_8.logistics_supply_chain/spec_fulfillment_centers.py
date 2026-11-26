V = dict(
    job='order', jobs='orders and stock', client='client', clients='brands selling online and to retailers',
    ref='order or ASN number', inv_cover='storage, pick and pack and dispatch for the period',
    pause_what='shipping orders from your stock', check_what='the order in our system',
    team='fulfilment team', agreement='fulfilment agreement', change_what='channels, SKUs or order volumes',
    thanks_line='We hope your customers got their parcels on time and as ordered.',
    welcome_line='Once your shop and marketplace channels are connected, orders flow to us automatically. Send us an ASN before each stock delivery so we can receive it quickly.',
    win_what='your orders', win_line='If you have a launch or peak season coming, now is a good time to plan stock and space.',
    pitch_line='picks, packs and ships for brands selling direct, on marketplaces and to retailers, from one stock pool.',
    follow_what='outsourcing your order fulfilment', delivery='delivery', news_subject='Fulfilment news',
    quote_vars='channels, SKUs or order volumes', quote_line='It is based on the order volumes and SKUs you gave us.',
    booking='fulfilment centre visit', remind_line='Please bring photo ID for the site gate.',
    two_h_line='Please report to reception when you arrive.',
    visit='site visit', cancel_line='We will agree the last ship date and arrange the return of any stock left with us.',
    service_noun='order fulfilment', plan_line='Your fulfilment rates on future invoices will follow this plan.',
    welcome_tail='Every order gets a tracking link.', win_tail='If you have orders or stock coming up, reply and we will take a look.',
)

FOOT = '\n\nIf anything here is wrong, reply to this email and we will correct it.\n\n{company}'
O = {
    'trade_faq': ('Answers to common questions', {'replies': [
        'Which sales channels do you connect to? We connect to [your supported platforms].',
        'Is there a minimum volume? Our minimum is [your minimum volume].',
        'Can you ship to retailers? Yes. We ship to the routing rules each retailer sets.',
        'How long is the contract? [your contract terms].',
        'Where is your fulfilment centre? We are at [your location].']}),
    'send_carrier_handover': ('Send: carrier handover', {
        'subject': 'Parcels handed to {f:carrier}',
        'body': 'Hello {name},\n\nYour parcels have been handed over to the carrier:\n\nCarrier: {f:carrier}\nHandover date: {f:handover_date}\nParcels: {f:parcels}\nCages: {f:cages}\nSigned manifest: {f:signed_manifest}\n\nTracking from here is with the carrier.' + FOOT}),
    'send_client_fulfilment_contracts': ('Send: fulfilment contract', {
        'subject': 'Your fulfilment contract with {company}',
        'body': 'Hello {name},\n\nHere is a summary of your fulfilment contract with us:\n\nClient: {f:counterparty}\nContract type: {f:contract_type}\nContract value: {f:contract_value}\nEffective from: {f:effective_from}\nExpiry date: {f:expires_on}\nBreak notice: {f:break_notice}\nSigned copy held: {f:signed_copy}\nService levels: {f:sla_terms}' + FOOT}),
    'send_returns_processing': ('Send: return processed', {
        'subject': 'Return {f:rma_number} processed',
        'body': 'Hello {name},\n\nWe have processed a customer return for you:\n\nRMA number: {f:rma_number}\nGrade: {f:grade}\nUnits returned: {f:units_returned}\nRefund issued: {f:refund_issued}\n\nItems graded as sellable go back into your available stock.' + FOOT}),
    'trade_welcome': ('Welcome, in your words', {
        'subject': 'One stock pool for every channel, shipped on time',
        'body': 'Hello {name},\n\nWe work with brands selling direct, on marketplaces and to retailers. We ship single orders and trade pallets from the same stock.\n\nWhat you get with us:\n- Shop, marketplace and trade orders from one inventory.\n- Single parcels and retail pallets from the same site.\n- Bundles, gift sets and inserts assembled to order.\n- Live stock by channel for your team.\n\nReply any time with a question.\n\n{company}'}),
    'pack_message': ('Receipt confirmed', {'body': '{company}: we received {units} units for {client}. Discrepancies: {issues}. Stock is now live for orders.'}),
}
