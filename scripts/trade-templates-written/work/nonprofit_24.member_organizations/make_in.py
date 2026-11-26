"""Rebuild in/<code>.json for this group from the SQL output (verified against the DB afterwards)."""
import json, os
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(os.path.dirname(HERE))
G = 'nonprofit_24.member_organizations.'
D = "\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}"

def E(mk, key, title, subject, body): return {"key": key, "body": {"body": body, "subject": subject}, "kind": "email", "title": title, "module_key": mk}
def S(mk, key, title, body): return {"key": key, "body": {"body": body}, "kind": "sms", "title": title, "module_key": mk}
def C(mk, key, title, replies): return {"key": key, "body": {"replies": replies}, "kind": "canned", "title": title, "module_key": mk}
def SEND(key, title, what, lines):
    return E('crm', key, 'Send: ' + title, 'Your %s details from {company}' % what,
             'Hello {name},\n\nHere are the details of your %s with us:\n\n' % what + '\n'.join(lines) + D)

def base(noun='donation', Noun='Donation', who='Donor', common_noun='donation'):
    return {
     'invoice_sent': E('accounting','invoice_sent','Invoice sent','Invoice {invoice_no} from {company}','Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.'),
     'receipt': E('accounting','receipt','Payment receipt','Thank you, payment received','Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.'),
     'reminder_1': E('accounting','reminder_1','Payment reminder (friendly)','Reminder: invoice {invoice_no} is due','Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.'),
     'reminder_2': E('accounting','reminder_2','Payment reminder (overdue)','Invoice {invoice_no} is now overdue','Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.'),
     'reminder_final': E('accounting','reminder_final','Final notice','Final notice: invoice {invoice_no}','Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.'),
     'common': C('chat','common','Saved replies',["Thanks, I am looking into this now.","Could you send your %s number so I can check?" % common_noun,"Sorry for the trouble. Here is what we will do: ...","Glad that is sorted. Anything else?"]),
     'auto_reply': S('chat','auto_reply','Out-of-hours reply','Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}.'),
     'renewal_due': E('contracts','renewal_due','Renewal coming up','Your agreement renews on {renewal_date}','Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.'),
     'birthday': E('crm','birthday','Birthday greeting','Happy birthday from {company}','Hello {name},\n\nEveryone at {company} wishes you a happy birthday.'),
     'review_ask': E('crm','review_ask','Ask for a review','How did we do?','Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot.'),
     'thank_you': E('crm','thank_you','Thank you after '+Noun,'Thank you from {company}','Hello {name},\n\nThank you for your %s. We hope everything was as you expected. Reply any time if not.' % noun),
     'welcome': E('crm','welcome','Welcome new '+who,'Welcome to {company}','Dear {name},\n\nThank you for supporting {company}. Here is what your gift makes possible, and how to change how you hear from us.'),
     'win_back': E('crm','win_back','Win back a lapsed '+who,'We miss you at {company}','Hello {name},\n\nIt has been a while since your last %s. Here is what is new, and we would love to see you again.' % noun),
     'pack_message': S('crm','pack_message','Impact update','{company}: thanks to supporters like you, {impact} this month.'),
     'thank_you_sms': S('crm','thank_you_sms','Donation thank you','Thank you {name} for your gift to {company}. It makes a real difference.'),
     'first_touch': E('discovery','first_touch','First touch to a lead','A quick idea for {lead_company}','Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?'),
     'follow_up': E('discovery','follow_up','Lead follow-up','Following up','Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.'),
     'newsletter': E('marketing','newsletter','Monthly newsletter','News from {company} this month','Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon.'),
     'offer': E('marketing','offer','Seasonal offer','{offer_title} at {company}','Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}.'),
     'offer_sms': S('marketing','offer_sms','Offer text','{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.'),
     'quote_follow': E('revenue','quote_follow','Quote follow-up','Any questions about your quote?','Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need.'),
     'quote_sent': E('revenue','quote_sent','Quote sent','Your quote from {company}','Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead.'),
     'confirmed': E('scheduler','confirmed','Booking confirmed','Your %s is booked for {date}' % noun,'Hello {name},\n\nYour %s is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.' % noun),
     'no_show': E('scheduler','no_show','Missed booking','We missed you today','Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?'),
     'recall': E('scheduler','recall','Time to book again','Time to book your next {service}','Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}'),
     'reminder': E('scheduler','reminder','Appointment reminder email','Reminder: {service} on {date}','Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}'),
     'reminder_24h': S('scheduler','reminder_24h','Reminder 24 hours before','Reminder: your %s with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange.' % noun),
     'reminder_2h': S('scheduler','reminder_2h','Reminder 2 hours before','See you at {time} today at {company}.'),
    }

