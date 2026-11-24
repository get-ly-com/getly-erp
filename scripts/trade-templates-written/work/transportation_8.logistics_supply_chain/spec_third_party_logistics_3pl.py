V = dict(
    job='shipment', jobs='storage and orders', client='client', clients='brands and online sellers',
    ref='order number or ASN', inv_cover='storage, picking and dispatch for the period',
    pause_what='dispatching orders from your stock', check_what='your stock and orders in our system',
    team='warehouse team', agreement='warehousing agreement', change_what='order volumes, SKUs or peak dates',
    thanks_line='We hope it went out picked, packed and on time.',
    welcome_line='Send us an ASN before each delivery into the warehouse so we can book a dock slot and receive it quickly. You can see your stock and orders online at any time.',
    win_what='storage or orders', win_line='If your season is coming up, now is a good time to plan space and staff for the peak.',
    pitch_line='stores, picks and ships for growing businesses, priced per pallet and per order, so you only pay for what you use.',
    follow_what='outsourcing your warehouse', delivery='delivery', news_subject='Warehouse news',
    quote_vars='order volumes, SKU count or pallet numbers', quote_line='It is based on the pallet and order volumes you gave us.',
    booking='warehouse visit', remind_line='Please bring photo ID for the site gate.',
    two_h_line='Please report to reception when you arrive.',
    visit='site visit', cancel_line='We will agree the last dispatch date and arrange collection of any stock left with us.',
    service_noun='storage and dispatch', plan_line='Your storage and handling rates on future invoices will follow this plan.',
)

FOOT = '\n\nIf anything here is wrong, reply to this email and we will correct it.\n\n{company}'
O = {
    'trade_faq': ('Answers to common questions', {'replies': [
        'Is there a minimum volume? Our minimum is [your minimum volume].',
        'How long is the contract? [your contract terms].',
        'Which systems do you connect to? We connect to [your supported platforms], so orders flow in without retyping.',
        'Can I visit the warehouse? Yes. We encourage every client to visit before signing.',
        'Where is your warehouse? We are at [your location].']}),
    'send_client_inbound_receipts': ('Send: inbound receipt', {
        'subject': 'Goods received against ASN {f:asn_number}',
        'body': 'Hello {name},\n\nWe have received your delivery into the warehouse:\n\nASN number: {f:asn_number}\nReceived date: {f:received_date}\nCartons received: {f:cartons_received}\nPallets: {f:pallets}\nDiscrepancies: {f:discrepancies}\n\nThe stock is now on the system and ready to pick.' + FOOT}),
    'send_client_order_picks': ('Send: order pick record', {
        'subject': 'Order {f:order_number} picked at {company}',
        'body': 'Hello {name},\n\nHere is the pick record for your order:\n\nOrder number: {f:order_number}\nPicked by: {f:picked_by}\nLines: {f:lines}\nUnits: {f:units}\nPick accuracy checked: {f:pick_accuracy_ok}' + FOOT}),
    'send_damaged_stock_claims': ('Send: damaged stock claim', {
        'subject': 'Your damaged stock claim with {company}',
        'body': 'Hello {name},\n\nHere are the details of the damaged stock claim:\n\nClient: {f:client}\nCause: {f:cause}\nClaim date: {f:claim_date}\nClaim value: {f:claim_value}\nAccepted: {f:accepted}\n\nPhotos and the damage report are on file if you need them.' + FOOT}),
    'send_sla_performance': ('Send: weekly service levels', {
        'subject': 'Your weekly service levels from {company}',
        'body': 'Hello {name},\n\nHere is how we did against your service levels this week:\n\nClient: {f:client}\nWeek ending: {f:week_ending}\nOrders due: {f:orders_due}\nOrders on time: {f:orders_on_time}\nErrors: {f:errors}\n\nWe are happy to go through any late or wrong orders with you.' + FOOT}),
    'send_storage_billing': ('Send: storage billing', {
        'subject': 'Your storage and handling charges for {f:billing_month}',
        'body': 'Hello {name},\n\nHere is how your storage and handling charges were worked out:\n\nClient: {f:client}\nBilling month: {f:billing_month}\nPallet days: {f:pallet_days}\nRate per pallet day: {f:rate_per_pallet_day}\nHandling charges: {f:handling_charges}' + FOOT}),
    'trade_welcome': ('Welcome, in your words', {
        'subject': 'Hand over the warehouse, keep control of the service',
        'body': 'Hello {name},\n\nWe work with growing businesses that want to stop running their own warehouse. Shared space, picking and delivery, priced on what you use.\n\nWhat you get with us:\n- Pay per pallet and per order for shared space and staff.\n- Room for peaks, with space and staff that grow with your season.\n- B2B pallets and B2C parcels from one site.\n- Your stock and orders visible online, live.\n\nReply any time with a question.\n\n{company}'}),
    'pack_message': ('Receipt confirmed', {'body': '{company}: we received {units} units for {client}. Discrepancies: {issues}. Stock is now available to pick.'}),
}
