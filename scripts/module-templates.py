"""Layered module templates -> supabase-migration-1160-module-templates-seed.sql

Scopes (most specific wins, resolved by core.templates_for):
  trade code (level 3)  >  industry code (level 2)  >  sector code (level 1)
  >  'pack:<pack>'  >  ''  (universal base)

Placeholders filled from the trade's pack vocabulary at read time:
  {customer} {customers} {item} {items} {order} {project} {trade}
{company} is left for the company's own name.

Edit the catalog here and rerun; never hand-edit the SQL.
"""
import json, os

U = {}  # (module, kind, key) -> (title, body)

def add(scope, module, kind, key, title, body):
    U.setdefault(scope, []).append((module, kind, key, title, body))

def email(scope, m, key, title, subject, body):
    add(scope, m, 'email', key, title, {'subject': subject, 'body': body})

def sms(scope, m, key, title, text):
    add(scope, m, 'sms', key, title, {'body': text})

def check(scope, m, key, title, items):
    add(scope, m, 'checklist', key, title, {'items': items})

def flow(scope, m, key, title, steps):
    add(scope, m, 'workflow', key, title, {'steps': steps})

def report(scope, m, key, title, measures, group_by, period='month'):
    add(scope, m, 'report', key, title, {'measures': measures, 'group_by': group_by, 'period': period})

def doc(scope, m, key, title, sections, fields):
    add(scope, m, 'document', key, title, {'sections': sections, 'fields': fields})

B = ''  # universal

# ---------------- Sales / money ----------------
doc(B, 'accounting', 'invoice', '{customer} invoice',
    ['Header with {company} details and tax number', '{customer} name and address', 'Lines: {item}, quantity, unit price, tax', 'Totals and tax summary', 'Payment terms and bank details'],
    ['invoice_no', 'issue_date', 'due_date', 'customer', 'lines', 'tax', 'total', 'payment_terms'])
doc(B, 'accounting', 'credit_note', 'Credit note',
    ['Original invoice reference', 'Reason for credit', 'Lines credited', 'New balance'],
    ['credit_no', 'invoice_ref', 'reason', 'lines', 'total'])
doc(B, 'accounting', 'statement', '{customer} statement',
    ['Opening balance', 'Invoices, payments and credits in date order', 'Ageing: current, 30, 60, 90+ days', 'Closing balance and how to pay'],
    ['customer', 'period_from', 'period_to', 'opening', 'closing'])
email(B, 'accounting', 'invoice_sent', 'Invoice sent', 'Invoice {invoice_no} from {company}',
      'Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.')
email(B, 'accounting', 'reminder_1', 'Payment reminder (friendly)', 'Reminder: invoice {invoice_no} is due',
      'Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.')
email(B, 'accounting', 'reminder_2', 'Payment reminder (overdue)', 'Invoice {invoice_no} is now overdue',
      'Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.')
email(B, 'accounting', 'reminder_final', 'Final notice', 'Final notice: invoice {invoice_no}',
      'Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.')
email(B, 'accounting', 'receipt', 'Payment receipt', 'Thank you, payment received',
      'Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.')
check(B, 'accounting', 'month_close', 'Month-end close',
      ['Reconcile every bank and card account', 'Post all supplier bills received', 'Raise invoices for all finished {orders}', 'Review unpaid invoices over 30 days', 'Post accruals and prepayments', 'Count stock or confirm stock value', 'Run depreciation', 'Review profit and loss against last month', 'Lock the period'])
check(B, 'accounting', 'year_end', 'Year-end close',
      ['Close all twelve months', 'Full stock count', 'Fixed asset register checked against the ledger', 'Bad debt review and write-offs', 'Payroll year-end returns filed', 'Trial balance sent to accountant', 'Tax return prepared'])
report(B, 'accounting', 'aged_debt', 'Who owes us', ['balance', 'days_overdue'], 'customer', 'today')
report(B, 'accounting', 'pnl_month', 'Profit by month', ['revenue', 'cost_of_sales', 'gross_margin', 'expenses', 'net_profit'], 'month')
flow(B, 'accounting', 'invoice_to_cash', 'Invoice to cash',
     ['{order} finished', 'Invoice raised', 'Invoice sent', 'Friendly reminder on due date', 'Overdue reminder after 7 days', 'Final notice after 21 days', 'Payment matched to bank'])

doc(B, 'revenue', 'quote', 'Quote for {customer}',
    ['Summary of what you will get', 'Lines: {item}, quantity, price', 'What is included and not included', 'Valid until date', 'How to accept'],
    ['quote_no', 'customer', 'valid_until', 'lines', 'total', 'terms'])
email(B, 'revenue', 'quote_sent', 'Quote sent', 'Your quote from {company}',
      'Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead.')
email(B, 'revenue', 'quote_follow', 'Quote follow-up', 'Any questions about your quote?',
      'Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need.')