def welcome(intro, items, subject):
    return E('crm','trade_welcome','Welcome, in your words',subject,'Hello {name},\n\n'+intro+'\n\nWhat you get with us:\n'+'\n'.join('- '+i for i in items)+'\n\nReply any time if you have a question.\n\n{company}')
def faq(r): return C('chat','trade_faq','Answers to common questions',r)

ORDER_HEAD = ['invoice_sent','receipt','reminder_1','reminder_2','reminder_final','common','trade_faq','auto_reply','renewal_due','birthday','review_ask']
ORDER_TAIL_STD = ['thank_you','trade_welcome','welcome','win_back','pack_message','thank_you_sms','first_touch','follow_up','newsletter','offer','offer_sms','quote_follow','quote_sent','confirmed','no_show','recall','reminder','reminder_24h','reminder_2h']
ORDER_TAIL_COOP = ['thank_you','trade_welcome','welcome','win_back','thank_you_sms','first_touch','follow_up','pack_message','newsletter','offer','offer_sms','quote_follow','quote_sent','confirmed','no_show','recall','reminder','reminder_24h','reminder_2h']

T = {}
T['professional_associations'] = (base(), [
 SEND('send_accredited_courses','accredited courses','accredited courses',['Provider: {f:provider}','Course: {f:course}','Accredited until: {f:accredited_until}','CPD hours awarded: {f:cpd_hours}','Reviewed this cycle: {f:reviewed}']),
 SEND('send_conference_registrations','conference registrations','conference registrations',['Conference: {f:conference}','Registration type: {f:registration_type}','Registered on: {f:registered_on}','Fee: {f:fee}']),
 SEND('send_cpd_compliance','cpd compliance','cpd compliance',['Year: {f:year}','CPD hours logged: {f:cpd_hours_logged}','Required hours: {f:required_hours}','Compliant: {f:compliant}']),
 SEND('send_exam_bookings','professional exam bookings','professional exam bookings',['Candidate: {f:candidate}','Paper: {f:paper}','Sitting date: {f:sitting}','Centre: {f:centre}','Exam fee: {f:fee}','Special arrangements: {f:special_arrangements}']),
 SEND('send_exam_results','professional exam results','professional exam results',['Candidate: {f:candidate}','Paper: {f:paper}','Sitting date: {f:sitting}','Marks: {f:marks}','Outcome: {f:outcome}','Appeal lodged: {f:appeal}']),
 SEND('send_member_marketing_consent','member data and marketing consent','member data and marketing consent',['Member: {f:member}','Purpose: {f:purpose}','Channel: {f:channel}','Consented on: {f:consented_on}','Members: {f:members}','Withdrawn on: {f:withdrawn_on}']),
 SEND('send_venue_sponsor_contracts','venue and sponsor contracts','venue and sponsor contracts',['Venue or sponsor: {f:party}','Agreement type: {f:agreement_type}','Value: {f:contract_value}','Room block attrition and cancellation terms: {f:attrition_terms}','Sponsor ethics check done: {f:ethics_check}','Event date: {f:event_date}']),
], faq(["Which grade should I apply for? It depends on your qualifications and experience. We will advise after you send the form.","How much does it cost? Fees by grade are at [your link].","Do I need a degree? Routes for [your entry routes] are in the criteria.","Will my employer pay? Many employers do. We can send an invoice to your company.","How long does approval take? Usually [your timeframe] once we have your documents."]),
 welcome("For practising and early-career [your profession] professionals. Find your membership grade before you apply.",["Recognised grades: Post-nominals and grades that show your level in [your profession].","CPD in one place: Courses, webinars and a log to record your learning hours.","Events and peer groups: Local and online groups by specialism.","Practice guidance: Standards and guides updated as [your profession] changes."],"Grow your standing in [your profession], with peers who get it"), ORDER_TAIL_STD)

