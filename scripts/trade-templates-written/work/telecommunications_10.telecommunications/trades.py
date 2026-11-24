from write import run, E, S, C, details

FIX = 'If anything here is wrong, reply to this email and we will correct it.'

def welcome_mail(title, subject, intro, bullets, close):
    return E(title, subject, 'Hello {name},\n\n' + intro + '\n\n' + '\n'.join('- ' + b for b in bullets) + '\n\n' + close + '\n\n{company}')

T = {}

T['mobile_network_operators'] = (dict(
    cust='subscriber', svc='mobile service', inv='your mobile lines and usage', pause='suspend outgoing service on the account',
    ref='mobile number or account number', outage='{company}: there is a network fault affecting mobile service in your area. We expect service back by {time}. Sorry for the disruption.',
    agreement='mobile contract', renew_tip='It is a good time to check your plan, data allowance and handsets.',
    review='getting connected', job='Connection', job_l='new connection', welcome_tip='Keep your SIM details and account number somewhere safe.',
    lead='businesses giving phones to their staff', lead_topic='mobile plans for your team', offer_on='lines',
    quote_adj='the number of lines or data you need', quote_for='your mobile lines', visit='store appointment',
    visit_tip='Please bring photo ID and your account number.', missed='we did not see you in store', recall_why='Your handset or plan may be due for an upgrade.',
    cancel_extra=', and any number you have not ported away will be released after that',
    bill='{company}: your mobile bill of {amount} is ready. Pay by {due_date} to keep your lines connected.'), {
    'trade_faq': C('Answers to common questions', [
        'Can we keep our numbers? Yes, we can port your existing numbers across.',
        'How does roaming work? Roaming is [your roaming terms].',
        'How long is the contract? [your contract terms].',
        'Will we get signal where we work? Check [your coverage map] for your postcode.']),
    'send_handset_returns_repairs': E('Send: handset return or repair', 'Your handset return details from {company}', details(
        'Here are the details of the handset you returned to us:', ['IMEI: {f:imei}', 'Model: {f:model}', 'Reason: {f:reason}', 'Date returned: {f:returned}', 'Units: {f:units_returned}', 'Under warranty: {f:under_warranty}'],
        'We will let you know once it has been assessed. ' + FIX)),
    'send_lawful_intercept_requests': E('Send: lawful intercept request record', 'Lawful intercept request record from {company}', details(
        'Here is our record of the lawful intercept request:', ['Warrant reference: {f:warrant_ref}', 'Requesting agency: {f:agency}', 'Start: {f:start}', 'End: {f:end}', 'Targets: {f:targets}', 'Legal approval: {f:approved}'],
        'Please check it against your warrant. If any detail differs, reply and our compliance team will review it.')),
    'send_number_porting': E('Send: number porting update', 'Your number porting update from {company}', details(
        'Here is where your number port stands:', ['Mobile number: {f:msisdn}', 'Donor operator: {f:donor_operator}', 'Port direction: {f:port_direction}', 'Status: {f:status}', 'Port date: {f:port_date}', 'Lines: {f:lines}'],
        'On the port date your old SIM will stop working and the new one will take over. ' + FIX)),
    'send_sim_activations': E('Send: SIM activation details', 'Your SIM is active with {company}', details(
        'Your SIM has been set up. Here are the details:', ['Mobile number: {f:msisdn}', 'SIM number (ICCID): {f:iccid}', 'Plan: {f:plan}', 'Activated: {f:activated}', 'Activation fee: {f:activation_fee}', 'ID checked: {f:kyc_verified}'],
        'Restart your phone if it does not show signal straight away. ' + FIX)),
    'send_subscriber_data_requests': E('Send: data request update', 'Your data request with {company}', details(
        'Here is the status of your request about your personal data:', ['Subscriber or mobile number: {f:subscriber}', 'Request type: {f:request_type}', 'Received: {f:received_on}', 'Respond by: {f:respond_by}', 'Days to close: {f:days_to_close}', 'Identity verified: {f:identity_checked}', 'Closed: {f:closed}', 'Received via: {f:channel}'],
        FIX)),
    'send_subscriber_marketing_opt_ins': E('Send: marketing consent record', 'Your marketing preferences with {company}', details(
        'Here is the marketing consent we hold for your number:', ['Mobile number: {f:msisdn}', 'Consent for: {f:consent_type}', 'Date given: {f:signed_on}', 'Records covered: {f:records_covered}', 'Valid until: {f:expires_on}', 'Opted out since: {f:withdrawn}', 'Captured by: {f:method}', 'Confirmed by reply SMS: {f:double_opt_in}'],
        'You can change this at any time by replying to this email.')),
    'trade_welcome': welcome_mail('Welcome, in your words', 'One mobile plan for your whole team',
        'Thanks for getting in touch. We look after businesses that give phones to their staff, and we can quote for your team with no obligation.',
        ['Shared data: one pool of data for everyone on the account.', 'Spending caps: set limits per user so there are no surprise bills.', 'Easy user changes: add, move or suspend SIMs from [your business portal].', 'Handsets: buy or lease phones with the plan.'],
        'Reply with how many lines you need and we will send a quote.'),
})