flow(B, 'revenue', 'quote_to_order', 'Quote to {order}',
     ['Enquiry logged', 'Quote prepared', 'Quote approved internally (over limit)', 'Quote sent', 'Follow-up after 3 days', 'Accepted', '{order} created'])
report(B, 'revenue', 'win_rate', 'Quote win rate', ['quotes_sent', 'quotes_won', 'win_rate', 'average_value'], 'salesperson')
doc(B, 'contracts', 'service_agreement', 'Service agreement',
    ['Parties', 'Services and {items} covered', 'Fees and payment terms', 'Term and renewal', 'Responsibilities of each party', 'Liability and insurance', 'Termination', 'Signatures'],
    ['customer', 'start_date', 'end_date', 'fees', 'notice_period'])
doc(B, 'contracts', 'nda', 'Confidentiality agreement',
    ['Parties', 'What counts as confidential', 'Permitted use', 'Duration', 'Return of information', 'Signatures'],
    ['party', 'effective_date', 'duration_years'])
email(B, 'contracts', 'renewal_due', 'Renewal coming up', 'Your agreement renews on {renewal_date}',
      'Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.')
check(B, 'contracts', 'new_contract', 'Before signing a contract',
      ['Correct legal names of both parties', 'Fees and payment terms match the quote', 'Renewal and notice period clear', 'Liability cap agreed', 'Insurance certificates on file', 'Approved by the person with signing authority'])

# ---------------- Customers ----------------
email(B, 'crm', 'welcome', 'Welcome new {customer}', 'Welcome to {company}',
      'Hello {name},\n\nThank you for choosing {company}. Here is what happens next and how to reach us if you need anything.')
email(B, 'crm', 'thank_you', 'Thank you after {order}', 'Thank you from {company}',
      'Hello {name},\n\nThank you for your {order}. We hope everything was as you expected. Reply any time if not.')
email(B, 'crm', 'review_ask', 'Ask for a review', 'How did we do?',
      'Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot.')
email(B, 'crm', 'win_back', 'Win back a lapsed {customer}', 'We miss you at {company}',
      'Hello {name},\n\nIt has been a while since your last {order}. Here is what is new, and we would love to see you again.')
email(B, 'crm', 'birthday', 'Birthday greeting', 'Happy birthday from {company}',
      'Hello {name},\n\nEveryone at {company} wishes you a happy birthday.')
sms(B, 'crm', 'thank_you_sms', 'Thank-you text', 'Thanks for your {order} with {company}, {name}. Reply here if you need anything.')
check(B, 'crm', 'new_customer', 'New {customer} set-up',
      ['Full name and contact details', 'Consent to messages recorded', 'Billing address and tax number', 'Payment terms set', 'Source of enquiry recorded', 'Welcome message sent'])
flow(B, 'crm', 'enquiry', 'Enquiry to first {order}',
     ['Enquiry received', 'Reply within one working hour', 'Needs understood', 'Quote or booking offered', 'Follow-up after 2 days', 'First {order}'])
report(B, 'crm', 'repeat', 'Repeat {customers}', ['customers', 'repeat_rate', 'average_spend', 'lifetime_value'], 'month')
report(B, 'crm', 'lapsed', 'Lapsed {customers}', ['last_order_date', 'lifetime_value'], 'customer', 'today')
email(B, 'discovery', 'first_touch', 'First touch to a lead', 'A quick idea for {lead_company}',
      'Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?')
email(B, 'discovery', 'follow_up', 'Lead follow-up', 'Following up',
      'Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.')
check(B, 'discovery', 'qualify', 'Qualify a lead', ['Real need confirmed', 'Budget range known', 'Decision maker named', 'Timeline agreed', 'Next step booked'])
email(B, 'marketing', 'newsletter', 'Monthly newsletter', 'News from {company} this month',
      'Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon.')
email(B, 'marketing', 'offer', 'Seasonal offer', '{offer_title} at {company}',
      'Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}.')
sms(B, 'marketing', 'offer_sms', 'Offer text', '{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.')
check(B, 'marketing', 'campaign', 'Before sending a campaign',
      ['Audience only includes people who agreed to messages', 'Subject line under 50 characters', 'One clear action', 'Links tested', 'Unsubscribe link present', 'Sent to yourself first'])
report(B, 'marketing', 'channels', 'Where {customers} come from', ['leads', 'conversions', 'conversion_rate', 'cost_per_customer'], 'source')
add(B, 'social', 'post', 'weekly', 'Weekly post ideas',
    {'ideas': ['Behind the scenes at {company}', 'A {customer} story (with permission)', 'Most popular {item} this week', 'A quick tip about {trade}', 'Meet the team', 'Answer a common question']})
check(B, 'social', 'reply', 'Replying to reviews', ['Reply within 24 hours', 'Thank them by name', 'Fix the issue privately if negative', 'Never argue in public', 'Log complaints in the complaints register'])
sms(B, 'chat', 'auto_reply', 'Out-of-hours reply', 'Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}.')
add(B, 'chat', 'canned', 'common', 'Saved replies',
    {'replies': ['Thanks, I am looking into this now.', 'Could you send your {order} number so I can check?', 'Sorry for the trouble. Here is what we will do: ...', 'Glad that is sorted. Anything else?']})