T['trade_associations'] = (base(), [
 SEND('send_codes_of_practice','industry codes of practice','industry codes of practice',['Code: {f:code}','Issued on: {f:issued}','Member signatories: {f:signatories}','Review due: {f:review_due}','Compliance audited: {f:audited}']),
 SEND('send_exhibitor_sponsor_contracts','sponsorship and exhibitor contracts','sponsorship and exhibitor contracts',['Company: {f:company}','Agreement type: {f:agreement_type}','Stand area sqm: {f:stand_sqm}','Value: {f:contract_value}','Deposit paid: {f:deposit_paid}','Event date: {f:event_date}']),
 SEND('send_mark_licences','certification mark licences','certification mark licences',['Member company: {f:member}','Mark: {f:mark}','Expires on: {f:expires}','Products covered: {f:products_covered}','Audit passed: {f:audit_passed}']),
 SEND('send_member_companies','member companies','member companies',['Company: {f:company}','Sector: {f:sector}','Membership tier: {f:membership_tier}','Renewal date: {f:renewal_date}','Employees: {f:employees}']),
 SEND('send_member_company_data_consent','member data and consent','member data and consent',['Member company: {f:member_company}','Contact: {f:contact_name}','Purpose: {f:purpose}','Consented on: {f:consented_on}','Contacts: {f:contacts}']),
 SEND('send_trade_show_stands','trade show stands','trade show stands',['Exhibition: {f:exhibition}','Stand number: {f:stand_number}','Area sqm: {f:area_sqm}','Fee: {f:fee}']),
], faq(["How are fees set? By company size or turnover. Bands are at [your link].","Is there a minimum company size? No. [Your eligibility].","Can we join a working group straight away? Yes, once membership is active.","Do you represent us with regulators? We represent sector views. Individual disputes are outside our role.","Can we cancel? Membership is annual. Terms are at [your link]."]),
 welcome("For owners and managers of companies in [your sector]. Get company membership details and a call with our team.",["A seat in policy talks: Working groups that respond to [your regulators] on rules affecting [your sector].","Sector data: Member-only reports on [your market data].","Standards and guidance: Early sight of new standards and practical guides to meet them.","Buyer and trade introductions: Trade shows, buyer meetings and export missions with [your partners]."],"Shape the rules in [your sector] before they shape you"), ORDER_TAIL_STD)

T['chambers_of_commerce'] = (base(), [
 SEND('send_ata_carnets','ata carnets issued','ata carnets issued',['Holder: {f:holder}','Carnet reference: {f:carnet_ref}','Purpose: {f:purpose}','Goods value: {f:goods_value}','Expires on: {f:expires}','Discharged on return: {f:discharged}']),
 SEND('send_certificates_of_origin','certificates of origin','certificates of origin',['Certificate number: {f:certificate_number}','Exporter: {f:exporter}','Destination country: {f:destination_country}','Issued on: {f:issued_on}','Invoice value: {f:invoice_value}']),
 SEND('send_directory_listings','member directory listings','member directory listings',['Member: {f:member}','Sector: {f:sector}','Listed on: {f:listed}','Employees: {f:employees}','Premium listing: {f:premium}']),
 SEND('send_event_sponsor_contracts','event and sponsor contracts','event and sponsor contracts',['Sponsor, venue or partner: {f:party}','Agreement type: {f:agreement_type}','Value: {f:contract_value}','Benefits package: {f:benefits}','Event date: {f:event_date}']),
 SEND('send_member_data_consent','member data consent','member data consent',['Member business: {f:member}','Purpose: {f:purpose}','Channel: {f:channel}','Consented on: {f:consented_on}','Contacts: {f:contacts}']),
 SEND('send_member_dues','member dues','member dues',['Membership category: {f:category}','Paid on: {f:paid_on}','Membership year: {f:membership_year}','Dues amount: {f:dues_amount}']),
 SEND('send_trade_mediations','business dispute mediations','business dispute mediations',['Parties: {f:parties}','Dispute: {f:dispute}','Opened on: {f:opened}','Amount in dispute: {f:amount_in_dispute}','Settled: {f:settled}']),
], faq(["How much does membership cost? Fees depend on business size. Current rates are in the pack and at [your link].","Is it worth it for a very small business? Tell us what you need and we will say honestly which benefits you would use.","Can I attend an event before joining? Yes. The pack includes a guest place.","Do you help with exporting? Yes, through [your export services].","Can I cancel? Membership runs for [your term]. See our terms at [your link]."]),
 welcome("For owners and managers of businesses in [your area]. Get the membership pack and a guest place at our next event.",["Introductions that lead somewhere: Regular events and direct introductions to members in [your sectors].","Trade documents: Certificates of origin and export paperwork through [your chamber service].","Answers on rules: Helplines and briefings on employment, tax and trade changes.","A voice with decision makers: We put members' concerns to [your council / government] on issues like [your issue]."],"Meet local businesses that buy from you and back you"), ORDER_TAIL_STD)

