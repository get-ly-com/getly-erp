V = dict(
    job='stock count', jobs='stock counts and reviews', client='client', clients='distributors, wholesalers and retailers',
    ref='project or count reference', inv_cover='the stock counts and stock reviews for the period',
    pause_what='scheduled counts and reports for you', check_what='the count results',
    team='stock team', agreement='stock management agreement', change_what='sites, product lines or count schedule',
    thanks_line='We hope the counts and the stock report give your team what it needs.',
    welcome_line='We will agree your count schedule first, then set up the stock reports your team wants to see.',
    win_what='a stock count or review', win_line='If your stock and sales have drifted apart since then, a fresh count and review may be worth it.',
    pitch_line='counts, analyses and plans stock for distributors, wholesalers and retailers, so best-sellers stay on the shelf and slow stock is cleared.',
    follow_what='your stock levels', delivery='delivery', news_subject='Stock control news',
    quote_vars='sites, product lines or count schedule', quote_line='It is based on the number of lines and sites you gave us.',
    booking='stock count', remind_line='Please make sure the count area is clear and receiving is paused during the count.',
    two_h_line='Please pause receiving in the count area.',
    visit='stock count', cancel_line='We will send your final count results and stock reports before then.',
    service_noun='count schedule', welcome_tail='You will get count results and a stock report after each count.', win_tail='If you would like a count booked, reply and we will find a date.', plan_line='Your count and reporting charges on future invoices will follow this plan.',
)

FOOT = '\n\nIf anything here is wrong, reply to this email and we will correct it.\n\n{company}'
O = {
    'trade_faq': ('Answers to common questions', {'replies': [
        'Do you need access to our system? No. We can work from an export or connect directly, whichever you prefer.',
        'How long does a stock review take? It depends on the number of lines and sites. We tell you before we start.',
        'Do you do stocktakes? Yes. We do full stocktakes and cycle counts.',
        'How is it priced? Per project or per month, agreed with you before we start.',
        'Which areas do you cover? We cover [your service area].']}),
    'send_client_stock_management_agreements': ('Send: stock management agreement', {
        'subject': 'Your stock management agreement with {company}',
        'body': 'Hello {name},\n\nHere is a summary of your stock management agreement with us:\n\nClient: {f:counterparty}\nContract type: {f:contract_type}\nContract value: {f:contract_value}\nStart date: {f:starts_on}\nRenewal date: {f:renewal_date}\nBreak notice: {f:break_notice}\nAuto renews: {f:auto_renews}\nService levels: {f:sla_terms}' + FOOT}),
    'send_supplier_returns': ('Send: return to supplier', {
        'subject': 'Return to {f:supplier}: SKU {f:sku}',
        'body': 'Hello {name},\n\nHere are the details of stock returned to your supplier:\n\nSupplier: {f:supplier}\nDate returned: {f:returned}\nSKU: {f:sku}\nReason: {f:reason}\nUnits returned: {f:units}\nCredit received: {f:credit_amount}\n\nWe will chase the supplier if the credit has not come through.' + FOOT}),
    'trade_welcome': ('Welcome, in your words', {
        'subject': 'Keep best-sellers in stock and clear slow lines',
        'body': 'Hello {name},\n\nWe work with distributors, wholesalers and retailers whose stock does not match demand. We count, analyse and plan your stock with you.\n\nWhat you get with us:\n- Cycle counts and full stocktakes by trained counters.\n- Min and max reorder levels set from your sales history.\n- A list of slow lines tying up cash, with options to clear them.\n- Simple stock reports your team will use, weekly or monthly.\n\nReply any time with a question.\n\n{company}'}),
    'pack_message': ('Receipt confirmed', {'body': '{company}: {units} units counted in for {client}. Discrepancies: {issues}.'}),
}