T['fixed_line_operators'] = (dict(
    cust='customer', svc='phone line', inv='your line rental and calls', pause='restrict outgoing calls on your lines',
    ref='account number or phone number', outage='{company}: there is a line fault at the local exchange affecting your area. We expect service back by {time}.',
    agreement='line contract', renew_tip='It is a good time to check your lines, call plan and any analogue lines due to move to digital.',
    review='your line installation', job='Installation', job_l='line installation', welcome_tip='Keep your account number handy for reporting faults.',
    lead='businesses running landlines and phone systems', lead_topic='your business lines', offer_on='lines',
    quote_adj='the number of lines or your phone system', quote_for='your business lines', visit='engineer visit',
    visit_tip='Please make sure the engineer can reach your master socket or comms cabinet.', missed='the engineer could not get access',
    recall_why='Your lines or phone system may be due for a check.', cancel_extra='',
    bill='{company}: your phone bill of {amount} is ready. Pay by {due_date} to keep your lines connected.'), {
    'trade_faq': C('Answers to common questions', [
        'What happens with the analogue switch-off? We go through your options for moving each line to digital.',
        'Will we lose calls while you switch us? We plan the switch to keep downtime as short as possible.',
        'What do lines cost? [your line prices].',
        'Is there a contract? [your contract terms].']),
    'send_customer_data_and_privacy_requests': E('Send: privacy request update', 'Your privacy request with {company}', details(
        'Here is the status of your request about your personal data:', ['Account holder: {f:account}', 'Request type: {f:request_type}', 'Request date: {f:request_date}', 'Respond by: {f:respond_by}', 'Days to close: {f:days_to_close}', 'Identity verified: {f:identity_checked}', 'Responded: {f:closed}', 'Outcome: {f:outcome}'], FIX)),
    'send_fault_tickets': E('Send: fault report', 'Your line fault report from {company}', details(
        'Here is the report on the fault on your line:', ['Circuit ID: {f:circuit_id}', 'Fault type: {f:fault_type}', 'Cause: {f:cause}', 'Cleared: {f:cleared}', 'Hours to repair: {f:hours_to_repair}'],
        'If the line drops again, reply with the circuit ID and we will reopen the ticket.')),
    'send_line_installations': E('Send: line installation details', 'Your line installation details from {company}', details(
        'Here are the details of your new line installation:', ['Service address: {f:service_address}', 'Line type: {f:line_type}', 'Exchange: {f:exchange}', 'Install date: {f:install_date}', 'Lines: {f:lines}', 'Jumpered at exchange: {f:jumpered}'], FIX)),
    'send_router_returns': E('Send: router or handset return', 'Your equipment return from {company}', details(
        'Here are the details of the equipment you sent back:', ['Serial: {f:serial}', 'Device: {f:device}', 'Reason: {f:reason}', 'Date returned: {f:returned}', 'Units: {f:units_returned}'], FIX)),
    'trade_welcome': welcome_mail('Welcome, in your words', 'Keep your business on the numbers people know',
        'Thanks for getting in touch. We look after businesses with landlines, switchboards and phone systems. We can quote for your lines and you keep your numbers.',
        ['Keep your numbers: we port your existing numbers to the new service.', 'Lines for your phone system: SIP trunks or lines that work with your current setup.', 'Clear monthly bills: line rental and calls set out simply.', 'Fault support: repairs reported and tracked through [your support process].'],
        'Reply with how many lines you have today and we will send a quote.'),
})