T['labor_unions'] = (base(), [
 SEND('send_checkoff_data_consent','member data and check off consent','member data and check off consent',['Member: {f:member}','Consent: {f:consent_type}','Employer: {f:employer}','Consented on: {f:consented_on}','Members: {f:members}','Withdrawn on: {f:withdrawn_on}']),
 SEND('send_grievance_cases','grievance cases','grievance cases',['Employer: {f:employer}','Stage: {f:stage}','Raised on: {f:raised_on}','Members affected: {f:members_affected}','Grievance: {f:grievance}']),
 SEND('send_legal_assistance','legal assistance cases','legal assistance cases',['Member: {f:member}','Claim: {f:claim}','Opened on: {f:opened}','Compensation won: {f:compensation}','Outcome: {f:outcome}']),
 SEND('send_member_dues_collection','member dues collection','member dues collection',['Period: {f:period}','Method: {f:method}','Paid on: {f:paid_on}','Amount: {f:amount}','In arrears: {f:arrears}']),
 SEND('send_recognition_agreements','recognition and facilities agreements','recognition and facilities agreements',['Employer: {f:employer}','Agreement type: {f:agreement_type}','Bargaining unit: {f:bargaining_unit}','Members covered: {f:members_covered}','Facility time hours: {f:facility_hours}','Signed on: {f:signed_on}']),
 SEND('send_union_membership','union membership','union membership',['Member: {f:member}','Workplace: {f:workplace}','Joined on: {f:joined_on}','Monthly subscription: {f:monthly_subscription}','Shop steward: {f:shop_steward}']),
], faq(["How much are union fees? Fees depend on your pay. See [your link] or ask the organiser.","Will my employer know? Not from us. Your details are confidential.","Can you help with a problem I already have? Some support only applies to issues that start after you join. The organiser will explain.","Can I join if I am part-time or on a temporary contract? Yes, if you work in [your occupations].","Do I have to strike? Members vote on any action. We explain your rights and options."]),
 welcome("For people working in [your occupations]. Ask about joining and get a confidential call from an organiser.",["A rep at meetings: A trained rep can come with you to grievance and disciplinary meetings.","Legal help on work issues: Access to [your legal support] for work-related problems, within our rules.","A say in pay talks: Members vote on claims and offers at [your employer / sector].","Training and advice: Courses and guidance on your rights at work in [your country]."],"Someone in your corner when work goes wrong"), ORDER_TAIL_STD)

cb = base('transaction','Transaction','Member','transaction')
cb['pack_message'] = S('finance','pack_message','Dividend notice','{company}: the dividend of {rate} on your shares has been paid to your account.')
T['cooperatives'] = (cb, [
 SEND('send_buyer_offtake_contracts','buyer and offtake contracts','buyer and offtake contracts',['Buyer: {f:buyer}','Contract type: {f:contract_type}','Tonnes: {f:contract_tonnes}','Price and premium terms: {f:price_terms}','Pre finance included: {f:prefinance}','Ends on: {f:ends_on}']),
 SEND('send_input_loans','member input loans','member input loans',['Member: {f:member}','Input: {f:input}','Issued on: {f:issued}','Amount: {f:amount}','Recovered from produce: {f:recovered}']),
 SEND('send_machinery_hire_bookings','machinery pool bookings','machinery pool bookings',['Member: {f:member}','Machine: {f:machine}','Booked for: {f:booked_for}','Hours: {f:hours}','Hire charge: {f:charge}']),
 SEND('send_member_shares','member shares','member shares',['Member: {f:member}','Joined on: {f:joined_on}','Shares held: {f:shares_held}','Share value: {f:share_value}']),
 SEND('send_patronage_dividends','patronage dividends','patronage dividends',['Member: {f:member}','Year: {f:year}','Patronage value: {f:patronage_value}','Dividend paid: {f:dividend_paid}']),
 SEND('send_produce_intake','produce intake','produce intake',['Member: {f:member}','Produce: {f:produce}','Grade: {f:grade}','Intake date: {f:intake_date}','Quantity (kg): {f:quantity_kg}']),
 SEND('send_quality_grading','produce quality grading','produce quality grading',['Batch: {f:batch}','Grade: {f:grade}','Graded on: {f:graded_on}','Moisture (%): {f:moisture_percent}','Rejected (kg): {f:rejected_kg}']),
], faq(["How much does a share cost? The minimum share is [your share price]. Details are in the guide.","Can I get my money back if I leave? Our rules on withdrawing shares are at [your link]. We explain them before you join.","Is my share an investment? Shares are for membership, not speculation. Please read the guide and seek independent advice if unsure.","Can businesses join? [Yes / Your rules].","What do members have to do? Nothing beyond our rules. Taking part in meetings is encouraged, not required."]),
 welcome("For people and businesses in [your area] who want a fair deal and a vote. Get the member guide and share terms.",["One member, one vote: Every member votes on [your decisions] at the general meeting, whatever the size of their share.","Share of the surplus: When there is a surplus, members may receive [your dividend or rebate rules].","Better terms: Members get [your member benefits].","Clear rules: Our rules are published at [your link], in plain language."],"Own a share of the [your products or services] you already use"), ORDER_TAIL_COOP)

for short, (b, sends, fq, wl, tail) in T.items():
    b = dict(b); b['trade_faq'] = fq; b['trade_welcome'] = wl
    rows = [b[k] for k in ORDER_HEAD] + sends + [b[k] for k in tail]
    json.dump(rows, open(os.path.join(ROOT, 'in', G + short + '.json'), 'w', encoding='utf-8'), ensure_ascii=False)
    print(short, len(rows))
