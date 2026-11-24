V = dict(
    job='chilled shipment', jobs='chilled and frozen goods', client='client', clients='food producers, distributors and pharma suppliers',
    ref='consignment or batch number', inv_cover='temperature-controlled storage and transport for the period',
    pause_what='new collections and storage intake for you', check_what='the temperature records for that consignment',
    team='cold chain team', agreement='cold chain agreement', change_what='products, temperature ranges or volumes',
    thanks_line='We hope it arrived in range, with the records you need.',
    welcome_line='Before your first load, we will agree your temperature ranges and what we do if a reading goes out of range. Temperature records for each shipment are shared with you.',
    win_what='your chilled or frozen goods', win_line='If you have a seasonal peak or a new product line coming, we can plan space and vehicles for it.',
    pitch_line='stores and moves chilled and frozen goods for food producers, distributors and pharma suppliers, with temperatures logged all the way.',
    follow_what='cold chain storage and transport', delivery='chilled delivery', news_subject='Cold chain news',
    quote_vars='products, temperature ranges or volumes', quote_line='It is based on the temperature ranges and volumes you gave us.',
    booking='collection', remind_line='Please have the goods at the right temperature and ready to load.',
    two_h_line='Please have the goods ready at the right temperature.',
    visit='site visit', cancel_line='Please arrange collection of any product still in our cold store before then.',
    service_noun='cold storage and transport', plan_line='Your storage and transport rates on future invoices will follow this plan.',
)

FOOT = '\n\nIf anything here is wrong, reply to this email and we will correct it.\n\n{company}'
O = {
    'trade_faq': ('Answers to common questions', {'replies': [
        'Which temperature ranges do you handle? We handle [your temperature ranges].',
        'Do you handle pharma? Yes, where [your licences] allow. Tell us about your product and we will confirm.',
        'What happens if a reading goes out of range? We follow the procedure we agreed with you and tell you straight away.',
        'Which areas do you cover? We cover [your service area].',
        'How are your rates set? By pallet, by trip or by storage space. The proposal sets it all out.']}),
    'send_cold_chain_customer_agreements': ('Send: cold chain agreement', {
        'subject': 'Your cold chain agreement with {company}',
        'body': 'Hello {name},\n\nHere is a summary of your cold chain agreement with us:\n\nCustomer: {f:party}\nAgreement type: {f:agreement_type}\nTotal value: {f:total_value}\nCommenced: {f:commenced}\nExpiry date: {f:expires_on}\nTermination notice: {f:termination_notice}\nSigned copy held: {f:signed_copy}\nKey terms: {f:key_terms}' + FOOT}),
    'send_cold_chain_product_holds': ('Send: product hold or quarantine', {
        'subject': 'Batch {f:batch_number} placed on hold',
        'body': 'Hello {name},\n\nWe have placed some of your product on hold:\n\nBatch number: {f:batch_number}\nReason: {f:reason}\nHold date: {f:hold_date}\nUnits held: {f:units_held}\nReleased: {f:released}\n\nThe product stays in quarantine until you tell us how you want it handled.' + FOOT}),
    'send_data_logger_downloads': ('Send: data logger record', {
        'subject': 'Temperature record for shipment {f:shipment}',
        'body': 'Hello {name},\n\nHere is the data logger record for your shipment:\n\nLogger serial: {f:logger_serial}\nShipment: {f:shipment}\nReadings: {f:readings}\nLowest temperature (C): {f:min_temp_c}\nHighest temperature (C): {f:max_temp_c}\n\nThe full download is on file if your auditors need it.' + FOOT}),
    'send_product_loss_claims': ('Send: product loss claim', {
        'subject': 'Your product loss claim for {f:reference}',
        'body': 'Hello {name},\n\nHere are the details of your product loss claim:\n\nCustomer: {f:customer}\nDate lodged: {f:lodged}\nConsignment reference: {f:reference}\nClaim type: {f:type}\nAmount claimed: {f:claim_amount}\nOutcome: {f:outcome}' + FOOT}),
    'send_temperature_excursions': ('Send: temperature excursion', {
        'subject': 'Temperature excursion on shipment {f:shipment}',
        'body': 'Hello {name},\n\nOne of your shipments went outside its temperature range. Here is what we recorded:\n\nShipment: {f:shipment}\nRoot cause: {f:root_cause}\nHighest temperature (C): {f:highest_temp_c}\nMinutes out of range: {f:minutes_out_of_range}\nProduct quarantined: {f:product_quarantined}\n\nPlease tell us how you want the product handled. We will not release it until you do.' + FOOT}),
    'trade_welcome': ('Welcome, in your words', {
        'subject': 'Right temperature from dock to door, with records',
        'body': 'Hello {name},\n\nWe work with food producers, distributors and pharma suppliers. We store and move chilled and frozen goods, with temperatures logged all the way.\n\nWhat you get with us:\n- Storage and vehicles monitored end to end with [your monitoring method], shared with you.\n- Chilled, frozen and controlled ambient zones and vehicles set for your products.\n- Our team alerted if a reading drifts, so we can act on it.\n- Temperature and hand-over records kept for each shipment for [your retention period].\n\nReply any time with a question.\n\n{company}'}),
    'pack_message': ('Receipt confirmed', {'body': '{company}: we received {units} units for {client} into cold store. Discrepancies: {issues}.'}),
}