T['internet_service_providers'] = (dict(
    cust='customer', svc='internet service', inv='your internet service', pause='slow or suspend your internet service',
    ref='account number', outage='{company}: there is a fault affecting internet service in your area. We expect it back by {time}. No need to restart your router again.',
    agreement='internet contract', renew_tip='It is a good time to check your speed and whether your plan still fits how you use it.',
    review='your installation and setup', job='Installation', job_l='internet installation', welcome_tip='Your Wi-Fi name and password are on the back of the router.',
    lead='homes and small businesses', lead_topic='internet for your premises', offer_on='plan',
    quote_adj='the speed or address', quote_for='your internet service', visit='installation visit',
    visit_tip='An adult needs to be at home, and please clear space near where the router will go.', missed='nobody was in when our installer called',
    recall_why='Your router or plan may be due for a check.', cancel_extra='. Please return the router as described in your contract',
    bill='{company}: your internet bill of {amount} is ready. Pay by {due_date} to stay online.'), {
    'trade_faq': C('Answers to common questions', [
        'How much is it? Plans start at [your starting price].',
        'Is there a contract? [your contract terms].',
        'How soon can you install? Usually [your installation lead time].',
        'What if my internet is slow? Contact support and we will test your line and router.']),
    'send_abuse_reports': E('Send: abuse report notice', 'Abuse report on your connection from {company}', details(
        'We received an abuse report linked to your connection:', ['Ticket: {f:ticket}', 'Type: {f:type}', 'IP address: {f:ip_address}', 'Action taken: {f:action}', 'Reports received: {f:reports}'],
        'Please check your devices for anything unusual. If you think this is a mistake, reply and we will review it.')),
    'send_cpe_returns': E('Send: router return or swap', 'Your router return details from {company}', details(
        'Here are the details of the router you sent back:', ['Serial: {f:serial}', 'Model: {f:model}', 'Reason: {f:reason}', 'Date returned: {f:returned}', 'Units: {f:units_returned}', 'Refurbished: {f:refurbished}'], FIX)),
    'send_data_retention_requests': E('Send: data retention request record', 'Data retention request record from {company}', details(
        'Here is our record of the data retention request:', ['Request reference: {f:request_ref}', 'Agency: {f:agency}', 'Received: {f:received}', 'Records disclosed: {f:records_disclosed}', 'Authorisation checked: {f:authorised}'],
        'If any detail differs from your records, reply and our compliance team will review it.')),
    'send_ip_address_allocations': E('Send: IP address allocation', 'Your IP address allocation from {company}', details(
        'Here are the IP addresses assigned to your account:', ['Prefix: {f:prefix}', 'Assignment: {f:assignment}', 'Assigned on: {f:assigned}', 'Addresses: {f:addresses}', 'Reverse DNS set: {f:rdns_set}'], FIX)),
    'send_subscriber_provisioning': E('Send: connection setup details', 'Your connection is set up with {company}', details(
        'Your internet connection has been set up. Here are the details:', ['Account no: {f:account_no}', 'Router serial: {f:router_serial}', 'Access type: {f:access}', 'IP type: {f:ip_type}', 'Activated: {f:activated}', 'Speed Mbps: {f:speed_mbps}'], FIX)),
    'send_subscriber_subject_access_requests': E('Send: subject access request update', 'Your data access request with {company}', details(
        'Here is the status of your request for the personal data we hold:', ['Account holder: {f:account_holder}', 'Request type: {f:request_type}', 'Request date: {f:request_date}', 'Respond by: {f:respond_by}', 'Days to close: {f:days_to_close}', 'Identity verified: {f:identity_checked}', 'Responded: {f:closed}', 'Connection logs included: {f:logs_included}'], FIX)),
    'send_support_cases': E('Send: support case summary', 'Your support case summary from {company}', details(
        'Here is a summary of your support case:', ['Account no: {f:account_no}', 'Issue: {f:issue}', 'Resolution: {f:resolution}', 'Closed: {f:closed}', 'Minutes on call: {f:minutes_on_call}'],
        'If the problem comes back, reply to this email and we will reopen the case.')),
    'trade_welcome': welcome_mail('Welcome, in your words', 'Internet that keeps up when everyone is online',
        'Thanks for getting in touch. We connect homes and small businesses in [your area]. Check your address and see the plans, with no commitment.',
        ['Plans in plain language: we help you choose by how you use the internet.', 'Prices you can see: the monthly price includes [your included extras].', 'Router set up: we supply and configure the router.', 'Support you can reach: help by [your support channels].'],
        'Reply with your address and we will tell you what is available.'),
})

T['fiber_broadband'] = (dict(
    cust='customer', svc='fibre broadband', inv='your fibre broadband', pause='suspend your fibre service',
    ref='account number or address', outage='{company}: a fibre fault is affecting broadband in your area. Our engineers are on it and we expect service back by {time}.',
    agreement='fibre broadband contract', renew_tip='It is a good time to check your package speed still suits your home or business.',
    review='your fibre installation', job='Installation', job_l='fibre installation', welcome_tip='Your Wi-Fi details are on the back of the router.',
    lead='homes and businesses on slow connections', lead_topic='full fibre at your address', offer_on='package',
    quote_adj='the address or package', quote_for='fibre broadband at your address', visit='fibre installation',
    visit_tip='An adult needs to be present, and the engineer will need access to where the line enters the building.', missed='nobody was there when our engineer arrived',
    recall_why='Your package or router may be due for a review.', cancel_extra='. Please return the router as set out in your contract',
    bill='{company}: your fibre bill of {amount} is ready. Pay by {due_date} to keep your broadband on.'), {
    'trade_faq': C('Answers to common questions', [
        'How much does it cost? Packages start at [your starting price]; installation is [your installation fee].',
        'Is there a contract? Contract length is [your contract terms].',
        'Do I need to be home for installation? Yes, an adult needs to be there for the visit.',
        'Can I keep my phone number? Ask us about [your voice options].']),
    'send_build_contractor_subcontracts': E('Send: build subcontract summary', 'Your build subcontract with {company}', details(
        'Here is a summary of your build subcontract with us:', ['Build contractor: {f:contractor}', 'Contract type: {f:contract_type}', 'Contract value: {f:contract_value}', 'Start date: {f:starts_on}', 'End date: {f:ends_on}', 'Key terms and service levels: {f:key_terms}', 'Notice period: {f:notice}', 'Rate card version: {f:rate_card}'], FIX)),
    'send_install_appointments': E('Send: installation appointment', 'Your fibre installation appointment with {company}', details(
        'Here are the details of your fibre installation appointment:', ['Address: {f:address}', 'Slot: {f:slot}', 'Appointment date: {f:booked_for}', 'Appointments: {f:appointments}', 'Survey needed first: {f:survey_needed}', 'Outcome: {f:outcome}'],
        'An adult needs to be home for the visit. ' + FIX)),
    'send_ont_installations': E('Send: fibre install record', 'Your fibre connection record from {company}', details(
        'Your fibre line is installed. Here is the record from the engineer:', ['Address: {f:address}', 'ONT serial: {f:ont_serial}', 'Splitter port: {f:splitter_port}', 'Installed: {f:installed}', 'Light level (Rx dBm): {f:rx_power_dbm}', 'Drop cable length m: {f:drop_length_m}'],
        'Please leave the ONT box powered on. ' + FIX)),
    'send_wayleave_agreements': E('Send: wayleave agreement', 'Your wayleave agreement with {company}', details(
        'Thank you for letting us run fibre across your property. Here are the agreement details:', ['Landowner: {f:landowner}', 'Property: {f:property}', 'Signed: {f:signed}', 'Payment: {f:payment}', 'Term years: {f:term_years}'], FIX)),
    'trade_welcome': welcome_mail('Welcome, in your words', 'Full fibre to your door',
        'Thanks for getting in touch. If your internet is slow or keeps dropping, check your address with us for free, with no commitment.',
        ['Fibre to your door: a fibre line all the way to your premises, not copper on the last stretch.', 'Upload speeds that keep up: send large files and run video calls at the same time.', 'Simple installation: an engineer fits the line and router in one visit where possible.', 'Local support: talk to [your support team] when you need help.'],
        'Reply with your address and we will check it.'),
})

