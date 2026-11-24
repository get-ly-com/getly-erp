V = dict(
    job='storage booking', jobs='pallet storage', client='client', clients='businesses looking for storage',
    ref='pallet or booking reference', inv_cover='pallet storage and handling for the period',
    pause_what='releasing stock from storage', check_what='your pallets on our system',
    team='warehouse team', agreement='storage agreement', change_what='pallet numbers or storage dates',
    thanks_line='We hope your pallets went in and came out as planned.',
    welcome_line='Book each delivery into the warehouse with us in advance so we can have a bay ready. You can check your pallets and stock online at any time.',
    win_what='pallet storage', win_line='If you have overflow or seasonal stock coming, we can hold pallet space for you.',
    pitch_line='offers pallet storage by the week for overflow, seasonal stock and new product lines, with no long lease.',
    follow_what='extra pallet space', delivery='delivery from storage', news_subject='Warehouse news',
    quote_vars='pallet numbers or storage dates', quote_line='It is based on the pallet numbers and dates you gave us.',
    booking='delivery slot', remind_line='Please make sure the delivery note shows your booking reference.',
    two_h_line='Please quote your booking reference at the gate.',
    visit='warehouse visit', cancel_line='Please book collection of any pallets still in storage before then.',
    service_noun='storage', plan_line='Your storage charges on future invoices will follow this plan.',
)

O = {
    'trade_faq': ('Answers to common questions', {'replies': [
        'What can you store? We accept [your accepted goods]. Some items need special storage, so please check with us first.',
        'Is there a minimum term? Our minimum term is [your minimum term].',
        'How do I get stock out? Book a collection with us, or ask us to deliver it.',
        'Is my stock insured? It is covered under [your insurance terms]. You may also want your own cover.',
        'Where is the warehouse? We are at [your location].']}),
    'trade_welcome': ('Welcome, in your words', {
        'subject': 'Pallet space when you need it, without a long lease',
        'body': 'Hello {name},\n\nWe store pallets for businesses that need room for overflow, seasonal stock or a new product line. You pay per pallet per week, and move stock in and out when you need.\n\nWhat you get with us:\n- Per-pallet pricing by the week, not a whole building.\n- Deliveries and collections booked when you need them.\n- A secure, insured site: [your security measures], with cover under [your insurance terms].\n- Your pallets and stock visible online.\n\nReply any time with a question.\n\n{company}'}),
    'pack_message': ('Receipt confirmed', {'body': '{company}: we received {units} units for {client} into storage. Discrepancies: {issues}.'}),
}