check(B, 'chat', 'complaint', 'Handling a complaint', ['Acknowledge within one hour', 'Log it with the {order} reference', 'Agree a fix and a date', 'Do what you promised', 'Check the {customer} is happy', 'Note the root cause'])

# ---------------- Bookings / meetings ----------------
sms(B, 'scheduler', 'reminder_24h', 'Reminder 24 hours before', 'Reminder: your {order} with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange.')
sms(B, 'scheduler', 'reminder_2h', 'Reminder 2 hours before', 'See you at {time} today at {company}.')
email(B, 'scheduler', 'confirmed', 'Booking confirmed', 'Your {order} is booked for {date}',
      'Hello {name},\n\nYour {order} is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.')
email(B, 'scheduler', 'no_show', 'Missed booking', 'We missed you today',
      'Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?')
check(B, 'scheduler', 'policy', 'Booking policy set-up', ['Opening hours entered', 'Slot length per {item}', 'Buffer between bookings', 'Cancellation notice period', 'No-show fee decided', 'Deposit rule for large bookings'])
report(B, 'scheduler', 'utilisation', 'How full we are', ['slots', 'booked', 'utilisation', 'no_shows', 'no_show_rate'], 'resource', 'week')
email(B, 'meetings', 'invite', 'Meeting invite', '{title} on {date}',
      'Hello,\n\nYou are invited to {title} on {date} at {time}. Agenda:\n{agenda}')
add(B, 'meetings', 'agenda', 'weekly', 'Weekly team meeting agenda',
    {'items': ['Last week numbers (sales, cash, {orders})', 'Problems and complaints', 'This week priorities', 'Who needs help', 'Actions and owners']})

# ---------------- Stock / buying ----------------
doc(B, 'procurement', 'purchase_order', 'Purchase order',
    ['Supplier details', 'Delivery address and date', 'Lines: item, quantity, agreed price', 'Terms'],
    ['po_no', 'supplier', 'delivery_date', 'lines', 'total'])
email(B, 'procurement', 'po_sent', 'Purchase order to supplier', 'Purchase order {po_no} from {company}',
      'Hello,\n\nPlease find purchase order {po_no}. Please confirm the delivery date by reply.')
email(B, 'procurement', 'rfq', 'Request for quote', 'Request for quote from {company}',
      'Hello,\n\nPlease quote for the items listed below, with price, lead time and minimum order, by {reply_by}.')
flow(B, 'procurement', 'request_to_pay', 'Request to pay',
     ['Request raised', 'Approved by budget holder', 'Purchase order sent', 'Goods received and checked', 'Supplier bill matched to order and delivery', 'Paid on due date'])
check(B, 'procurement', 'new_supplier', 'New supplier check', ['Legal name and tax number', 'Bank details confirmed by phone', 'Insurance and licences on file', 'Payment terms agreed', 'Two quotes compared'])
check(B, 'inventory', 'stock_count', 'Stock count', ['Freeze movements during the count', 'Count each location twice for high-value items', 'Record damaged and expired stock separately', 'Investigate differences over 2%', 'Post the adjustment with a reason'])
check(B, 'inventory', 'goods_in', 'Goods received', ['Check against purchase order', 'Count and inspect for damage', 'Check expiry or batch numbers', 'Put away to the right location', 'Report shortages to supplier the same day'])
report(B, 'inventory', 'reorder', 'What to reorder', ['on_hand', 'reorder_point', 'on_order', 'suggested_qty'], 'item', 'today')
report(B, 'inventory', 'slow', 'Slow and dead stock', ['on_hand_value', 'days_since_sale'], 'item', 'today')
check(B, 'supply_chain', 'delivery', 'Outbound delivery', ['Picked against the {order}', 'Packed and labelled', 'Delivery note printed', 'Tracking sent to {customer}', 'Proof of delivery captured'])
report(B, 'supply_chain', 'on_time', 'On-time delivery', ['deliveries', 'on_time', 'on_time_rate', 'average_lead_time'], 'supplier')

# ---------------- Shop / POS / online ----------------
check(B, 'pos', 'open', 'Opening the till', ['Count the float', 'Card terminal connected', 'Receipt paper loaded', 'Prices and offers up to date', 'Shelf or display checked'])
check(B, 'pos', 'close', 'Closing the till', ['Count cash and record differences', 'Card terminal end-of-day', 'Bank the takings', 'Refunds and voids reviewed', 'Lock up'])
report(B, 'pos', 'daily', 'Daily takings', ['sales', 'transactions', 'average_sale', 'refunds'], 'hour', 'today')
email(B, 'ecommerce', 'order_confirm', 'Online {order} confirmed', 'Your {order} {order_no} is confirmed',
      'Hello {name},\n\nThank you for your {order}. We will tell you when it ships.')
