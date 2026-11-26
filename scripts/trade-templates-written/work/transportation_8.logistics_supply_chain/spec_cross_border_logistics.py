V = dict(
    job='border load', jobs='cross-border loads', client='shipper', clients='exporters and importers',
    ref='load or booking reference', inv_cover='transport and border clearance for your loads, with any duties shown separately',
    pause_what='new bookings for you', check_what='where the load is at the border',
    team='cross-border team', agreement='transport agreement', change_what='lanes, volumes or goods',
    thanks_line='We hope it crossed and cleared as planned.',
    welcome_line='For each load, send us the commercial invoice, packing list and any certificates. We check them before the truck leaves so the load does not wait at the border.',
    win_what='a cross-border load', win_line='Rules at the border change often, so it is worth a quick document check before your next load.',
    pitch_line='plans transport and customs together for exporters and importers moving goods between neighbouring countries.',
    follow_what='your cross-border loads', delivery='delivery', news_subject='Border news',
    quote_vars='lanes, volumes or goods', quote_line='Duties and taxes are set by the authorities and are not part of our price.',
    booking='load collection', remind_line='Please have the invoice, packing list and certificates ready for the driver.',
    two_h_line='Please have the export documents ready for the driver.',
    visit='', cancel_line='', service_noun='', plan_line='',
    welcome_tail='You will get an update when the load crosses and when it clears.', win_tail='If you have loads coming up, reply and we will take a look.',
)

FOOT = '\n\nIf anything here is wrong, reply to this email and we will correct it.\n\n{company}'
O = {
    'trade_faq': ('Answers to common questions', {'replies': [
        'Which countries do you cover? We run [your lanes].',
        'Are duties included? No. Duties and taxes are set by the authorities and shown separately.',
        'How long does the border take? It varies by crossing and season. We give you a planned transit time.',
        'Do you take part loads? Yes. We run groupage and full loads.',
        'What documents do I need? It depends on the goods. We send you a list for your load.']}),
    'send_certificates_of_origin': ('Send: certificate of origin', {
        'subject': 'Certificate of origin {f:certificate_number}',
        'body': 'Hello {name},\n\nHere are the details of the certificate of origin for your goods:\n\nCertificate number: {f:certificate_number}\nTrade agreement: {f:trade_agreement}\nIssued on: {f:issued_on}\nGoods value: {f:goods_value}\n\nPlease keep a copy with your export records.' + FOOT}),
    'send_sanctions_and_export_screening': ('Send: export screening result', {
        'subject': 'Export screening for {f:party_name}',
        'body': 'Hello {name},\n\nWe screened a party on your load against the sanctions and export lists:\n\nParty: {f:party_name}\nList: {f:list}\nScreen date: {f:screen_date}\nMatches: {f:matches}\nCleared: {f:cleared}\n\nWe will not move the load until any match is resolved.' + FOOT}),
    'send_transit_bonds': ('Send: transit bond', {
        'subject': 'Transit bond {f:bond_number}',
        'body': 'Hello {name},\n\nHere are the details of the transit bond for your load:\n\nBond number: {f:bond_number}\nEntry date: {f:entry_date}\nExit date: {f:exit_date}\nBond value: {f:bond_value}\nAcquitted: {f:acquitted}' + FOOT}),
    'send_transit_permits': ('Send: transit permit', {
        'subject': 'Transit permit {f:permit_number} for {f:country}',
        'body': 'Hello {name},\n\nHere are the details of the transit permit we hold for your loads:\n\nPermit number: {f:permit_number}\nCountry: {f:country}\nValid until: {f:valid_until}\nTrips allowed: {f:trips_allowed}\nTrips used: {f:trips_used}' + FOOT}),
    'trade_welcome': ('Welcome, in your words', {
        'subject': 'Your goods across the border without the queue',
        'body': 'Hello {name},\n\nWe work with exporters and importers moving goods between neighbouring countries. We plan transport and customs together, so your load does not wait at the border.\n\nWhat you get with us:\n- The truck and the declarations planned in one booking.\n- Invoices, packing lists and certificates checked before the load leaves.\n- Regular services on [your lanes].\n- Updates when the load crosses and when it clears.\n\nReply any time with a question.\n\n{company}'}),
    'pack_message': ('Shipment update', {'body': '{company}: container {container} departed {port}. ETA {eta}. We will update you at the border.'}),
}