T['satellite_communications'] = (dict(
    cust='customer', svc='satellite service', inv='your satellite airtime and equipment', pause='suspend airtime on your terminals',
    ref='terminal serial or account number', outage='{company}: a satellite network issue is affecting service in your region. We expect service back by {time}.',
    agreement='satellite service contract', renew_tip='It is a good time to check your data plan, terminals and any sites added since.',
    review='your terminal installation', job='Installation', job_l='terminal installation', welcome_tip='Keep your terminal serial handy for any support call.',
    lead='remote sites, vessels and teams on the move', lead_topic='satellite connectivity for your sites', offer_on='terminals and plans',
    quote_adj='the location, vessel or data use', quote_for='satellite connectivity', visit='terminal installation',
    visit_tip='Please make sure our installer can reach the roof or mounting point with a clear view of the sky.', missed='our installer could not get access to the site',
    recall_why='Your terminal may be due for a pointing check or maintenance visit.', cancel_extra='. We will explain how to return any leased terminals',
    bill='{company}: your satellite airtime bill of {amount} is ready. Pay by {due_date} to keep your terminals online.'), {
    'trade_faq': C('Answers to common questions', [
        'What does it cost? Equipment and plans: [your pricing].',
        'Does weather affect the signal? Heavy rain or snow can affect it; we explain what to expect at your site.',
        'How soon can you install? [your installation lead time].',
        'Can we use it on the move? Yes, with [your mobility options].']),
    'send_capacity_and_service_contracts': E('Send: capacity contract summary', 'Your capacity contract with {company}', details(
        'Here is a summary of your capacity and service contract:', ['Customer or reseller: {f:customer}', 'Contract type: {f:contract_type}', 'Annual value: {f:annual_value}', 'Start date: {f:starts_on}', 'End date: {f:ends_on}', 'Scope and service levels: {f:key_terms}', 'Notice period: {f:notice}', 'MHz contracted: {f:mhz_contracted}'], FIX)),
    'send_terminal_rma': E('Send: terminal return (RMA)', 'Your terminal return details from {company}', details(
        'Here are the details of the terminal part you returned:', ['Serial: {f:serial}', 'Part: {f:part}', 'Reason: {f:reason}', 'Date returned: {f:returned}', 'Units: {f:units_returned}', 'Replaced: {f:replaced}'], FIX)),
    'send_transponder_leases': E('Send: transponder lease', 'Your transponder lease with {company}', details(
        'Here are the details of your transponder lease:', ['Satellite: {f:satellite}', 'Transponder: {f:transponder}', 'Band: {f:band}', 'Lease start: {f:lease_start}', 'Lease end: {f:lease_end}', 'Bandwidth MHz: {f:bandwidth_mhz}'], FIX)),
    'send_vsat_terminals': E('Send: VSAT commissioning record', 'Your VSAT terminal record from {company}', details(
        'Your VSAT terminal is commissioned. Here is the record:', ['Site: {f:site}', 'Terminal serial: {f:terminal_serial}', 'Modem: {f:modem}', 'Commissioned: {f:commissioned}', 'Dish size m: {f:dish_size_m}', 'Cross-pol check done: {f:cross_pol_done}'],
        'Please do not move the dish, as it is pointed and tested. ' + FIX)),
    'trade_welcome': welcome_mail('Welcome, in your words', 'Stay connected at remote sites and on the move',
        'Thanks for getting in touch. We connect remote operations, vessels, events and backup links. Tell us where you are and we will quote.',
        ['Coverage check: we confirm service at your coordinates.', 'Equipment supplied: terminals and mounting suited to your site or vessel.', 'Plans by usage: data plans matched to how you work.', 'Backup option: automatic failover for sites that already have a main line.'],
        'Reply with your location and how you will use it.'),
})

