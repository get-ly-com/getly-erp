V = dict(
    job='store delivery', jobs='store and trade deliveries', client='client', clients='brands, wholesalers and retailers',
    ref='order or appointment number', inv_cover='receiving, store picking and delivery for the period',
    pause_what='dispatching store and trade orders for you', check_what='the load and dock booking',
    team='distribution centre team', agreement='distribution agreement', change_what='store list, volumes or delivery windows',
    thanks_line='We hope every store got its delivery on its slot.',
    welcome_line='Send us each retailer\'s delivery rules and booking details so we can pick, label and book slots to them from day one.',
    win_what='store or trade deliveries', win_line='If you have promotions or a peak coming, tell us early and we can plan staff and space.',
    pitch_line='receives, picks and delivers for brands, wholesalers and retailers supplying stores, on the delivery slots your customers set.',
    follow_what='supplying your stores from one hub', delivery='store delivery', news_subject='Distribution centre news',
    quote_vars='store list, volumes or delivery windows', quote_line='It is based on the pallet, case and order volumes you gave us.',
    booking='dock appointment', remind_line='Please make sure the driver has the appointment number and arrives on time for the slot.',
    two_h_line='Please make sure the driver has the appointment number.',
    visit='site visit', cancel_line='We will agree the last dispatch date and the return of any stock still on site.',
    service_noun='delivery service', plan_line='Your handling and delivery rates on future invoices will follow this plan.',
    welcome_tail='Every store delivery gets proof of delivery.', win_tail='If you have loads coming up, reply and we will take a look.',
)

FOOT = '\n\nIf anything here is wrong, reply to this email and we will correct it.\n\n{company}'
O = {
    'trade_faq': ('Answers to common questions', {'replies': [
        'Which retailers do you deliver to? We work to retailer requirements across [your service area].',
        'Can you handle promotions and peaks? Yes. Give us notice so we can plan staff and space.',
        'How is it priced? Per pallet, per case or per order. Your quote sets it out.',
        'Where is the distribution centre? We are at [your location].',
        'How soon can we start? It depends on volume and setup. Your quote gives a start date.']}),
    'send_dock_door_scheduling': ('Send: dock appointment', {
        'subject': 'Dock appointment {f:appointment_number} at {company}',
        'body': 'Hello {name},\n\nHere are the details of your dock appointment:\n\nAppointment number: {f:appointment_number}\nArrival time: {f:arrival_time}\nDirection: {f:direction}\nDock door: {f:dock_door}\nPallets: {f:pallets}\n\nPlease make sure the driver quotes the appointment number at the gate.' + FOOT}),
    'send_store_replenishment_loads': ('Send: store replenishment load', {
        'subject': 'Replenishment load for {f:store}',
        'body': 'Hello {name},\n\nHere are the details of the replenishment load for your store:\n\nStore: {f:store}\nTemperature zone: {f:temperature_zone}\nDispatch date: {f:dispatch_date}\nRoll cages: {f:roll_cages}\nPallets: {f:pallets}' + FOOT}),
    'trade_welcome': ('Welcome, in your words', {
        'subject': 'Every store stocked from one hub, on its slot',
        'body': 'Hello {name},\n\nWe work with brands, wholesalers and retailers that supply stores or trade customers. We receive, pick for each store and deliver on the windows your customers set.\n\nWhat you get with us:\n- Orders picked and labelled to each retailer\'s rules.\n- Delivery slots booked and met, as your customers set them.\n- Fast-moving lines cross-docked straight from inbound to outbound.\n- Live stock and order status for your team.\n\nReply any time with a question.\n\n{company}'}),
    'pack_message': ('Receipt confirmed', {'body': '{company}: we received {units} units for {client} at the distribution centre. Discrepancies: {issues}.'}),
}