email(B, 'ecommerce', 'shipped', '{order} shipped', 'Your {order} is on the way',
      'Hello {name},\n\nYour {order} {order_no} has shipped. Track it here: {tracking_link}')
email(B, 'ecommerce', 'abandoned', 'Left in basket', 'You left something in your basket',
      'Hello {name},\n\nYour basket is saved. Complete your {order} here: {basket_link}')
check(B, 'ecommerce', 'returns', 'Processing a return', ['Within the returns period', 'Item condition checked', 'Refund or exchange agreed', 'Stock returned to sellable or written off', 'Refund sent and {customer} told'])
check(B, 'shop', 'product_launch', 'New {item} launch', ['Name, price and tax set', 'Photos and description', 'Stock received', 'Shown on till and online', 'Staff told about it'])
report(B, 'shop', 'best_sellers', 'Best sellers', ['units', 'sales', 'margin'], 'item')
add(B, 'subscriptions', 'plan', 'monthly', 'Monthly plan',
    {'interval': 'month', 'trial_days': 0, 'notice_days': 30, 'includes': ['Regular {item}', 'Priority booking']})
email(B, 'subscriptions', 'renewal', 'Renewal notice', 'Your plan renews on {renewal_date}',
      'Hello {name},\n\nYour {plan} plan renews on {renewal_date} for {amount}. No action needed.')
email(B, 'subscriptions', 'failed', 'Payment failed', 'We could not take your payment',
      'Hello {name},\n\nYour payment for {plan} did not go through. Please update your card here: {link}')
email(B, 'subscriptions', 'cancel', 'Cancellation confirmed', 'Your plan has been cancelled',
      'Hello {name},\n\nYour {plan} plan ends on {end_date}. We are sorry to see you go; reply to tell us why if you have a moment.')
report(B, 'subscriptions', 'mrr', 'Monthly recurring revenue', ['mrr', 'new', 'churned', 'churn_rate'], 'month')
add(B, 'partners', 'agreement', 'referral', 'Referral partner terms',
    {'commission_pct': 10, 'paid': 'monthly after the {customer} pays', 'length_months': 12})
email(B, 'partners', 'statement', 'Partner commission statement', 'Your commission for {month}',
      'Hello {name},\n\nYour commission for {month} is {amount} from {count} referrals. Payment goes out on {pay_date}.')
add(B, 'partners_portal', 'page', 'welcome', 'Partner welcome page', {'sections': ['How referrals work', 'Your link', 'Your earnings', 'Marketing material']})
add(B, 'marketplace', 'policy', 'seller', 'Seller rules', {'items': ['Listings must be accurate', 'Ship within 2 working days', 'Answer buyers within 24 hours', 'Commission on every sale']})

# ---------------- People ----------------
check(B, 'hr', 'onboarding', 'New starter onboarding',
      ['Contract signed', 'ID and right-to-work checked', 'Bank details for payroll', 'Emergency contact', 'Uniform or equipment issued', 'System logins created', 'Health and safety induction', 'Introduced to the team', 'First-week check-in booked'])
check(B, 'hr', 'leaver', 'Leaver checklist', ['Resignation or notice recorded', 'Final pay and holiday calculated', 'Equipment returned', 'Logins removed', 'Exit interview', 'Reference policy explained'])
doc(B, 'hr', 'offer_letter', 'Offer letter',
    ['Role and start date', 'Pay and pay frequency', 'Working hours', 'Probation period', 'Holiday entitlement', 'Conditions of offer'],
    ['candidate', 'role', 'start_date', 'pay', 'hours'])
doc(B, 'hr', 'warning', 'Written warning',
    ['What happened and when', 'The standard expected', 'Support offered', 'Review date', 'Right to appeal'],
    ['employee', 'date', 'reason', 'review_date'])
email(B, 'hr', 'leave_approved', 'Leave approved', 'Your leave is approved',
      'Hello {name},\n\nYour leave from {from} to {to} is approved. Enjoy your time off.')
report(B, 'hr', 'absence', 'Absence', ['days_absent', 'absence_rate', 'episodes'], 'employee')
check(B, 'workforce', 'hiring', 'Hiring a new person', ['Role and pay agreed', 'Job advert posted', 'Shortlist against the must-haves', 'Two interviews', 'References checked', 'Offer letter sent'])
add(B, 'workforce', 'job_ad', 'standard', 'Job advert', {'sections': ['About {company}', 'The role', 'What you will do', 'What you need', 'Pay and benefits', 'How to apply']})
add(B, 'workforce', 'interview', 'standard', 'Interview questions',
    {'questions': ['Tell me about a time you dealt with an unhappy {customer}.', 'What would you do in your first week?', 'Describe a mistake you made and what you changed.', 'Why {trade}?', 'What questions do you have for us?']})