T['5g_networks'] = (dict(
    cust='customer', svc='private 5G network', inv='your private 5G network', pause='pause managed support on your network',
    ref='site name or account number', outage='{company}: we are seeing a fault on your site network. Engineers are working on it and we expect service back by {time}.',
    agreement='managed 5G service agreement', renew_tip='It is a good time to review coverage, device numbers and service levels on site.',
    review='your 5G deployment', job='Deployment', job_l='5G deployment', welcome_tip='Your service levels and support contacts are in the summary.',
    lead='warehouses, ports, factories and campuses', lead_topic='private 5G for your site', offer_on='site',
    quote_adj='the coverage area or device count', quote_for='your private 5G network', visit='site survey',
    visit_tip='Please arrange site access and a safety induction for our radio engineer.', missed='our engineer could not get on site',
    recall_why='Your network may be due for a coverage and performance review.', cancel_extra='. We will agree the handover or removal of radios with you',
    bill='{company}: your managed 5G invoice of {amount} is ready. Pay by {due_date} to keep support running.'), {
    'trade_faq': C('Answers to common questions', [
        'Do we need a spectrum licence? It depends on your country and design; we explain [your spectrum options].',
        'Will our devices work? We check device compatibility during the site survey.',
        'How long does deployment take? Typically [your deployment time] after design approval.',
        'What does it cost? We quote after the survey, based on coverage and devices.']),
    'send_enterprise_slice_sla_performance': E('Send: slice service level report', 'Your network slice service report from {company}', details(
        'Here is how your network slice performed against its service level:', ['Enterprise customer: {f:enterprise}', 'Service level: {f:measure}', 'Period ending: {f:period_end}', 'Target: {f:target}', 'Achieved: {f:achieved}', 'Breached: {f:breached}', 'Service credit owed: {f:service_credit}', 'Slice: {f:slice}'],
        'If you read the figures differently, reply and we will go through them with you.')),
    'send_network_slices': E('Send: network slice details', 'Your network slice details from {company}', details(
        'Here are the details of the network slice set up for you:', ['Slice name: {f:slice_name}', 'Slice type: {f:slice_type}', 'Activated: {f:activated}', 'Throughput Mbps: {f:throughput_mbps}', 'Latency target ms: {f:latency_target_ms}'], FIX)),
    'send_private_network_deployments': E('Send: private network deployment', 'Your private 5G deployment details from {company}', details(
        'Here is where your private 5G deployment stands:', ['Campus: {f:campus}', 'Spectrum: {f:spectrum}', 'Go live: {f:go_live}', 'Radios: {f:radios}', 'Devices: {f:devices}'], FIX)),
    'trade_welcome': welcome_mail('Welcome, in your words', 'Reliable coverage for every machine on site',
        'Thanks for getting in touch. We build private 5G for sites where Wi-Fi keeps dropping out. It starts with a site assessment, no obligation.',
        ['Coverage where you work: radio planned around racking, metal and outdoor areas.', 'Room for many devices: sensors, scanners and cameras on one managed network.', 'Traffic kept on site: private network options keep your data on your premises.', 'Managed for you: monitoring and support under [your service levels].'],
        'Reply with your site address and what you need to connect.'),
})

T['6g_research'] = (dict(
    cust='partner', svc='research partnership', inv='your research partnership or testbed use', pause='pause testbed access for your team',
    ref='project or booking reference', outage='{company}: the testbed is down because of a fault. We expect it back by {time} and will tell you if your session moves.',
    agreement='research collaboration agreement', renew_tip='It is a good time to review project scope, milestones and testbed time.',
    review='working with our research team', job='Project', job_l='research project', welcome_tip='Your project lead and testbed rules are in the summary.',
    lead='operators, equipment makers and research groups', lead_topic='joint 6G research', offer_on='project',
    quote_adj='the scope or testbed time', quote_for='testbed time and research support', visit='testbed session',
    visit_tip='Please bring your test plan and make sure your team has completed lab induction.', missed='nobody from your team arrived at the lab',
    recall_why='Your project may be ready for its next round of experiments.', cancel_extra='. Data from your sessions will be handled as set out in the agreement',
    bill='{company}: your testbed invoice of {amount} is ready. Pay by {due_date} to keep your bookings active.'), {
    'trade_faq': C('Answers to common questions', [
        'Who can partner with you? Operators, vendors, universities and [your other partner types].',
        'How is IP handled? Under [your IP policy], agreed for each project before work starts.',
        'Do we need funding to take part? Not always; we talk through the options on a call.',
        'Can students join? Ask us about [your student programmes].']),
    'send_grant_funding': E('Send: grant funding summary', 'Grant funding summary from {company}', details(
        'Here is a summary of the grant funding for our joint work:', ['Funder: {f:funder}', 'Grant reference: {f:grant_ref}', 'Start: {f:start}', 'Report due: {f:report_due}', 'Amount awarded: {f:amount}'],
        'Please note the report date. ' + FIX)),
    'send_research_collaboration_agreements': E('Send: collaboration agreement summary', 'Your research collaboration agreement with {company}', details(
        'Here is a summary of our research collaboration agreement:', ['Partner organisation: {f:partner}', 'Contract type: {f:contract_type}', 'Funding value: {f:funding_value}', 'Effective from: {f:effective_from}', 'Renewal due: {f:renewal_due}', 'Scope and service levels: {f:key_terms}', 'Notice period: {f:notice}', 'Signed by both parties: {f:signed}'], FIX)),
    'send_testbed_bookings': E('Send: testbed booking', 'Your testbed booking with {company}', details(
        'Your testbed time is booked. Here are the details:', ['Testbed: {f:testbed}', 'Researcher: {f:researcher}', 'Purpose: {f:purpose}', 'Booked for: {f:booked_for}', 'Hours: {f:hours}'],
        'Please send your test plan before the session. ' + FIX)),
    'send_trial_participant_consent': E('Send: trial consent record', 'Your trial consent record from {company}', details(
        'Thank you for taking part in our trial. Here is the consent we hold for you:', ['Participant: {f:participant}', 'Consent for: {f:consent_type}', 'Consent date: {f:consented_on}', 'Sessions covered: {f:sessions_covered}', 'Review date: {f:review_on}', 'Consent withdrawn: {f:withdrawn}', 'How captured: {f:method}'],
        'You can withdraw at any time by replying to this email.')),
    'trade_welcome': welcome_mail('Welcome, in your words', 'Work with us on the research behind 6G',
        'Thanks for getting in touch. We work with operators, equipment makers and research groups. It starts with a conversation about shared topics, no commitment.',
        ['Testbed access: run experiments on [your testbed facilities].', 'Joint projects: shared work on topics like sub-THz radio, sensing and AI-native networks.', 'Clear IP terms: rights agreed before work starts.', 'Funding support: help with joint bids to [your funding programmes].'],
        'Reply with the topics you are working on and we will set up a call.'),
})

