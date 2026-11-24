"""Shared wording for other_manufacturing trades (packaging .. industrial_safety_equipment).
common(P) gives the rows every trade shares, worded from trade params; S[short] gives trade-only rows."""
import json, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
G = 'manufacturing_4.other_manufacturing.'


def send(title, subject, intro, lines, outro):
    return (title, subject, "Hello {name},\n\n" + intro + "\n\n" + "\n".join(lines) + "\n\n" + outro + "\n\n{company}")


def common(P):
    o = P['order']      # e.g. "packaging run"
    w = P['word']       # adjective e.g. "packaging"
    return {
        'invoice_sent': (f'Invoice for {o}', 'Invoice {invoice_no} from {company}',
            "Hello {name},\n\nInvoice {invoice_no} for {total} is attached for your " + o + ". It is due on {due_date}.\n\nYou can pay online with the link below. Please quote the invoice number with your payment.\n\n{company}"),
        'receipt': (f'{(w[0].upper()+w[1:])} payment received', 'Payment received for invoice {invoice_no}',
            "Hello {name},\n\nThank you. We received {amount} on {date} against invoice {invoice_no}. Your account balance is now {balance}.\n\n{company}"),
        'reminder_1': (f'{(w[0].upper()+w[1:])} invoice due soon', 'Reminder: invoice {invoice_no} is due {due_date}',
            "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}.\n\nIf you have already paid, thank you, and please ignore this email.\n\n{company}"),
        'reminder_2': (f'{(w[0].upper()+w[1:])} invoice overdue', 'Invoice {invoice_no} is now overdue',
            "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue.\n\nPlease pay today. " + P['mismatch'] + "\n\n{company}"),
        'reminder_final': (f'Final notice on {w} invoice', 'Final notice: invoice {invoice_no}',
            "Hello {name},\n\nWe still have not received payment for invoice {invoice_no} ({total}).\n\nUnless it is paid within 7 days, we will pause further work on your " + P['orders'] + " and may pass the debt to collection.\n\nIf there is a problem with the invoice, reply today.\n\n{company}"),
        'common': (P['replies_title'], P['replies']),
        'auto_reply': ('Out-of-hours reply', "{company}: thanks for your message. " + P['office'] + " is closed now. We will reply when we open at {open_time}."),
        'renewal_due': ('Agreement renewal coming up', 'Your agreement renews on {renewal_date}',
            "Hello {name},\n\nYour agreement with {company} renews on {renewal_date}.\n\nIf you want to change " + P['renew_change'] + " before then, reply and we will update it.\n\n{company}"),
        'birthday': ('Birthday note', 'Happy birthday from {company}',
            "Hello {name},\n\nHappy birthday from all of us at {company}. We hope you have a good day.\n\n{company}"),
        'review_ask': ('Ask for a review', P['review_subject'],
            "Hello {name},\n\nWould you write a short review of {company}? A line or two about " + P['review_on'] + " helps other buyers choose who to work with.\n\nThank you,\n{company}"),
        'thank_you': (P['thanks_title'], 'Thank you from {company}',
            "Hello {name},\n\n" + P['thanks'] + " If anything is not right, reply and tell us.\n\n{company}"),
        'welcome': (P['welcome_title'], 'Welcome to {company}',
            "Hello {name},\n\n" + P['welcome'] + "\n\n{company}"),
        'win_back': ('Win back a past customer', P['winback_subject'],
            "Hello {name},\n\n" + P['winback'] + "\n\n{company}"),
        'thank_you_sms': ('Thank-you text', "{company}: thanks for your " + o + ", {name}. Reply here if you need anything."),
        'first_touch': ('First note to a lead', P['lead_subject'],
            "Hello {name},\n\nI noticed {reason}. {company} " + P['pitch'] + " Would a short call this week be useful?\n\n{company}"),
        'follow_up': ('Lead follow-up', P['follow_subject'],
            "Hello {name},\n\nFollowing up on my last note about " + P['follow_on'] + ". If now is not the right time, reply and I will check back later.\n\n{company}"),
        'newsletter': ('Monthly news', f'{(w[0].upper()+w[1:])} news from ' + '{company}',
            "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\n" + P['news_ask'] + "\n\n{company}"),
        'offer': ('Seasonal offer', '{offer_title} at {company}',
            "Hello {name},\n\n{offer_text}\n\nThe offer ends {end_date}. Reply and we will include it in your next quote.\n\n{company}"),
        'offer_sms': ('Offer text', "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
        'quote_follow': ('Quote follow-up', 'Any questions about quote {quote_no}?',
            "Hello {name},\n\nDo you have any questions about quote {quote_no}? " + P['adjust'] + "\n\n{company}"),
        'quote_sent': ('Quote sent', f'Your {w} quote from ' + '{company}',
            "Hello {name},\n\nThank you for your enquiry. Quote {quote_no} for {total} is attached and is valid until {valid_until}.\n\nReply or click accept to go ahead, " + P['next_step'] + "\n\n{company}"),
        'confirmed': ('Booking confirmed', P['meeting'].capitalize() + ' booked for {date}',
            "Hello {name},\n\nYour " + P['meeting'] + " is booked for {date} at {time}. Add it to your calendar with the link below. Use the same link if you need to change it.\n\n{company}"),
        'no_show': ('Missed appointment', 'We missed you today',
            "Hello {name},\n\nWe had you booked for {time} today for your " + P['meeting'] + ". Would you like to book another time?\n\n{company}"),
        'recall': ('Time to book again', 'Time to book your next {service}',
            "Dear {name},\n\nYour next {service} is due. Pick a time that suits you here: {link}\n\n{company}"),
        'reminder': ('Appointment reminder email', 'Reminder: {service} on {date}',
            "Dear {name},\n\nA reminder that your {service} is on {date} at {time}.\n\nIf you need to change or cancel, reply to this email.\n\n{company}"),
        'reminder_24h': ('Reminder 24 hours before', "{company}: reminder, your " + P['meeting'] + " is tomorrow at {time}. Reply C to confirm or R to rearrange."),
        'reminder_2h': ('Reminder 2 hours before', "{company}: see you at {time} today for your " + P['meeting'] + "."),
        'dispatch': ('Dispatch notice', "{company}: " + w + " order {order_no} left our " + P['site'] + " today. Expected delivery {eta}."),
        'pack_message': ('Ready to ship', "{company}: " + w + " order {order_no} is packed and ready to ship on {date}."),
    }


FAQ_T = 'Answers to buyer questions'
END = 'If anything looks wrong, reply and we will put it right.'

P = {}
S = {}

# ---------------- packaging
P['packaging'] = dict(order='packaging run', orders='packaging runs', word='packaging', site='plant',
    mismatch='If the quantities or box sizes invoiced do not match your delivery note, reply and we will check.',
    replies_title='Packaging job replies',
    replies=["Thanks, I am checking this with the production floor now.", "Could you send your job number so I can look it up?", "Sorry about this. Here is what we will do: ...", "Good, that is sorted. Anything else on your packaging job?"],
    office='Our packaging sales desk', renew_change='box sizes, board grades or forecast volumes',
    review_subject='How was your packaging run?', review_on='print quality, fit and delivery',
    thanks_title='Thank you after a packaging run', thanks='Thank you for your packaging job. We hope the boxes arrived on time, fit your product and match the approved proof.',
    welcome_title='Welcome new packaging customer', welcome='Thank you for your first packaging job with {company}. Your account manager will confirm the run date, and we keep your dielines and print specs on file for reorders.',
    winback_subject='Ready for your next packaging run?', winback='It has been a while since your last packaging run with us. Your dielines are still on file, so a reorder is quick. Reply if you would like a fresh quote.',
    lead_subject='Packaging for {lead_company}', pitch='designs and prints boxes and packs sized to your product, with a sample before every run.',
    follow_subject='Following up on your packaging', follow_on='your packaging',
    news_ask='Reply if you would like samples of any new board or finish.',
    adjust='We can change the board, print or quantity to fit your budget.',
    next_step='and we will send the dieline and sample for approval.',
    meeting='artwork review')
S['packaging'] = {
    'trade_faq': (FAQ_T, ["How is a packaging run priced? By size, board, print and quantity. We send a written quote once we have reviewed your request. Guide prices: [your price range].", "What is the minimum run per box or pack? [Your minimum order quantity] per size and print. Ask us about a short run for a product launch.", "How long does a packaging run take? Usually [your lead time] after you approve the printed sample.", "Can you design the box for us? Yes. We do structural design and can help set up your artwork.", "Do you deliver flat-packed to our filling line? Yes, flat-packed on pallets to [your delivery area]. Freight terms are in the quote."]),
    'send_customer_artwork_approvals': send('Send: artwork approval record', 'Artwork approval record from {company}', 'Here is the artwork approval we hold for your packaging:',
        ['Customer: {f:customer}', 'SKU: {f:sku}', 'Version: {f:version}', 'Approved: {f:approved}'], 'Please check the version before we print. If it is not the latest artwork, reply and send the new file.'),
    'send_customer_packaging_supply_agreements': send('Send: packaging supply agreement', 'Your packaging supply agreement from {company}', 'Here are the key details of your packaging supply agreement:',
        ['Customer: {f:customer}', 'Contract type: {f:contract_type}', 'Annual value: {f:annual_value}', 'Start date: {f:starts_on}', 'Expiry date: {f:expires_on}', 'Scope and service levels: {f:key_terms}', 'Notice period: {f:notice}', 'Executed copy held: {f:signed}'], 'If anything does not match your copy, reply and we will check it.'),
    'send_fibre_chain_of_custody': send('Send: fibre chain of custody', 'Fibre chain of custody record from {company}', 'Here is the chain of custody record for the board in your packaging:',
        ['Supplier: {f:supplier}', 'Claim: {f:claim}', 'Receipt date: {f:receipt_date}', 'Tonnes: {f:tonnes}'], 'If you need the certificates for your own audit, reply and we will send them.'),
    'send_packaging_returns': send('Send: returns and credits', 'Packaging return and credit from {company}', 'Here are the details of the packaging you returned and the credit raised:',
        ['Product or serial: {f:item}', 'Customer: {f:customer}', 'Reason: {f:reason}', 'Date: {f:returned}', 'Boxes returned: {f:boxes_returned}', 'Credit or cost: {f:credit_value}'], END),
    'trade_welcome': ('Welcome, in your words', 'Packaging that arrives on time and fits the product',
        "Hello {name},\n\nWe make packaging for brands, manufacturers and online sellers. Send us your product sizes and artwork, and we will quote with a sample before the run.\n\nWhat you get with us:\n- Sized from your product: we design the box around your product's dimensions and weight.\n- Sample before the run: plain or printed samples for you to approve.\n- Colour matched: print checked against your approved proof on every run.\n- Right board for the trip: board grade chosen for shipping, stacking and shelf.\n- Easy reorders: dielines and print specs kept on file for repeat runs.\n\nReply any time with a question.\n\n{company}"),
    'pack_message': ('Proof ready', "{company}: the proof for packaging job {job} is ready. Please check and approve it here: {link}"),
}

# ---------------- printing_products
P['printing_products'] = dict(order='print job', orders='print jobs', word='print', site='print works',
    mismatch='If the quantities or items invoiced do not match what was delivered, reply and we will check.',
    replies_title='Print job replies',
    replies=["Thanks, I am checking this with the press room now.", "Could you send your job number so I can look it up?", "Sorry about this. Here is what we will do: ...", "Good, that is sorted. Anything else on your print job?"],
    office='Our print desk', renew_change='the items, stocks or volumes you print with us',
    review_subject='How was your print job?', review_on='colour, finishing and meeting your deadline',
    thanks_title='Thank you after a print job', thanks='Thank you for your print job. We hope it arrived on time and in the colours you approved.',
    welcome_title='Welcome new print customer', welcome='Thank you for your first print job with {company}. We will confirm your delivery date when you approve the proof, and we keep your files on hand for reprints.',
    winback_subject='Anything coming up to print?', winback='It has been a while since your last print job with us. If you have a campaign, event or reprint coming up, send the details and we will quote.',
    lead_subject='Printing for {lead_company}', pitch='prints marketing and brand materials with a proof before every job and the delivery date confirmed up front.',
    follow_subject='Following up on your printing', follow_on='your printing',
    news_ask='Reply if you would like samples of any new stock or finish.',
    adjust='We can change the stock, finish or quantity to fit your budget.',
    next_step='and we will send the proof.',
    meeting='proof review')
S['printing_products'] = {
    'trade_faq': (FAQ_T, ["How is a print job priced? By size, stock, finish and quantity. We send a written quote once we have reviewed your request. Guide prices: [your price range].", "What is the minimum print run? [Your minimum order quantity] per item. Ask about short digital runs for tests or events.", "How long does a print job take? Usually [your lead time] after you approve the proof.", "Can you print urgent jobs? Often, yes. Tell us your deadline and we will confirm.", "Can you deliver to several addresses? Yes, to [your delivery area], split by store or event if needed. Freight terms are in the quote."]),
    'send_colour_proof_measurements': send('Send: colour proof measurements', 'Colour proof results for your job', 'Here are the colour measurements from your proof:',
        ['Job: {f:job}', 'Standard: {f:standard}', 'Date: {f:proof_date}', 'Delta E: {f:delta_e}', 'Customer approved: {f:approved}'], 'If you want the colour adjusted before we print, reply and tell us.'),
    'send_print_job_tickets': send('Send: print job ticket', 'Your print job ticket from {company}', 'Here is the job ticket for your print job. Please check it before it goes to press:',
        ['Customer: {f:customer}', 'Job: {f:job}', 'Stock: {f:stock}', 'Colours: {f:colours}', 'Quantity: {f:quantity}'], END),
    'send_publisher_and_brand_print_contracts': send('Send: print contract', 'Your print contract from {company}', 'Here are the key details of your print contract:',
        ['Customer: {f:customer}', 'Contract type: {f:contract_type}', 'Annual value: {f:annual_value}', 'Effective from: {f:effective_from}', 'End date: {f:ends_on}', 'Scope and service levels: {f:key_terms}', 'Notice period: {f:notice}', 'Executed copy held: {f:signed}'], 'If anything does not match your copy, reply and we will check it.'),
    'send_reprints_and_credits': send('Send: reprint and credit', 'Reprint and credit details from {company}', 'Here are the details of the reprint or credit on your job:',
        ['Product or serial: {f:item}', 'Customer: {f:customer}', 'Reason: {f:reason}', 'Date: {f:returned}', 'Copies reprinted: {f:copies_reprinted}', 'Credit or cost: {f:credit_value}'], END),
    'trade_welcome': ('Welcome, in your words', 'Print on time, in the colours you approved',
        "Hello {name},\n\nWe print for marketing teams, agencies and brands. Send your sizes, stock and quantity, and we will quote with a proof before anything goes to press.\n\nWhat you get with us:\n- Proof before printing: digital or hard proof for your approval.\n- File checks: we check bleed, resolution and colour setup first.\n- Stock advice: paper and finish options to suit your budget and feel.\n- Deadline planning: delivery date confirmed when you approve the proof.\n- Finishing in house: folding, binding, laminating and cutting.\n\nReply any time with a question.\n\n{company}"),
    'pack_message': ('Proof ready', "{company}: the proof for print job {job} is ready. Please check and approve it here: {link}"),
}

# ---------------- plastic_products
P['plastic_products'] = dict(order='moulding order', orders='moulding orders', word='moulded parts', site='moulding shop',
    mismatch='If the part numbers or quantities invoiced do not match your delivery, reply and we will check.',
    replies_title='Moulding shop replies',
    replies=["Thanks, I am checking with the moulding shop now.", "Could you send your PO number and the part number so I can check?", "Sorry about this. Here is what we will do: ...", "Good, that is sorted. Anything else on your parts?"],
    office='Our moulding shop office', renew_change='parts, resins or forecast volumes',
    review_subject='How are our moulded parts working for you?', review_on='part quality, tooling and delivery',
    thanks_title='Thank you after delivery', thanks='Thank you for your moulding order. We hope the parts arrived on time and fit as drawn.',
    welcome_title='Welcome new moulding customer', welcome='Thank you for your first order with {company}. Your account manager will confirm the tool and sample dates, and every batch ships with its inspection record.',
    winback_subject='Your tool is ready when you are', winback='It has been a while since your last moulding run with us. If your tool is still with us, a repeat run is quick to set up. Reply and we will quote.',
    lead_subject='Moulded parts for {lead_company}', pitch='moulds plastic parts to your drawings, with design feedback before steel is cut.',
    follow_subject='Following up on your moulded parts', follow_on='your moulded parts',
    news_ask='Reply if you would like to talk about a new part or resin.',
    adjust='We can look at another resin, a different tool layout or changed volumes.',
    next_step='and we will start the tool design review.',
    meeting='design review')
S['plastic_products'] = {
    'trade_faq': (FAQ_T, ["How are the tool and part price worked out? By tool, resin and volume. We send a written quote once we have reviewed your drawings. Guide prices: [your price range].", "What is the minimum moulding run? [Your minimum order quantity] parts per run. Ask about a pilot run from the first tool trial.", "How long until first moulded samples? Usually [your lead time] for the tool, then sample parts for you to approve before the run.", "Who owns the tool? [Your tool ownership terms].", "Where do you ship moulded parts? Bagged or boxed, to [your delivery area]. Freight terms are in the quote."]),
    'pack_message': ('Safety data sheet', "{company}: the updated safety data sheet for {product} is attached. Please file it with your site records."),
    'send_customer_concerns': send('Send: customer concern and 8D', 'Your concern and 8D update from {company}', 'Here is where we are with the concern you raised on your moulded parts:',
        ['Concern reference: {f:ref}', 'Defect: {f:defect}', '8D stage: {f:d_stage}', 'Date opened: {f:opened}', 'Parts affected: {f:parts_affected}', 'Containment done: {f:containment}'], 'We will update you at each 8D stage. If you see more affected parts, reply with the batch details.'),
    'trade_welcome': ('Welcome, in your words', 'Moulded parts that fit first time, every batch',
        "Hello {name},\n\nWe mould plastic parts for product designers, OEMs and buyers. Send your 3D files and we will quote the tool, part price and first sample date.\n\nWhat you get with us:\n- Design feedback early: we check draft, wall thickness and gates before cutting steel.\n- Resin advice: material chosen for strength, heat and finish.\n- First article report: sample parts measured against your drawing.\n- Tool care: your tool maintained and stored for repeat runs.\n- Secondary work: printing, assembly and packing on request.\n\nReply any time with a question.\n\n{company}"),
}

# ---------------- rubber_products
P['rubber_products'] = dict(order='rubber parts order', orders='rubber parts orders', word='rubber parts', site='factory',
    mismatch='If the part numbers or quantities invoiced do not match your delivery, reply and we will check.',
    replies_title='Rubber parts replies',
    replies=["Thanks, I am checking with production now.", "Could you send your PO number and the part number so I can check?", "Sorry about this. Here is what we will do: ...", "Good, that is sorted. Anything else on your parts?"],
    office='Our sales office', renew_change='parts, compounds or forecast volumes',
    review_subject='How are our rubber parts working for you?', review_on='fit, compound and delivery',
    thanks_title='Thank you after delivery', thanks='Thank you for your rubber parts order. We hope the parts arrived on time and seal and fit as they should.',
    welcome_title='Welcome new rubber parts customer', welcome='Thank you for your first order with {company}. Your account manager will confirm lead times, and every batch ships with its hardness and dimension check.',
    winback_subject='Need more seals or gaskets?', winback='It has been a while since your last rubber parts order. We keep your part details on file, so a repeat batch is simple. Reply and we will quote.',
    lead_subject='Rubber parts for {lead_company}', pitch='makes moulded and extruded rubber parts, from O-rings to gaskets, in the compound your conditions need.',
    follow_subject='Following up on your rubber parts', follow_on='your rubber parts',
    news_ask='Reply if you would like to talk about a new part or compound.',
    adjust='We can suggest another compound or change the batch size.',
    next_step='and we will start on the sample parts.',
    meeting='technical call')
S['rubber_products'] = {
    'trade_faq': (FAQ_T, ["How is a rubber part priced? By compound, size and quantity. We send a written quote once we have reviewed your request. Guide prices: [your price range].", "What is the minimum order per part? [Your minimum order quantity] per part and compound. Ask about a small batch to test fit.", "How long does a run take? Usually [your lead time] after the sample parts pass your fit and hardness checks.", "Can you match a part without a drawing? Usually, yes. Send us the part and we will measure it.", "Where do you ship rubber parts? To [your delivery area], labelled by part number. Freight terms are in the quote."]),
    'pack_message': ('Safety data sheet', "{company}: the updated safety data sheet for {product} is attached. Please file it with your site records."),
    'send_customer_concerns': send('Send: customer concern and 8D', 'Your concern and 8D update from {company}', 'Here is where we are with the concern you raised on your rubber parts:',
        ['Concern reference: {f:ref}', 'Defect: {f:defect}', '8D stage: {f:d_stage}', 'Date opened: {f:opened}', 'Parts affected: {f:parts_affected}', 'Containment done: {f:containment}'], 'We will update you at each 8D stage. If you find more affected parts, reply with the batch details.'),
    'trade_welcome': ('Welcome, in your words', 'Rubber parts that seal, last and fit',
        "Hello {name},\n\nWe make rubber parts for OEMs and maintenance teams. Send a drawing or an old part, and we will quote the right compound, tolerance and price.\n\nWhat you get with us:\n- Compound for your conditions: chosen from your temperature, fluid and pressure.\n- Reverse engineering: send an old part and we will measure and remake it.\n- Hardness checked: every batch checked for hardness and dimensions.\n- Small runs: low quantities for maintenance needs.\n- Moulded or extruded: profiles, O-rings, gaskets and bonded parts.\n\nReply any time with a question.\n\n{company}"),
}

# ---------------- toys
P['toys'] = dict(order='toy order', orders='toy orders', word='toy', site='factory',
    mismatch='If the toys or carton counts invoiced do not match your delivery, reply and we will check.',
    replies_title='Toy order replies',
    replies=["Thanks, I am checking with production now.", "Could you send your PO number and the toy's item code so I can check?", "Sorry about this. Here is what we will do: ...", "Good, that is sorted. Anything else on your toy order?"],
    office='Our sales office', renew_change='toy lines, colourways or volumes',
    review_subject='How was your toy order?', review_on='sample matching, safety testing and delivery',
    thanks_title='Thank you after delivery', thanks='Thank you for your toy order. We hope the cartons arrived on time and the toys match the approved sample.',
    welcome_title='Welcome new toy customer', welcome='Thank you for your first toy order with {company}. Your account manager will confirm the sample and testing dates, and we share the test reports for every batch.',
    winback_subject='New toy ideas for next season', winback='It has been a while since your last toy order. If you are planning next season\'s range, send us your designs and we will quote with samples and testing.',
    lead_subject='Toy production for {lead_company}', pitch='makes toys for brands and retailers, with safety testing and retail packing planned from the start.',
    follow_subject='Following up on your toy range', follow_on='your toy range',
    news_ask='Reply if you would like samples of anything here.',
    adjust='We can change materials, packaging or quantities to reach your shelf price.',
    next_step='and we will start on the sample.',
    meeting='sample review')
S['toys'] = {
    'trade_faq': (FAQ_T, ["How is a toy priced? By materials, size and quantity. We send a written quote once we have reviewed your design. Guide prices: [your price range].", "What is the minimum order per toy? [Your minimum order quantity] per toy and colourway. Ask about a smaller first run for a launch.", "How long does toy production take? Usually [your lead time] after the sample and safety tests are approved.", "Who handles safety testing? We arrange testing with [your test labs]. Final compliance responsibility is set out in the contract.", "Where do you ship toys? Retail-packed cartons to [your delivery area]. Freight terms are in the quote."]),
    'send_product_recalls': send('Send: recall update', 'Toy recall update from {company}', 'Here is the current status of the recall or field action on your toys:',
        ['Batch: {f:lot}', 'Class: {f:class}', 'Date opened: {f:opened}', 'Units distributed: {f:units_distributed}', 'Units recovered: {f:units_recovered}', 'Regulator notified: {f:regulator_notified}'], 'If your stock counts differ from ours, reply and we will reconcile them.'),
    'send_retailer_and_licensor_agreements': send('Send: retailer or licensor agreement', 'Your agreement details from {company}', 'Here are the key details of your retailer or licensor agreement:',
        ['Retailer or licensor: {f:counterparty}', 'Contract type: {f:contract_type}', 'Annual value: {f:annual_value}', 'Start date: {f:starts_on}', 'Expiry date: {f:expires_on}', 'Scope and service levels: {f:key_terms}', 'Notice period: {f:notice}', 'Royalty terms: {f:royalty}'], 'If anything does not match your copy, reply and we will check it.'),
    'send_toy_returns': send('Send: retailer return', 'Toy return details from {company}', 'Here are the details of the toys returned and the credit raised:',
        ['Product or serial: {f:item}', 'Customer: {f:customer}', 'Reason: {f:reason}', 'Date: {f:returned}', 'Units returned: {f:units_returned}', 'Credit or cost: {f:credit_value}'], END),
    'trade_welcome': ('Welcome, in your words', 'Your toy on the shelf, safe and on time',
        "Hello {name},\n\nWe make toys for brands, designers and retailers. Send your design and we will quote with a sample, safety testing and packaging.\n\nWhat you get with us:\n- Safety planned early: we review the design against the toy safety rules of [your market].\n- Testing arranged: lab testing organised, with reports shared.\n- Sample matched: bulk production checked against the approved sample.\n- Retail-ready packing: boxes, blister packs and barcodes.\n- Child-safe materials: materials and paints chosen for the age group.\n\nReply any time with a question.\n\n{company}"),
}

# ---------------- musical_instruments
P['musical_instruments'] = dict(order='instrument order', orders='instrument orders', word='instrument', site='workshop',
    mismatch='If the instruments or quantities invoiced do not match your delivery, reply and we will check.',
    replies_title='Instrument order replies',
    replies=["Thanks, I am checking with the workshop now.", "Could you send your order number, and the serial if it is about one instrument?", "Sorry about this. Here is what we will do: ...", "Good, that is sorted. Anything else I can help with?"],
    office='Our workshop office', renew_change='models, finishes or volumes',
    review_subject='How are the instruments playing?', review_on='build quality, setup and delivery',
    thanks_title='Thank you after delivery', thanks='Thank you for your instrument order. We hope everything arrived safely, set up and ready to play.',
    welcome_title='Welcome new instrument customer', welcome='Thank you for your first order with {company}. Your account manager will confirm the build dates, and every instrument is set up and checked before it leaves the workshop.',
    winback_subject='New models from our workshop', winback='It has been a while since your last instrument order. We have new models and finishes to try, and we would be glad to send a sample.',
    lead_subject='Instruments for {lead_company}', pitch='builds instruments for shops, schools and brands, each one set up before it ships.',
    follow_subject='Following up on instruments', follow_on='instruments for your shop or school',
    news_ask='Reply if you would like a sample instrument to try.',
    adjust='We can change models, finishes or quantities to suit your budget.',
    next_step='and we will send your sample instrument.',
    meeting='sample play-test')
S['musical_instruments'] = {
    'trade_faq': (FAQ_T, ["How is an instrument order priced? By model, materials and quantity. We send a written quote once we have reviewed your request. Guide prices: [your price range].", "What is the minimum order? [Your minimum order quantity] per model. Ask about a mixed first order for a shop or school.", "How long does production take? Usually [your lead time] after you play and approve the sample instrument.", "Do you supply schools? Yes. Ask us about student models and class sets.", "How are instruments shipped? Cased and padded, to [your delivery area]. Freight terms are in the quote."]),
    'send_custom_builds_and_repairs': send('Send: custom build or repair', 'Your custom build or repair from {company}', 'Here are the details of your custom build or repair:',
        ['Customer: {f:customer}', 'Instrument: {f:instrument}', 'Due date: {f:due_date}', 'Hours quoted: {f:hours_quoted}'], 'We will tell you if anything changes the due date. If you have questions, reply here.'),
    'send_dealer_and_artist_agreements': send('Send: dealer or artist agreement', 'Your agreement details from {company}', 'Here are the key details of your dealer or artist agreement:',
        ['Dealer or artist: {f:counterparty}', 'Contract type: {f:contract_type}', 'Annual value: {f:annual_value}', 'Effective from: {f:effective_from}', 'End date: {f:ends_on}', 'Scope and service levels: {f:key_terms}', 'Notice period: {f:notice}', 'Signed by both parties: {f:signed}'], 'If anything does not match your copy, reply and we will check it.'),
    'send_warranty_claims': send('Send: warranty claim', 'Your instrument warranty claim', 'Here is the outcome of the warranty claim on your instrument:',
        ['Serial: {f:serial}', 'Instrument: {f:component}', 'Decision: {f:decision}', 'Claim date: {f:claim_date}', 'Claim value: {f:claim_value}', 'Root cause: {f:root_cause}'], 'If you have questions about the decision, reply and our workshop will explain.'),
    'trade_welcome': ('Welcome, in your words', 'Instruments your players pick up and keep',
        "Hello {name},\n\nWe build instruments for music shops, schools and instrument brands. Tell us what you need, and we will quote with a sample to play before you order.\n\nWhat you get with us:\n- Set up before shipping: each instrument is set up and checked before it leaves.\n- Seasoned materials: timbers and parts chosen to stay stable in your climate.\n- Play the sample: a sample for your staff or teachers to try first.\n- Private label options: your headstock logo, finishes and cases.\n- Spares and accessories: strings, heads, reeds and parts supplied with orders.\n\nReply any time with a question.\n\n{company}"),
}

# ---------------- jewelry
P['jewelry'] = dict(order='jewellery order', orders='jewellery orders', word='jewellery', site='workshop',
    mismatch='If the pieces or weights invoiced do not match what you received, reply and we will check.',
    replies_title='Jewellery replies',
    replies=["Thanks, I am checking with the workshop now.", "Could you send your order number so I can look it up?", "Sorry about this. Here is what we will do: ...", "Good, that is sorted. Anything else I can help with?"],
    office='Our workshop', renew_change='designs, metals or volumes',
    review_subject='How do you like your jewellery?', review_on='the finish, the stones and our service',
    thanks_title='Thank you after a purchase', thanks='Thank you for choosing {company}. We hope you love your piece and that it arrived just as you pictured it.',
    welcome_title='Welcome new jewellery customer', welcome='Thank you for your first order with {company}. Every piece comes with a record of its metal and stones, and our workshop is here if it ever needs care.',
    winback_subject='New pieces at {company}', winback='It has been a while since we last made something for you. We have new designs in the workshop, and we would be glad to show you.',
    lead_subject='Jewellery for {lead_company}', pitch='makes jewellery for brands and retailers, from CAD and sample to finished, checked pieces.',
    follow_subject='Following up on your jewellery', follow_on='your jewellery collection',
    news_ask='Reply if you would like to see any of it.',
    adjust='We can change the metal, stones or quantities to fit your price point.',
    next_step='and we will start on the CAD and sample.',
    meeting='design appointment')
S['jewelry'] = {
    'trade_faq': (FAQ_T, ["How is a jewellery piece priced? By metal, stones and quantity. We send a written quote once we have reviewed your request. Guide prices: [your price range].", "What is the minimum order per design? [Your minimum order quantity] per design. Ask about a small capsule run for a new collection.", "How long does a jewellery run take? Usually [your lead time] after you approve the cast and set sample.", "Do our designs stay private? Yes. Your designs are used only for your orders, and we can sign an NDA.", "How do you ship finished jewellery? Insured, to [your delivery area]. Freight and insurance terms are in the quote."]),
    'send_custom_orders': send('Send: custom order', 'Your custom piece from {company}', 'Here are the details of your custom piece:',
        ['Customer: {f:customer}', 'Design: {f:design}', 'Due date: {f:due_date}', 'Weight (g): {f:weight_g}', 'Advance received: {f:advance_received}'], 'We will let you know when it is ready. If anything looks wrong, reply and we will put it right.'),
    'send_jewellery_returns_repairs': send('Send: return or repair', 'Your return or repair at {company}', 'Here are the details of your return or repair:',
        ['Product or serial: {f:item}', 'Customer: {f:customer}', 'Reason: {f:reason}', 'Date: {f:returned}', 'Pieces returned: {f:pieces_returned}', 'Credit or cost: {f:credit_value}'], END),
    'send_responsible_sourcing': send('Send: responsible sourcing record', 'Responsible sourcing record from {company}', 'Here is the sourcing record for the metal and stones in your order:',
        ['Supplier: {f:supplier}', 'Material: {f:material}', 'Kimberley or RJC certificate: {f:kp_certificate}', 'Receipt date: {f:receipt_date}', 'Grams or carats: {f:grams_or_ct}', 'KYC and AML check done: {f:kyc_done}'], 'If you need copies of the certificates, reply and we will send them.'),
    'trade_welcome': ('Welcome, in your words', 'Your designs, made right, in the quantities you need',
        "Hello {name},\n\nWe make jewellery for brands, designers and retailers. Send sketches or CAD, and we will quote with metal, stone setting, sample and delivery.\n\nWhat you get with us:\n- CAD and sample first: we turn sketches into CAD and a sample before production.\n- Metal and stone records: each order lists metal purity, plating and stones used.\n- Setting checks: every piece checked for stone security and finish.\n- Small runs welcome: runs sized for growing brands.\n- Packaging and tags: optional boxes, cards and tags with your brand.\n\nReply any time with a question.\n\n{company}"),
    'pack_message': ('Piece ready to collect', "{company}: your piece is ready to collect. Please bring photo ID when you come in."),
    'abandoned': ('Left in basket', 'Your piece is still in your basket',
        "Hello {name},\n\nYou left a piece in your basket. We have saved it for you, so you can finish your order here: {basket_link}\n\n{company}"),
    'order_confirm': ('Online order confirmed', 'Your order {order_no} is confirmed',
        "Hello {name},\n\nThank you for your order. We are preparing your jewellery now and will email you as soon as it ships.\n\n{company}"),
    'shipped': ('Order shipped', 'Your jewellery is on its way',
        "Hello {name},\n\nYour order {order_no} has shipped. You can track it here: {tracking_link}\n\n{company}"),
}

# ---------------- watches
P['watches'] = dict(order='watch order', orders='watch orders', word='watch', site='workshop',
    mismatch='If the models or quantities invoiced do not match your delivery, reply and we will check.',
    replies_title='Watch order replies',
    replies=["Thanks, I am checking with the workshop now.", "Could you send your order number, and the case serial if it is about one watch?", "Sorry about this. Here is what we will do: ...", "Good, that is sorted. Anything else I can help with?"],
    office='Our workshop office', renew_change='models, dials or volumes',
    review_subject='How are the watches?', review_on='finish, accuracy and our service',
    thanks_title='Thank you after delivery', thanks='Thank you for your watch order. We hope every watch arrived safely and matches the approved sample.',
    welcome_title='Welcome new watch customer', welcome='Thank you for your first order with {company}. Your account manager will confirm the sample and production dates, and every batch is tested before it ships.',
    winback_subject='New movements and finishes at {company}', winback='It has been a while since your last watch order. We have new movements, cases and finishes to show you, and we would be glad to quote your next model.',
    lead_subject='Watches for {lead_company}', pitch='makes watches for brands and retailers, from movement choice to a full working sample.',
    follow_subject='Following up on your watch range', follow_on='your watch range',
    news_ask='Reply if you would like samples of anything here.',
    adjust='We can look at another movement, case material or quantity to fit your retail price.',
    next_step='and we will start on the sample watch.',
    meeting='sample review')
S['watches'] = {
    'trade_faq': (FAQ_T, ["How is a watch priced? By movement, materials and quantity. We send a written quote once we have reviewed your design. Guide prices: [your price range].", "What is the minimum order per model? [Your minimum order quantity] per model and dial. Ask about a limited first edition.", "How long does a watch run take? Usually [your lead time] after you approve the full sample watch.", "Does our design stay private? Yes. We can sign an NDA.", "How do you ship finished watches? Insured, to [your delivery area], boxed in your packaging. Freight terms are in the quote."]),
    'send_retailer_and_service_agreements': send('Send: retailer or service agreement', 'Your agreement details from {company}', 'Here are the key details of your retailer or service agreement:',
        ['Retailer: {f:retailer}', 'Contract type: {f:contract_type}', 'Contract value: {f:contract_value}', 'Start date: {f:starts_on}', 'End date: {f:ends_on}', 'Scope and service levels: {f:key_terms}', 'Notice period: {f:notice}', 'Executed copy held: {f:signed}'], 'If anything does not match your copy, reply and we will check it.'),
    'send_serial_registry': send('Send: serial and warranty record', 'Your watch serial and warranty record', 'Here is the registry record for your watch:',
        ['Case serial: {f:case_serial}', 'Retailer: {f:retailer}', 'Sold date: {f:sold_date}', 'Warranty months: {f:warranty_months}', 'Owner registered: {f:registered}'], 'Please keep this with your warranty card. If anything looks wrong, reply and we will correct it.'),
    'send_service_and_repairs': send('Send: service and repair', 'Your watch service from {company}', 'Here are the details of your watch service or repair:',
        ['Customer: {f:customer}', 'Serial number: {f:serial_no}', 'Service type: {f:service_type}', 'Days in shop: {f:days_in_shop}'], 'We will let you know when it is ready. If you have questions, reply here.'),
    'send_warranty_claims': send('Send: warranty claim', 'Your watch warranty claim', 'Here is the outcome of the warranty claim on your watch:',
        ['Serial: {f:serial}', 'Movement or part: {f:component}', 'Decision: {f:decision}', 'Claim date: {f:claim_date}', 'Claim value: {f:claim_value}', 'Root cause: {f:root_cause}'], 'If you have questions about the decision, reply and our watchmaker will explain.'),
    'trade_welcome': ('Welcome, in your words', 'Your watch brand, made with care',
        "Hello {name},\n\nWe make watches for brands and retailers. Send your design, and we will quote with movement, case, strap and sample.\n\nWhat you get with us:\n- Movement choice: options explained by cost and accuracy.\n- Case and dial to your design: materials, finish and printing to your files.\n- Water resistance tested: each batch tested to the rating you specify.\n- Sample watch first: a full working sample before production.\n- Brand packaging: boxes, cards and manuals.\n\nReply any time with a question.\n\n{company}"),
}

# ---------------- sporting_goods
P['sporting_goods'] = dict(order='sporting goods order', orders='sporting goods orders', word='sporting goods', site='factory',
    mismatch='If the items, sizes or quantities invoiced do not match your delivery, reply and we will check.',
    replies_title='Sports gear replies',
    replies=["Thanks, I am checking with production now.", "Could you send your order number so I can look it up?", "Sorry about this. Here is what we will do: ...", "Good, that is sorted. Anything else on your gear order?"],
    office='Our sales office', renew_change='products, sizes or season volumes',
    review_subject='How is the gear holding up?', review_on='quality, sizing and delivery before your season',
    thanks_title='Thank you after delivery', thanks='Thank you for your order. We hope the gear arrived in time for your season and in the right sizes.',
    welcome_title='Welcome new sports customer', welcome='Thank you for your first order with {company}. Your account manager will plan delivery back from your season start, and every batch is checked to your spec.',
    winback_subject='Planning for next season?', winback='It has been a while since your last order. If you are planning next season, send your product list now and we will plan delivery back from your start date.',
    lead_subject='Sports gear for {lead_company}', pitch='makes sporting goods for brands, clubs and shops, with production planned around your season.',
    follow_subject='Following up on your sports gear', follow_on='your sports gear',
    news_ask='Reply if you would like test samples of anything here.',
    adjust='We can change materials, branding or quantities to fit your budget.',
    next_step='and we will send test samples.',
    meeting='sample review')
S['sporting_goods'] = {
    'trade_faq': (FAQ_T, ["How are sporting goods priced? By product, materials and quantity. We send a written quote once we have reviewed your list. Guide prices: [your price range].", "What is the minimum order per item? [Your minimum order quantity] per product and colour. Ask about a small club or shop run.", "How long until goods are ready for our season? Usually [your lead time] after you test and approve samples, so plan back from your season start.", "Can you meet competition specs? Tell us the spec and we will confirm whether we can meet it.", "Where do you ship? To [your delivery area], packed by product and size. Freight terms are in the quote."]),
    'send_club_bulk_orders': send('Send: club bulk order', 'Your club order from {company}', 'Here are the details of your club order. Please check the branding before we start:',
        ['Club: {f:club}', 'Item: {f:item}', 'Due date: {f:due_date}', 'Units: {f:units}', 'Branding: {f:branding}'], END),
    'send_product_recalls': send('Send: recall update', 'Recall update from {company}', 'Here is the current status of the recall or field action:',
        ['Batch: {f:lot}', 'Class: {f:class}', 'Date opened: {f:opened}', 'Units distributed: {f:units_distributed}', 'Units recovered: {f:units_recovered}', 'Regulator notified: {f:regulator_notified}'], 'If your stock counts differ from ours, reply and we will reconcile them.'),
    'send_retailer_and_club_supply_agreements': send('Send: supply agreement', 'Your supply agreement from {company}', 'Here are the key details of your retailer or club supply agreement:',
        ['Customer: {f:customer}', 'Contract type: {f:contract_type}', 'Contract value: {f:contract_value}', 'Start date: {f:starts_on}', 'End date: {f:ends_on}', 'Key obligations: {f:key_terms}', 'Notice period: {f:notice}', 'Countersigned: {f:signed}'], 'If anything does not match your copy, reply and we will check it.'),
    'send_warranty_claims': send('Send: warranty claim', 'Your warranty claim from {company}', 'Here is the outcome of your warranty claim:',
        ['Serial: {f:serial}', 'Product: {f:component}', 'Decision: {f:decision}', 'Claim date: {f:claim_date}', 'Claim value: {f:claim_value}', 'Root cause: {f:root_cause}'], 'If you have questions about the decision, reply and we will explain.'),
    'trade_welcome': ('Welcome, in your words', 'Your gear in stock before the season starts',
        "Hello {name},\n\nWe make sporting goods for sports brands, clubs and shops. Send your product list, and we will quote with samples and delivery planned for your season.\n\nWhat you get with us:\n- Season-based schedule: production planned back from your season start date.\n- Performance checks: weight, size and stitching checked to your spec.\n- Your brand and colours: logos, team colours and packaging.\n- Samples first: test samples for players or coaches.\n- Mixed orders: different products combined in one shipment.\n\nReply any time with a question.\n\n{company}"),
}

# ---------------- household_products
P['household_products'] = dict(order='private label order', orders='private label orders', word='home care', site='plant',
    mismatch='If the cases or pack sizes invoiced do not match your delivery, reply and we will check.',
    replies_title='Home care order replies',
    replies=["Thanks, I am checking with the filling line now.", "Could you send your PO number and batch number so I can check?", "Sorry about this. Here is what we will do: ...", "Good, that is sorted. Anything else on your order?"],
    office='Our sales office', renew_change='formulas, pack sizes or volumes',
    review_subject='How is your home care range selling?', review_on='batch consistency, packaging and delivery',
    thanks_title='Thank you after delivery', thanks='Thank you for your order. We hope the cases arrived on time and every batch matches the approved sample.',
    welcome_title='Welcome new private label customer', welcome='Thank you for your first order with {company}. Your account manager will confirm the fill date, and every batch ships with its certificate of analysis.',
    winback_subject='New formulas at {company}', winback='It has been a while since your last fill with us. We have new formulas and pack options, and we would be glad to send samples.',
    lead_subject='Home care products for {lead_company}', pitch='makes and fills private label home care products, from formula to labelled case.',
    follow_subject='Following up on your home care range', follow_on='your home care range',
    news_ask='Reply if you would like samples of any new formula.',
    adjust='We can change the formula, pack size or fill quantity to reach your shelf price.',
    next_step='and we will send the sample and label proof.',
    meeting='product review')
S['household_products'] = {
    'trade_faq': (FAQ_T, ["How is a private label product priced? By formula, pack size and volume. We send a written quote once we have reviewed your request. Guide prices: [your price range].", "What is the minimum order per formula? [Your minimum order quantity] per formula and pack size. Ask about a smaller first fill to test the shelf.", "How long until filled, labelled stock is ready? Usually [your lead time] after you approve the sample and label proof.", "Can you match a product we sell now? We can develop a similar formula. We do not copy protected formulas or branding.", "Where can you send finished cases? Palletised, to [your delivery area]. Freight terms are in the quote."]),
    'send_dangerous_goods_shipments': send('Send: dangerous goods shipment', 'Dangerous goods shipment details from {company}', 'Here are the transport details for your dangerous goods shipment:',
        ['UN number: {f:un_number}', 'Class: {f:class}', 'Packing group: {f:packing_group}', 'Mode: {f:mode}', 'Ship date: {f:ship_date}', 'Shipped (kg): {f:kg}', 'DGSA checked: {f:dgsa_checked}'], 'Please keep this with your goods-in records. If anything looks wrong, reply before the goods arrive.'),
    'send_product_recalls': send('Send: recall update', 'Product recall update from {company}', 'Here is the current status of the recall or field action:',
        ['Batch: {f:lot}', 'Class: {f:class}', 'Date opened: {f:opened}', 'Units distributed: {f:units_distributed}', 'Units recovered: {f:units_recovered}', 'Regulator notified: {f:regulator_notified}'], 'If your stock counts differ from ours, reply and we will reconcile them.'),
    'send_retailer_and_private_label_agreements': send('Send: private label agreement', 'Your private label agreement from {company}', 'Here are the key details of your retailer or private label agreement:',
        ['Customer: {f:customer}', 'Contract type: {f:contract_type}', 'Contract value: {f:contract_value}', 'Effective from: {f:effective_from}', 'End date: {f:ends_on}', 'Scope and service levels: {f:key_terms}', 'Notice period: {f:notice}', 'Executed copy held: {f:signed}'], 'If anything does not match your copy, reply and we will check it.'),
    'trade_welcome': ('Welcome, in your words', 'Your own home care range on the shelf, fast',
        "Hello {name},\n\nWe make home care products for retailers, distributors and new brands. Pick from our formulas or bring your own, and we will quote with samples, filling and labels.\n\nWhat you get with us:\n- Our formulas or yours: start from our tested formulas or have us make yours.\n- Batch consistency: each batch checked for scent, colour, pH and viscosity against the approved sample.\n- Packaging sourced: bottles, triggers, caps and labels sourced and filled in one place.\n- Safety data ready: safety data sheets and label text prepared for [your market].\n- Small first runs: trial quantities so you can test the market.\n\nReply any time with a question.\n\n{company}"),
}

# ---------------- industrial_safety_equipment
P['industrial_safety_equipment'] = dict(order='PPE order', orders='PPE orders', word='PPE', site='warehouse',
    mismatch='If the items, sizes or quantities invoiced do not match your delivery, reply and we will check.',
    replies_title='PPE order replies',
    replies=["Thanks, I am checking this with our team now.", "Could you send your PO number so I can look it up?", "Sorry about this. Here is what we will do: ...", "Good, that is sorted. Anything else your site needs?"],
    office='Our sales office', renew_change='items, sizes or delivery schedule',
    review_subject='How is the PPE working on site?', review_on='fit, comfort and delivery',
    thanks_title='Thank you after delivery', thanks='Thank you for your PPE order. We hope everything arrived on time and fits your team well.',
    welcome_title='Welcome new PPE customer', welcome='Thank you for your first order with {company}. Your account manager will confirm delivery dates, and each item lists the standards it is tested to.',
    winback_subject='Time to restock your PPE?', winback='It has been a while since your last PPE order. If your site needs restocking or a new team needs kitting out, send us your list and we will quote.',
    lead_subject='PPE for {lead_company}', pitch='supplies PPE matched to your site hazards, with wear trials before you buy in bulk.',
    follow_subject='Following up on your PPE', follow_on='PPE for your site',
    news_ask='Reply if you would like trial samples of anything here.',
    adjust='We can change items, sizes or quantities to fit your headcount and budget.',
    next_step='and we will send trial samples.',
    meeting='site visit')
S['industrial_safety_equipment'] = {
    'trade_faq': (FAQ_T, ["How is PPE priced for our site? By protection level, sizes and quantity. We send a written quote once we have reviewed your request. Guide prices: [your price range].", "What is the minimum PPE order? [Your minimum order quantity] per item and size. Ask about trial sets for a wearer test.", "How long until the PPE is delivered? Usually [your lead time] after your team approves the trial samples, longer for custom branding.", "Do your products meet our standards? Each item lists the standards it is tested to. Check them against your site requirements.", "Can you deliver to several sites? Yes, to [your delivery area], split by site if needed. Freight terms are in the quote."]),
    'send_distributor_and_framework_agreements': send('Send: framework agreement', 'Your framework agreement from {company}', 'Here are the key details of your distributor or framework agreement:',
        ['Customer: {f:customer}', 'Contract type: {f:contract_type}', 'Annual value: {f:annual_value}', 'Start date: {f:starts_on}', 'End date: {f:ends_on}', 'Key terms and service levels: {f:key_terms}', 'Notice period: {f:notice}', 'Countersigned: {f:signed}'], 'If anything does not match your copy, reply and we will check it.'),
    'send_product_recalls': send('Send: recall update', 'PPE recall update from {company}', 'Here is the current status of the recall or field action. Please take affected items out of use:',
        ['Batch: {f:lot}', 'Class: {f:class}', 'Date opened: {f:opened}', 'Units distributed: {f:units_distributed}', 'Units recovered: {f:units_recovered}', 'Regulator notified: {f:regulator_notified}'], 'If your stock counts differ from ours, reply and we will reconcile them.'),
    'trade_welcome': ('Welcome, in your words', 'PPE that fits the job and the worker',
        "Hello {name},\n\nWe supply PPE to safety managers and buyers. Tell us the hazards and headcount, and we will quote with the right protection levels, sizes and samples for a trial.\n\nWhat you get with us:\n- Matched to your hazards: each item matched to the hazards you list, using the standards that apply in [your market].\n- Wear trials: samples for your workers to try before you buy in bulk.\n- Size planning: size runs based on your headcount, so stock matches your people.\n- Branding and colour: company logos and high-visibility colours on clothing.\n- Scheduled replenishment: regular deliveries so you do not run out.\n\nReply any time with a question.\n\n{company}"),
}


def build(short):
    T = common(P[short]); T.update(S[short])
    code = G + short
    src = json.load(open(os.path.join(ROOT, 'in', code + '.json'), encoding='utf-8'))
    out = []
    for r in src:
        v = T[r['key']]
        if r['kind'] == 'email': body = {'subject': v[1], 'body': v[2]}
        elif r['kind'] == 'canned': body = {'replies': v[1]}
        else: body = {'body': v[1]}
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': v[0], 'body': body})
    json.dump(out, open(os.path.join(ROOT, 'out', code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(short, len(out))


if __name__ == '__main__':
    for s in sys.argv[1:]: build(s)
