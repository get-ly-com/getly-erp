V = dict(
    job='inbound shipment', jobs='inbound supplier deliveries', client='client', clients='manufacturers and retailers',
    ref='PO number', inv_cover='supplier collections, consolidation and inbound management for the period',
    pause_what='supplier collections for you', check_what='that purchase order with the supplier',
    team='inbound team', agreement='inbound logistics agreement', change_what='suppliers, volumes or delivery sites',
    thanks_line='We hope your supplier orders arrived complete and on the day you planned.',
    welcome_line='Send us your open purchase orders and supplier contacts, and we will start confirming ready dates and planning collections.',
    win_what='your inbound supplier deliveries', win_line='If supplier orders are arriving late or short again, we can take the follow-up off your hands.',
    pitch_line='manages supplier follow-up, collections and consolidation for manufacturers and retailers, so inbound orders arrive complete and on plan.',
    follow_what='your inbound supplier deliveries', delivery='inbound delivery', news_subject='Inbound logistics news',
    quote_vars='supplier count, volumes or delivery sites', quote_line='It is based on the supplier count and volumes you gave us.',
    booking='supplier collection', remind_line='Please make sure the supplier has the goods ready and labelled with the PO number.',
    two_h_line='The goods should be ready and labelled with the PO number.',
    visit='supplier visit', cancel_line='We will hand over open purchase orders and supplier contacts before then.',
    service_noun='inbound management', plan_line='Your inbound management charges on future invoices will follow this plan.',
    welcome_tail='You will see inbound status for every purchase order.', win_tail='If you have supplier orders coming up, reply and we will take a look.',
)

FOOT = '\n\nIf anything here is wrong, reply to this email and we will correct it.\n\n{company}'
O = {
    'trade_faq': ('Answers to common questions', {'replies': [
        'Do you contact our suppliers? Yes, if you want us to, under rules we agree with you.',
        'Can you work with our ERP? Yes. We can use purchase order data exported from your system.',
        'Which regions do you cover? We cover [your service area].',
        'How is it priced? Per shipment, per order or as a managed fee.',
        'How soon can we start? It depends on how many suppliers you have. We give you a plan after the review.']}),
    'send_inbound_freight_costs': ('Send: inbound freight costs', {
        'subject': 'Landed cost for PO {f:po_number}',
        'body': 'Hello {name},\n\nHere are the inbound freight costs for your purchase order:\n\nPO number: {f:po_number}\nFreight cost: {f:freight_cost}\nDuty: {f:duty}\nInsurance: {f:insurance}\nLanded cost per unit: {f:landed_cost_per_unit}' + FOOT}),
    'send_inbound_purchase_order_tracking': ('Send: purchase order tracking', {
        'subject': 'PO {f:po_number}: inbound status',
        'body': 'Hello {name},\n\nHere is the latest on your purchase order:\n\nPO number: {f:po_number}\nSupplier: {f:supplier}\nPromised date: {f:promised_date}\nUnits ordered: {f:units_ordered}\nUnits shipped: {f:units_shipped}\n\nWe will chase the supplier if anything is short or late.' + FOOT}),
    'send_return_to_vendor': ('Send: return to vendor', {
        'subject': 'Return to {f:supplier} against PO {f:po}',
        'body': 'Hello {name},\n\nHere are the details of goods returned to your supplier:\n\nSupplier: {f:supplier}\nDate returned: {f:returned}\nPurchase order: {f:po}\nReason: {f:reason}\nUnits returned: {f:units}\nDebit note value: {f:debit_note}' + FOOT}),
    'send_supplier_and_carrier_agreements': ('Send: supplier or carrier agreement', {
        'subject': 'Your agreement with {f:client}',
        'body': 'Hello {name},\n\nHere is a summary of the supplier or carrier agreement we hold on file:\n\nSupplier: {f:client}\nAgreement type: {f:agreement_type}\nAnnual value: {f:annual_value}\nEffective from: {f:effective_from}\nEnd date: {f:ends_on}\nTermination notice: {f:termination_notice}\nLegal reviewed: {f:legal_reviewed}\nKey terms: {f:key_terms}' + FOOT}),
    'send_supplier_delivery_performance': ('Send: supplier delivery performance', {
        'subject': 'On time and in full: {f:supplier}, {f:month}',
        'body': 'Hello {name},\n\nHere is how this supplier delivered for you this month:\n\nSupplier: {f:supplier}\nMonth: {f:month}\nDeliveries: {f:deliveries}\nOn time: {f:on_time}\nIn full: {f:in_full}\n\nTell us if you want us to raise this with the supplier.' + FOOT}),
    'send_supplier_pickup_schedules': ('Send: supplier collection', {
        'subject': 'Collection from {f:supplier} on {f:pickup_date}',
        'body': 'Hello {name},\n\nHere are the details of the supplier collection:\n\nSupplier: {f:supplier}\nMilk run: {f:milk_run}\nCollection date: {f:pickup_date}\nPallets: {f:pallets}\nCollected: {f:collected}' + FOOT}),
    'send_supplier_quality_rejections': ('Send: quality rejection', {
        'subject': 'Goods rejected on PO {f:po_number}',
        'body': 'Hello {name},\n\nSome goods on your purchase order failed the quality check:\n\nPO number: {f:po_number}\nReason: {f:reason}\nReject date: {f:reject_date}\nUnits rejected: {f:units_rejected}\nDebit note raised: {f:debit_note_raised}\n\nTell us whether you want replacements chased or the goods returned.' + FOOT}),
    'trade_welcome': ('Welcome, in your words', {
        'subject': 'Supplier orders arriving complete, on the planned day',
        'body': 'Hello {name},\n\nWe work with manufacturers and retailers buying from many suppliers. We manage collections, consolidation and supplier follow-up so your inbound arrives on plan.\n\nWhat you get with us:\n- Ready dates confirmed and suppliers chased for you.\n- Supplier collections scheduled to fill vehicles.\n- Small supplier orders combined into fewer deliveries.\n- Inbound status for every purchase order.\n\nReply any time with a question.\n\n{company}'}),
    'pack_message': ('Receipt confirmed', {'body': '{company}: we received {units} units for {client} from the supplier. Discrepancies: {issues}.'}),
}