T['telecom_infrastructure'] = (dict(
    cust='client', svc='build programme', inv='work completed on your build', pause='pause further work on your build',
    ref='project or site reference', outage='{company}: a fault on our build is affecting service in your area. Crews are on site and we expect it fixed by {time}.',
    agreement='framework agreement', renew_tip='It is a good time to review rates, regions and the next phase of the rollout.',
    review='working with our build crews', job='Project', job_l='build project', welcome_tip='Your project manager and site safety contacts are in the summary.',
    lead='operators and developers planning fibre or site builds', lead_topic='your network rollout', offer_on='rollout',
    quote_adj='the scope, route length or site list', quote_for='your build scope', visit='site survey',
    visit_tip='Please arrange access and share any drawings or permits you already have.', missed='our surveyor could not get access to the site',
    recall_why='Your sites may be due for an inspection or maintenance visit.', cancel_extra='. Any work in progress will be closed out as set out in the contract',
    bill='{company}: your build invoice of {amount} is ready. Pay by {due_date} to keep the programme on schedule.'), {
    'trade_faq': C('Answers to common questions', [
        'Which regions do you cover? [your coverage regions].',
        'Do you handle permits? Yes, as part of the scope where agreed.',
        'How do you price work? By scope, route length or site: [your pricing model].',
        'What standards do you build to? Your specifications and [your applicable standards].']),
    'send_site_lease_and_access_agreements': E('Send: site lease and access summary', 'Your site lease and access agreement with {company}', details(
        'Here is a summary of the site lease and access agreement:', ['Landlord: {f:landlord}', 'Contract type: {f:contract_type}', 'Annual rent: {f:annual_rent}', 'Start date: {f:starts_on}', 'End date: {f:ends_on}', 'Key obligations: {f:key_terms}', 'Notice period: {f:notice}', 'Rent review date: {f:rent_review}'], FIX)),
    'trade_welcome': welcome_mail('Welcome, in your words', 'Get your network rollout built on schedule',
        'Thanks for getting in touch. We build fibre routes and sites for operators and developers. Send us your scope and we will put together a proposal.',
        ['Survey and design: routes and site designs ready for permits.', 'Permits handled: wayleaves and permissions managed with landowners and authorities.', 'Civil and install crews: trenching, ducting, cabling and installation.', 'As-built records: full documentation at handover.'],
        'Reply with your route or site list and we will be in touch.'),
})

T['tower_companies'] = (dict(
    cust='tenant', svc='site tenancy', inv='your tower and site tenancies', pause='suspend new site access requests for your teams',
    ref='tower ID', outage='{company}: there is a power or site fault at one of your tower sites. We expect it fixed by {time}.',
    agreement='tenancy agreement', renew_tip='It is a good time to review your equipment on site and any upgrades you plan.',
    review='working with our site team', job='Installation', job_l='site installation', welcome_tip='Site access requests go through [your operations team].',
    lead='operators and wireless providers planning coverage', lead_topic='tower sites for your coverage plans', offer_on='sites',
    quote_adj='the site list or equipment load', quote_for='space on our towers', visit='site access visit',
    visit_tip='Please make sure your climbers carry valid certificates and the access permit.', missed='nobody from your crew arrived on site',
    recall_why='Your equipment may be due for a structural or safety inspection.', cancel_extra='. Equipment removal will be arranged as set out in the agreement',
    bill='{company}: your site rent invoice of {amount} is ready. Pay by {due_date}.'), {
    'trade_faq': C('Answers to common questions', [
        'Where are your sites? See [your site map].',
        'What does leasing cost? Rent depends on the site and equipment load: [your pricing approach].',
        'How long are leases? [your lease terms].',
        'Can you build a new site for us? Ask about [your build-to-suit options].']),
    'send_climber_certifications': E('Send: climber certificate record', 'Climber certificate record from {company}', details(
        'Here is the certificate record we hold for this climber:', ['Climber: {f:climber}', 'Certificate: {f:certificate}', 'Expiry date: {f:expiry}', 'Training hours: {f:hours}'],
        'Climbers with expired certificates cannot be given site access. ' + FIX)),
    'send_ground_lease_payments': E('Send: ground lease payment', 'Your ground rent payment from {company}', details(
        'Here are the details of the ground lease payment for your land:', ['Landlord: {f:landlord}', 'Tower ID: {f:tower_id}', 'Paid on: {f:paid}', 'Amount paid: {f:amount}', 'Escalation (%): {f:escalation_pct}'], FIX)),
    'send_tenancy_agreements': E('Send: tenancy agreement summary', 'Your tower tenancy with {company}', details(
        'Here is a summary of your tenancy on our tower:', ['Tower ID: {f:tower_id}', 'Tenant operator: {f:tenant_operator}', 'Start: {f:start}', 'End: {f:end}', 'Monthly fee: {f:monthly_fee}', 'Antennas: {f:antennas}'], FIX)),
    'send_tenant_sla_performance': E('Send: tenant service level report', 'Your site service level report from {company}', details(
        'Here is how we performed against your service level:', ['Tenant operator: {f:tenant}', 'Service level: {f:measure}', 'Review date: {f:period_end}', 'Target: {f:target}', 'Achieved: {f:achieved}', 'Service level missed: {f:breached}', 'Service credit owed: {f:service_credit}', 'Root cause and fix: {f:root_cause}'],
        'If you read the figures differently, reply and we will go through them with you.')),
    'trade_welcome': welcome_mail('Welcome, in your words', 'Reach new areas faster from existing towers',
        'Thanks for getting in touch. We lease tower and rooftop space to operators and wireless providers. Send your target areas and we will show you the sites we have.',
        ['Sites near your targets: a list of towers and rooftops by location.', 'Structural checks: load assessments for your equipment.', 'Standard lease terms: clear, consistent terms across sites.', 'Access and maintenance: site access managed by [your operations team].'],
        'Reply with your search areas and we will send a site list.'),
})

