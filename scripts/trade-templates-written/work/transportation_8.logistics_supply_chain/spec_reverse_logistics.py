V = dict(
    job='returns batch', jobs='returns', client='client', clients='brands, retailers and manufacturers',
    ref='RMA or batch number', inv_cover='returns collection, grading and processing for the period',
    pause_what='processing new returns for you', check_what='that return in our system',
    team='returns team', agreement='returns agreement', change_what='product types, return volumes or resale channels',
    thanks_line='We hope the grading and the returns report give you what you need.',
    welcome_line='Before the first returns arrive, we will agree your grading rules and where each grade goes: back to stock, resale, repair or recycling.',
    win_what='your returns', win_line='If your returns are piling up again, we can collect, grade and clear them for you.',
    pitch_line='collects, checks and grades customer returns for brands, retailers and manufacturers, and sends each item back to stock, resale, repair or recycling.',
    follow_what='handling your customer returns', delivery='returns collection', news_subject='Returns news',
    quote_vars='product types or return volumes', quote_line='It is based on the product types and return volumes you gave us.',
    booking='returns collection', remind_line='Please have the returns packed and labelled with the RMA numbers.',
    two_h_line='Please have the returns packed and labelled.',
    visit='returns collection', cancel_line='We will finish grading any returns already with us and send your final report.',
    service_noun='returns processing', plan_line='Your returns processing rates on future invoices will follow this plan.',
    welcome_tail='You will get a report on every returns batch we grade.', win_tail='If you have returns waiting, reply and we will arrange a collection.',
)

FOOT = '\n\nIf anything here is wrong, reply to this email and we will correct it.\n\n{company}'
O = {
    'trade_faq': ('Answers to common questions', {'replies': [
        'Which products do you handle? We handle [your product categories].',
        'Can you collect returns from customers? Yes, through [your carriers].',
        'What happens to items that cannot be sold? They are recycled or disposed of through [your recycling partners], following local rules.',
        'How fast are items graded? Within [your processing time] of arriving with us.',
        'How is it priced? Per item or per hour. Your quote sets it out.']}),
    'send_data_wiping_certificates': ('Send: data wiping certificate', {
        'subject': 'Data wiping certificate for {f:serial_number}',
        'body': 'Hello {name},\n\nHere is the record of the data wipe on your returned devices:\n\nSerial number: {f:serial_number}\nMethod: {f:method}\nWipe date: {f:wipe_date}\nDevices: {f:devices}\nCertificate issued: {f:certificate_issued}\n\nPlease keep this with your data records.' + FOOT}),
    'send_return_authorisations': ('Send: return authorisation', {
        'subject': 'Return authorisation {f:rma_number}',
        'body': 'Hello {name},\n\nHere are the details of the return authorisation:\n\nRMA number: {f:rma_number}\nReason: {f:reason}\nUnits: {f:units}\nApproved: {f:approved}\n\nPlease write the RMA number on the outside of each box.' + FOOT}),
    'trade_welcome': ('Welcome, in your words', {
        'subject': 'Turn returns back into stock, not a pile in the corner',
        'body': 'Hello {name},\n\nWe work with brands, retailers and manufacturers dealing with customer returns. We collect, check and grade each item and send it where it earns the most.\n\nWhat you get with us:\n- Each item checked and graded when it arrives.\n- Good items back into stock, others sent to [your resale channels].\n- Repairs and repacking where it makes sense.\n- Reports on why items come back.\n\nReply any time with a question.\n\n{company}'}),
    'pack_message': ('Receipt confirmed', {'body': '{company}: we received {units} returned units for {client}. Discrepancies: {issues}. Grading starts next.'}),
}