check(B, 'compensation', 'pay_review', 'Annual pay review', ['Market rates checked', 'Budget agreed', 'Performance notes gathered', 'Fairness check across similar roles', 'Letters sent before the change date'])
check(B, 'learning', 'induction', 'Induction training', ['Company values and rules', 'Health and safety', 'How we serve {customers}', 'Systems and tills', 'Shadow an experienced colleague'])
add(B, 'learning', 'course', 'customer_service', 'Course: serving {customers} well', {'lessons': ['Greeting and first impressions', 'Listening and asking', 'Handling complaints', 'Following up']})
check(B, 'school', 'term_start', 'Start of term', ['Classes and timetables set', 'Fees invoiced', 'Parent contacts checked', 'Medical and allergy notes reviewed', 'Staff rota set'])
email(B, 'school', 'fee_reminder', 'Fee reminder', 'Term fees due on {due_date}',
      'Dear parent,\n\nThe fees for {student} for this term ({amount}) are due on {due_date}.')
check(B, 'travel', 'trip', 'Business trip', ['Trip approved', 'Travel and hotel booked within policy', 'Per diem agreed', 'Receipts photographed', 'Expense claim within 7 days of return'])
check(B, 'spend', 'expense', 'Submitting an expense', ['Receipt attached', 'Business reason written', 'Right category and project', 'Within policy limits', 'Submitted within 30 days'])
add(B, 'spend', 'policy', 'standard', 'Spend policy', {'limits': {'meal_per_day': 50, 'hotel_per_night': 150, 'needs_approval_over': 500}})

# ---------------- Operations ----------------
check(B, 'projects', 'kickoff', '{project} kick-off', ['Scope written and agreed', 'Budget and billing method set', 'Milestones and dates', 'Team and roles', 'Risks listed', 'First invoice point agreed'])
check(B, 'projects', 'closeout', '{project} close-out', ['All work signed off by {customer}', 'Final invoice sent', 'Unbilled time reviewed', 'Lessons learned noted', 'Files archived'])
add(B, 'projects', 'template', 'standard', 'Standard {project}', {'phases': ['Plan', 'Do', 'Check', 'Hand over'], 'billing': 'milestones'})
report(B, 'projects', 'profit', '{project} profit', ['budget', 'actual_cost', 'billed', 'margin'], 'project')
check(B, 'field', 'job', 'On-site job', ['Arrive in the time window and text the {customer}', 'Risk check before starting', 'Photos before and after', 'Parts used recorded', '{customer} signs off', 'Invoice or payment taken on site'])
sms(B, 'field', 'on_way', 'Technician on the way', '{company}: {technician} is on the way and should arrive around {eta}.')
report(B, 'field', 'first_fix', 'First-time fix', ['jobs', 'fixed_first_visit', 'first_fix_rate', 'average_time_on_site'], 'technician')
check(B, 'manufacturing', 'batch', 'Production batch', ['Materials picked against the bill of materials', 'Machine set-up checked', 'First item inspected', 'In-process checks logged', 'Output and scrap recorded', 'Batch released by quality'])
report(B, 'manufacturing', 'yield', 'Yield and scrap', ['planned', 'produced', 'scrap', 'yield'], 'product')
check(B, 'iot', 'device', 'New device set-up', ['Device registered with location', 'Normal range set', 'Alert recipients chosen', 'Test reading received'])
check(B, 'mobile', 'rollout', 'Mobile app roll-out', ['Staff invited', 'Logins tested on their phones', 'Offline mode explained', 'Who to call for help'])

# ---------------- Control ----------------
check(B, 'governance', 'policy_pack', 'Core policies', ['Health and safety', 'Data protection and privacy', 'Anti-bribery', 'Whistleblowing (speak up)', 'Equality and conduct', 'Information security'])
check(B, 'compliance', 'licences', 'Licences and permits', ['Trade licence current', 'Tax registration current', 'Insurance certificates current', 'Industry permits listed with expiry dates', 'Reminders set 60 days before expiry'])
check(B, 'audit', 'internal', 'Internal audit', ['Scope and sample chosen', 'Evidence collected', 'Findings rated', 'Owners and dates for actions', 'Follow-up booked'])
check(B, 'docs', 'filing', 'Document filing', ['Named by date and {customer} or supplier', 'Signed copies stored', 'Retention period set', 'Access limited to who needs it'])
doc(B, 'docs', 'letter', 'Letterhead letter', ['{company} letterhead', 'Recipient', 'Subject', 'Body', 'Signature'], ['to', 'subject', 'body'])
check(B, 'tax', 'return', 'Before filing a tax return', ['All sales and purchases posted', 'Tax codes on every line checked', 'Imports and reverse charge reviewed', 'Figures match the ledger', 'Payment scheduled before the deadline'])
check(B, 'sustainability', 'monthly', 'Monthly footprint', ['Electricity bills entered', 'Fuel used entered', 'Waste weights entered', 'Water use entered', 'Compare with last year'])
check(B, 'security', 'access_review', 'Quarterly access review', ['Leavers removed', 'Admin rights limited', 'Two-step sign-in on for admins', 'Shared logins removed'])
check(B, 'access', 'roles', 'Setting up roles', ['One role per job, not per person', 'Owner keeps admin', 'Money approvals split from money entry', 'Review every quarter'])