T['network_equipment'] = (dict(
    cust='customer', svc='support contract', inv='your network equipment order', pause='hold further shipments on your account',
    ref='order number or RMA number', outage='{company}: a known fault is affecting some units on your network. We expect a fix by {time} and will send details.',
    agreement='support contract', renew_tip='It is a good time to check which devices are covered and any that are nearing end of support.',
    review='your order and delivery', job='Order', job_l='equipment order', welcome_tip='Your account manager and support contacts are in the summary.',
    lead='network engineers and procurement teams', lead_topic='network equipment for your project', offer_on='order',
    quote_adj='the bill of materials or quantities', quote_for='your network equipment', visit='installation visit',
    visit_tip='Please make sure our engineer has rack space, power and access to the comms room.', missed='our engineer could not get access to the site',
    recall_why='Your equipment may be due for a support renewal or firmware review.', cancel_extra=''), {
    'common': C('Saved replies', [
        'Thanks, I am looking into this now.',
        'Could you send your order number or serial number so I can check?',
        'Sorry for the trouble. Here is what we will do next: ...',
        'Glad that is sorted. Is there anything else I can help with?']),
    'trade_faq': C('Answers to common questions', [
        'Which vendors do you supply? [your vendors and product lines].',
        'What are the lead times? We show them for each item on the quote.',
        'Do you install? Ask about [your installation services].',
        'What warranty applies? The manufacturer warranty plus [your support options].']),
    'send_operator_supply_agreements': E('Send: supply agreement summary', 'Your supply agreement with {company}', details(
        'Here is a summary of your supply agreement with us:', ['Operator customer: {f:operator}', 'Contract type: {f:contract_type}', 'Annual value: {f:annual_value}', 'Start date: {f:starts_on}', 'Renewal due: {f:renewal_due}', 'Key obligations: {f:key_terms}', 'Notice period: {f:notice}', 'Countersigned: {f:signed}'], FIX)),
    'send_rma_returns': E('Send: RMA return details', 'Your RMA return details from {company}', details(
        'Here is where your return stands:', ['RMA no: {f:rma_no}', 'Fault: {f:fault}', 'Warranty: {f:warranty}', 'Shipped: {f:shipped}', 'Units: {f:units}', 'Replacement received: {f:replacement_received}'],
        'Please quote the RMA number on the box and on any reply. ' + FIX)),
    'thank_you': E('Thank you after Order', 'Thank you from {company}',
        'Hello {name},\n\nThank you for your order with {company}. We hope the equipment arrived as expected and is working well.\n\nIf anything is missing or faulty, reply to this email and we will sort it out.\n\n{company}'),
    'trade_welcome': welcome_mail('Welcome, in your words', 'The right network kit without over-buying',
        'Thanks for getting in touch. We supply network equipment to engineers and procurement teams. Send your requirements and we will quote with lead times.',
        ['Design check: an engineer reviews your requirements and compatibility.', 'Lead times in writing: delivery dates confirmed on the quote.', 'Staging and configuration: equipment set up before shipping, if you need it.', 'Support contracts: hardware replacement and support under [your support terms].'],
        'Reply with your bill of materials and we will start on the quote.'),
    'welcome': E('Welcome new Customer', 'Welcome to {company}',
        'Dear {name},\n\nWelcome to {company}. Your account and support cover will be active on {start_date}.\n\nYour contract summary and how to raise a support case are attached.\n\n{company}'),
    'win_back': E('Win back a lapsed Customer', 'It has been a while, {name}',
        'Hello {name},\n\nIt has been a while since your last order with {company}. We have added new product lines since then.\n\nIf you have a project coming up, reply and we will help you spec it.\n\n{company}'),
    'pack_message': S('Repair ready', '{company}: your {device} repair is finished. Collect it with your ticket.'),
    'thank_you_sms': S('Thank-you text', '{company}: thanks for your order, {name}. Reply here if anything is not right.'),
    'abandoned': E('Left in basket', 'Your basket is saved',
        'Hello {name},\n\nThe equipment you were looking at is still in your basket. Lead times can change, so check them before you order.\n\nComplete your order here: {basket_link}\n\n{company}'),
    'order_confirm': E('Online order confirmed', 'Your order {order_no} is confirmed',
        'Hello {name},\n\nThank you for your order. We are picking it now and will email you when it ships, with tracking.\n\n{company}'),
    'shipped': E('Order shipped', 'Your order {order_no} is on the way',
        'Hello {name},\n\nYour order {order_no} has shipped. Track it here: {tracking_link}\n\nPlease check the serial numbers against the packing list when it arrives.\n\n{company}'),
    'arrived': S('Engineer arrived', '{company}: {technician} has arrived to install your equipment.'),
    'done': S('Install done, rate us', '{company}: your equipment is installed. Thank you, {name}. How did we do? {link}'),
    'on_way': S('Engineer on the way', '{company}: {technician} is on the way and should arrive around {eta}.'),
    'confirmed': E('Booking confirmed', 'Your installation is booked for {date}',
        'Hello {name},\n\nYour equipment installation is booked for {date} at {time}.\n\nPlease make sure our engineer has rack space, power and access to the comms room. Add it to your calendar with the link below. To change it, use the same link.\n\n{company}'),
    'reminder_24h': S('Reminder 24 hours before', '{company}: your equipment installation is tomorrow at {time}. Reply C to confirm or R to rearrange.'),
})

