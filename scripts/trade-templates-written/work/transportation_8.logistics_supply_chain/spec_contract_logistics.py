V = dict(
    job='shipment', jobs='contract operation', client='client', clients='manufacturers, retailers and distributors',
    ref='contract or shipment number', inv_cover='the contract charges for the period, as set out in your agreement',
    pause_what='non-essential work on your account', check_what='this with your site manager',
    team='contract team', agreement='logistics contract', change_what='volumes, sites or service levels',
    thanks_line='We hope it went out to the service levels in your contract.',
    welcome_line='Your account manager will set up the transition plan with you and agree the reporting you want each week.',
    win_what='your warehousing and transport', win_line='If your volumes or sites have changed, we would be glad to look at a dedicated operation again.',
    pitch_line='runs dedicated warehousing and transport for manufacturers, retailers and distributors, with service levels written into the contract.',
    follow_what='a dedicated logistics contract', delivery='delivery', news_subject='Contract logistics news',
    quote_vars='volumes, sites or service levels', quote_line='It is based on the volumes and service levels we discussed.',
    booking='site review', remind_line='We will bring the latest service level report.',
    two_h_line='Please report to site reception when you arrive.',
    visit='site review', cancel_line='We will follow the exit plan in your contract so supply is not interrupted.',
    service_noun='operation', plan_line='Your contract charges on future invoices will follow this plan.',
)

FOOT = '\n\nIf anything here is wrong, reply to this email and we will correct it.\n\n{company}'
O = {
    'trade_faq': ('Answers to common questions', {'replies': [
        'How long are your contracts? [your contract terms]. The term is set out in our proposal.',
        'Can you take over our staff? We can talk through staff transfer and the rules that apply in your country.',
        'How long does a transition take? It depends on the size of the operation. Our proposal includes a plan with dates.',
        'Can we keep our own building? Yes. We can run your site, or move your operation into one of ours.',
        'How is pricing set up? We offer open-book, fixed fee or per-unit pricing, and we talk through which suits you.']}),
    'send_contract_renewals': ('Send: contract renewal', {
        'subject': 'Contract {f:contract_number}: renewal status',
        'body': 'Hello {name},\n\nHere is where the renewal of your logistics contract stands:\n\nContract number: {f:contract_number}\nRenewal status: {f:renewal_status}\nExpiry date: {f:expiry_date}\nNotice period (days): {f:notice_period_days}\n\nWe would like to review volumes and service levels with you before the notice date.' + FOOT}),
    'send_contract_volumes': ('Send: contract volumes', {
        'subject': 'Contract volumes for {f:month}',
        'body': 'Hello {name},\n\nHere are this month\'s volumes against your contract:\n\nContract number: {f:contract_number}\nMonth: {f:month}\nContracted volume: {f:contracted_volume}\nActual volume: {f:actual_volume}\nRate per unit: {f:rate_per_unit}\n\nIf volumes keep moving away from the contract, we can review staffing and space with you.' + FOOT}),
    'trade_welcome': ('Welcome, in your words', {
        'subject': 'Your logistics run by a partner tied to your targets',
        'body': 'Hello {name},\n\nWe work with manufacturers, retailers and distributors who want one partner for warehousing and transport, with dedicated space, staff and service levels written into the contract.\n\nWhat you get with us:\n- Site staff and managers who work only on your account.\n- Accuracy, dispatch times and reporting agreed in the contract and reviewed with you.\n- Open-book costs where agreed, so you see the real costs and our management fee.\n- A transition plan that moves you from your current setup without stopping supply.\n\nReply any time with a question.\n\n{company}'}),
    'pack_message': ('Receipt confirmed', {'body': '{company}: we received {units} units for {client}. Discrepancies: {issues}. Your site manager will follow up.'}),
}