# ---------------- Finance / planning ----------------
check(B, 'finance', 'cash_week', 'Weekly cash check', ['Bank balances today', 'Money due in next 4 weeks', 'Bills and payroll due', 'Gap or surplus', 'Chase the biggest overdue {customers}'])
report(B, 'finance', 'cash_forecast', '13-week cash', ['opening', 'in', 'out', 'closing'], 'week', 'week')
check(B, 'planning', 'budget', 'Annual budget', ['Last year actuals by month', 'Sales plan by {item} group', 'Staff plan', 'Price changes', 'Big purchases', 'Owner sign-off'])
add(B, 'forecasting', 'model', 'baseline', 'Baseline sales forecast', {'method': 'last 12 months with seasonality', 'horizon_months': 12})
add(B, 'scenarios', 'scenario', 'downside', 'Downside scenario', {'sales_change_pct': -20, 'cost_change_pct': 0, 'note': 'What if sales drop by a fifth?'})
add(B, 'scenarios', 'scenario', 'growth', 'Growth scenario', {'sales_change_pct': 25, 'cost_change_pct': 10, 'note': 'Hire one more person and grow sales by a quarter'})

# ---------------- Platform ----------------
check(B, 'setup', 'go_live', 'Go-live', ['Company details and logo', 'Tax settings for your country', 'Opening balances', '{items} and prices loaded', '{customers} imported', 'Invoice template chosen', 'Team invited'])
add(B, 'import', 'mapping', 'customers', 'Import {customers}', {'columns': ['name', 'email', 'phone', 'address', 'tax_number', 'balance']})
add(B, 'import', 'mapping', 'items', 'Import {items}', {'columns': ['name', 'code', 'unit', 'price', 'cost', 'tax_code', 'on_hand']})
check(B, 'integrations', 'connect', 'Connecting an app', ['Use a key with the least rights', 'Test with one record first', 'Turn on error alerts', 'Note who owns the connection'])
check(B, 'team', 'invite', 'Inviting the team', ['One login per person', 'Right role for each', 'Two-step sign-in on', 'Welcome note with where to start'])
add(B, 'analytics', 'dashboard', 'owner', 'Owner dashboard', {'tiles': ['Sales this month', 'Cash in bank', 'Who owes us', '{orders} this week', 'Top {items}', 'New {customers}']})
add(B, 'ceo', 'review', 'monthly', 'Monthly business review', {'sections': ['Numbers against plan', 'What went well', 'What went wrong and why', 'Decisions needed', 'Next month focus']})
add(B, 'morning', 'brief', 'owner', 'Morning brief', {'sections': ["Today's {orders}", 'Money in yesterday', 'Overdue items', 'Staff off today']})
add(B, 'brain', 'rule', 'overdue', 'Overdue chaser rule', {'when': 'invoice 7 days overdue', 'then': 'send reminder_2'})
add(B, 'assistant', 'prompt', 'starters', 'Questions to ask', {'items': ['Who owes us the most?', 'What sold best last month?', 'Which {customers} have not come back?', 'Where did costs go up?']})
check(B, 'discuss', 'channels', 'Team chat channels', ['#general for news', '#{orders} for today\'s work', '#problems for issues', 'No customer personal data in chat'])
check(B, 'developer_api', 'key', 'Issuing an API key', ['Name the key after its use', 'Least rights', 'Expiry date', 'Stored in a secret store, never in code'])
check(B, 'countries', 'new_country', 'Selling in a new country', ['Tax registration needed?', 'E-invoicing rules', 'Currency and bank account', 'Local terms and language', 'Payroll if hiring there'])
check(B, 'industries', 'tailor', 'Tailor for your trade', ['Pick your exact trade', 'Review the starter {items}', 'Check the go-live steps', 'Turn on the screens you need'])