T['managed_telecom_services'] = (dict(
    cust='client', svc='managed service', inv='your managed telecom services', pause='pause changes and new orders on your account',
    ref='site name or ticket number', outage='{company}: a carrier fault is affecting service at your site. We are working with the carrier and expect service back by {time}.',
    agreement='managed service agreement', renew_tip='It is a good time to review your sites, circuits and service levels.',
    review='moving your sites to us', job='Migration', job_l='site migration', welcome_tip='Raise any issue with our support desk and quote your site name.',
    lead='IT and operations managers with several sites and providers', lead_topic='bringing your telecom suppliers under one contract', offer_on='sites',
    quote_adj='the site list or services', quote_for='managing your telecom services', visit='service review',
    visit_tip='Please bring your latest bills and contract end dates if you have them.', missed='we could not reach you for the call',
    recall_why='It is a good point to review costs, circuits and contract dates.', cancel_extra='. We will hand over circuit records and carrier contacts before then',
    bill='{company}: your managed services invoice of {amount} is ready. Pay by {due_date}.'), {
    'trade_faq': C('Answers to common questions', [
        'Can we move before our contracts end? We map your end dates and plan the migration around them.',
        'Will you replace our equipment? Only where needed; we reuse what works.',
        'What service levels do you offer? [your service levels].',
        'How is pricing set? Per site and service: [your pricing model].']),
    'send_change_requests': E('Send: change request', 'Change request {f:change_no} from {company}', details(
        'Here are the details of the planned change:', ['Change no: {f:change_no}', 'Risk: {f:risk}', 'Window: {f:window}', 'Sites affected: {f:sites_affected}', 'Approved: {f:approved}', 'Description: {f:description}'],
        'If the window does not work for your sites, reply before it starts.')),
    'send_circuit_inventory': E('Send: circuit record', 'Your circuit record from {company}', details(
        'Here is our record for this circuit:', ['Circuit ID: {f:circuit_id}', 'Service: {f:service}', 'Carrier: {f:carrier}', 'Renewal: {f:renewal}', 'Bandwidth Mbps: {f:bandwidth_mbps}'], FIX)),
    'send_customer_data_processing_requests': E('Send: data request update', 'Your data request with {company}', details(
        'Here is the status of the data request:', ['Customer or data subject: {f:customer}', 'Request type: {f:request_type}', 'Request date: {f:request_date}', 'Respond by: {f:respond_by}', 'Days to close: {f:days_to_close}', 'Identity verified: {f:identity_checked}', 'Responded: {f:closed}', 'Outcome: {f:outcome}'], FIX)),
    'send_managed_service_contracts': E('Send: managed service contract summary', 'Your managed service contract with {company}', details(
        'Here is a summary of your managed service contract:', ['Client: {f:customer}', 'Contract type: {f:contract_type}', 'Contract value: {f:contract_value}', 'Start date: {f:starts_on}', 'Renewal due: {f:renewal_due}', 'Key obligations: {f:key_terms}', 'Notice period: {f:notice}', 'Sites covered: {f:sites_covered}'], FIX)),
    'send_service_credits': E('Send: service credit', 'Your service credit from {company}', details(
        'We missed a service level, so a credit applies to your account:', ['Client reference: {f:customer_ref}', 'Breach: {f:breach}', 'Month: {f:month}', 'Credit amount: {f:credit_amount}', 'Approved: {f:approved}'],
        'The credit will show on your next invoice. ' + FIX)),
    'send_sla_reports': E('Send: monthly service report', 'Your monthly service report from {company}', details(
        'Here is your service report for the month:', ['Site: {f:customer_site}', 'Month: {f:month}', 'Availability %: {f:availability_pct}', 'Average time to repair (hours): {f:mttr_hours}', 'Breaches: {f:breaches}'],
        'Reply if you would like to go through it on a call.')),
    'trade_welcome': welcome_mail('Welcome, in your words', 'One contract for all your telecom suppliers',
        'Thanks for getting in touch. We take over the lines, circuits and mobiles across your sites and manage them for you. It starts with a free review of what you pay today.',
        ['One contract and bill: all sites and services under one agreement.', 'Single support desk: one number, one ticket, tracked to the fix.', 'Contract dates tracked: no more surprise renewals.', 'Usage reports: costs by site and service each month.'],
        'Reply with your latest bills and we will start the review.'),
})

if __name__ == '__main__':
    import sys
    for t in (sys.argv[1:] or T):
        run(t, *T[t])