# ---------------- Sector overrides (level 1) ----------------
SECTOR_RULES = {
 'healthcare_13': ['Professional registration for every clinician current', 'Clinical waste contract and records', 'Patient consent recorded before treatment', 'Medical records kept securely and retained', 'Infection control audit each month', 'Medicine and controlled drug log', 'Equipment servicing and calibration dates'],
 'hospitality_18': ['Food hygiene certificate displayed', 'Allergen information for every dish', 'Fridge and freezer temperatures logged twice a day', 'Fire safety check and drill', 'Alcohol licence and responsible service', 'Guest data handled privately'],
 'construction_5': ['Site risk assessment and method statement', 'Permits to work for hot work and heights', 'Workers trained and carded', 'Scaffold and lifting inspections logged', 'Subcontractor insurance on file', 'Retention and payment notices tracked'],
 'manufacturing_4': ['Machine guarding checked', 'Lock-out procedure in use', 'Quality records per batch', 'Hazardous substances register', 'Waste and emissions permits', 'Product safety and labelling rules'],
 'wholesale_7': ['Price and offer labels accurate', 'Consumer returns rights followed', 'Age-restricted sales checks', 'Product safety recalls monitored', 'Weights and measures checked'],
 'transportation_8': ['Driver licences and hours checked', 'Vehicle inspections before each shift', 'Tachograph or log records kept', 'Dangerous goods rules', 'Cargo insurance current'],
 'real_6': ['Tenancy deposits protected', 'Gas, electrical and fire certificates per property', 'Anti-money-laundering checks on buyers and tenants', 'Repairs logged with response times', 'Client money kept separate'],
 'education_14': ['Safeguarding lead named and trained', 'Staff background checks', 'Attendance recorded every session', 'Medical and allergy plans', 'Parent consent for trips and photos'],
 'banking_11': ['Know-your-customer checks on every account', 'Anti-money-laundering monitoring', 'Suspicious activity reporting', 'Capital and liquidity reports', 'Complaints handled within the regulator deadline'],
 'insurance_12': ['Policy wording approved', 'Claims handled within deadlines', 'Fair treatment of policyholders', 'Agent licences current', 'Solvency reporting'],
 'agriculture_1': ['Spray and fertiliser records', 'Animal health and movement records', 'Water abstraction limits', 'Worker welfare and housing', 'Traceability from field to buyer'],
 'mining_2': ['Mine safety plan', 'Explosives storage licence', 'Environmental monitoring', 'Rehabilitation bond', 'Gas and dust readings'],
 'energy_3': ['Generation or supply licence', 'Grid connection terms', 'Metering accuracy', 'Hazard and outage reporting', 'Environmental consents'],
 'information_9': ['Data protection policy and records of processing', 'Security patching', 'Backups tested', 'Customer data processing agreements', 'Uptime and incident reporting'],
 'telecommunications_10': ['Operating licence', 'Lawful intercept obligations', 'Number porting rules', 'Customer complaint scheme', 'Network outage reporting'],
 'professional_15': ['Professional indemnity insurance', 'Engagement letter for every client', 'Conflict of interest check', 'Client money rules', 'Continuing education hours'],
 'administrative_16': ['Client data processing agreements', 'Staff background checks', 'Service levels tracked', 'Subcontractor terms'],
 'marketing_17': ['Consent for every marketing message', 'Ad claims can be proven', 'Influencer posts labelled as ads', 'Client approval before publishing'],
 'sports_19': ['Instructor qualifications current', 'Equipment safety checks', 'Member health questionnaire', 'First aider on duty', 'Pool or water testing'],
 'entertainment_20': ['Event licence', 'Crowd capacity and stewarding', 'Music and content licences', 'Performer contracts', 'Ticket refund rules'],
 'automotive_21': ['Workshop and garage licence', 'Waste oil and parts disposal', 'Customer approval before extra work', 'Vehicle history checked on sales', 'Lift and equipment inspections'],
 'environmental_22': ['Waste carrier licence', 'Waste transfer notes', 'Site permits', 'Emissions and water monitoring', 'Hazardous waste tracking'],
 'government_23': ['Procurement rules followed', 'Freedom of information requests logged', 'Public spending published', 'Records retention schedule'],
 'nonprofit_24': ['Charity registration current', 'Restricted funds tracked separately', 'Gift aid or donation receipts', 'Trustee meetings minuted', 'Safeguarding policy'],
 'legal_25': ['Practising certificates current', 'Client identity and source of funds', 'Conflict checks', 'Client account reconciliation', 'File retention'],
 'specialized_26': ['Specific licences for your activity listed', 'Insurance matched to new risks', 'Data and safety rules reviewed each quarter'],
}
for s, items in SECTOR_RULES.items():
    check(s, 'compliance', 'licences', 'Licences and rules for your sector', items)

# Healthcare sector: deeper overrides
H = 'healthcare_13'
email(H, 'crm', 'welcome', 'Welcome new {customer}', 'Welcome to {company}',
      'Dear {name},\n\nThank you for registering with {company}. Please complete your medical history form before your first {order}, and bring a list of any medicines you take.')
email(H, 'crm', 'review_ask', 'Ask for feedback', 'How was your visit?',
      'Dear {name},\n\nWe hope your recent {order} went well. Your feedback helps us improve care. It takes one minute.')
sms(H, 'scheduler', 'reminder_24h', 'Appointment reminder', 'Reminder: your appointment at {company} is tomorrow at {time}. Reply C to confirm or call us to change it. Please arrive 10 minutes early.')
check(H, 'hr', 'onboarding', 'New clinical starter', ['Professional registration verified', 'Background check cleared', 'Vaccination status recorded', 'Infection control training', 'Records system and privacy training', 'Contract signed', 'Shadow shifts booked'])
doc(H, 'docs', 'consent', 'Treatment consent form',
    ['{customer} details', 'Proposed {item} explained', 'Risks, benefits and alternatives', 'Cost estimate', 'Questions answered', 'Signature and date'],
    ['patient', 'treatment', 'risks', 'alternatives', 'cost', 'signed_at'])
doc(H, 'docs', 'medical_history', 'Medical history form',
    ['Personal details', 'Current medicines', 'Allergies', 'Past conditions and operations', 'Emergency contact', 'Consent to store records'],
    ['patient', 'medicines', 'allergies', 'conditions', 'emergency_contact'])
check(H, 'governance', 'daily_clinic', 'Daily clinic checks', ['Fridge temperature in range', 'Sterilisation cycle logged', 'Emergency kit and oxygen checked', 'Sharps bins below the line', 'Clinical waste collected'])
report(H, 'scheduler', 'utilisation', 'Clinic utilisation', ['slots', 'booked', 'utilisation', 'no_shows', 'no_show_rate', 'cancellations_late'], 'clinician', 'week')

# Hospitality sector
HO = 'hospitality_18'
check(HO, 'pos', 'open', 'Opening service', ['Fridge and freezer temperatures logged', 'Allergen sheet up to date', 'Float counted', 'Specials briefed to staff', 'Tables and toilets checked'])
email(HO, 'crm', 'review_ask', 'Ask for a review', 'Thank you for visiting {company}',
      'Hello {name},\n\nThank you for joining us. If you enjoyed it, a short review would mean a lot to the team.')
sms(HO, 'scheduler', 'reminder_24h', 'Reservation reminder', 'Your table at {company} is booked for tomorrow at {time} for {party_size}. Reply C to confirm or R to change.')

# Construction sector
C = 'construction_5'
check(C, 'field', 'job', 'Site visit', ['Signed in on the site register', 'Risk assessment reviewed', 'Right protective equipment', 'Photos of progress', 'Variations recorded and approved', 'Daily diary filled in'])
doc(C, 'revenue', 'quote', 'Tender / quotation',
    ['Scope of works', 'Bill of quantities', 'Exclusions and assumptions', 'Programme', 'Payment schedule and retention', 'Validity'],
    ['quote_no', 'client', 'scope', 'boq', 'retention_pct', 'valid_until'])
doc(C, 'accounting', 'invoice', 'Payment application',
    ['Contract reference', 'Work done to date by item', 'Variations', 'Less previous applications', 'Less retention', 'Amount due'],
    ['application_no', 'contract', 'gross_value', 'retention', 'previous', 'due'])

# ---------------- Pack pilot: dental ----------------
D = 'pack:dental'
sms(D, 'crm', 'recall', 'Check-up recall', 'Hello {name}, you are due a check-up at {company}. Book here: {link}')
email(D, 'crm', 'recall_email', 'Six-month recall', 'Time for your check-up',
      'Dear {name},\n\nIt has been six months since your last check-up. Regular check-ups catch problems early. Book a time that suits you here: {link}')
email(D, 'revenue', 'quote_sent', 'Treatment plan sent', 'Your treatment plan from {company}',
      'Dear {name},\n\nAs discussed, your treatment plan is attached with the cost of each stage. You can pay in stages. Reply with any questions.')
doc(D, 'projects', 'treatment_plan', 'Treatment plan',
    ['Findings from examination', 'Recommended treatments in stages', 'Cost per stage', 'Alternatives', 'Consent'],
    ['patient', 'stages', 'total', 'consent'])
check(D, 'governance', 'surgery_day', 'Surgery daily checks', ['Autoclave test cycle logged', 'Water lines flushed', 'Suction and compressor checked', 'X-ray unit warm-up', 'Emergency drugs in date'])
report(D, 'revenue', 'acceptance', 'Treatment acceptance', ['plans_given', 'plans_accepted', 'acceptance_rate', 'average_plan_value'], 'dentist')
report(D, 'crm', 'recall', 'Recall due', ['last_checkup', 'recall_due'], 'patient', 'today')

# ---------------- emit ----------------
def q(s):
    return "'" + s.replace("'", "''") + "'"

rows = []
for scope, items in U.items():
    seen = set()
    for (m, kind, key, title, body) in items:
        k = (m, kind, key)
        assert k not in seen, (scope, k)
        seen.add(k)
        rows.append(f"({q(scope)},{q(m)},{q(kind)},{q(key)},{q(title)},{q(json.dumps(body, ensure_ascii=False))}::jsonb)")

here = os.path.dirname(os.path.abspath(__file__))
out = os.path.join(here, '..', 'supabase-migration-1160-module-templates-seed.sql')
with open(out, 'w', encoding='utf-8') as f:
    f.write('-- generated by scripts/module-templates.py; do not edit by hand\n')
    f.write('delete from core.module_templates;\n')
    f.write('insert into core.module_templates(scope, module_key, kind, key, title, body) values\n')
    f.write(',\n'.join(rows) + ';\n')
print(len(rows), 'templates;', {s: len(v) for s, v in U.items() if s in ('', 'healthcare_13', 'pack:dental')})
mods = {m for v in U.values() for (m, *_rest) in v}
print('modules covered:', len(mods))
