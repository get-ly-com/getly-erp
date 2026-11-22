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

# ---------------- Sector depth (round 2) ----------------
# Each sector: welcome email, key daily/job checklist, key document, reminder text, sector report.
def sector(s, welcome, ck_mod, ck_key, ck_title, ck_items, doc_mod, doc_key, doc_title, doc_sections, doc_fields, sms_mod, sms_key, sms_title, sms_text, rp_mod, rp_key, rp_title, rp_measures, rp_group):
    email(s, 'crm', 'welcome', 'Welcome new {customer}', 'Welcome to {company}', welcome)
    check(s, ck_mod, ck_key, ck_title, ck_items)
    doc(s, doc_mod, doc_key, doc_title, doc_sections, doc_fields)
    sms(s, sms_mod, sms_key, sms_title, sms_text)
    report(s, rp_mod, rp_key, rp_title, rp_measures, rp_group)

sector('manufacturing_4',
 'Hello {name},\n\nThank you for your first order with {company}. Your account manager will confirm lead times, and every delivery comes with its batch and quality certificate.',
 'manufacturing', 'shift_start', 'Shift start', ['Handover notes read', 'Machine safety checks done', 'Materials staged for the first job', 'Quality gauges calibrated', 'Targets for the shift posted'],
 'manufacturing', 'coa', 'Certificate of conformity', ['Product and batch number', 'Specification it was made to', 'Test results', 'Released by and date'], ['product', 'batch', 'spec', 'results', 'released_by'],
 'supply_chain', 'dispatch', 'Dispatch notice', '{company}: your order {order_no} left our factory today. Expected delivery {eta}.',
 'manufacturing', 'oee', 'Machine efficiency (OEE)', ['availability', 'performance', 'quality', 'oee'], 'machine')
sector('wholesale_7',
 'Hello {name},\n\nWelcome to {company}. Your trade account is open with {terms} payment terms. Our price list and order cut-off times are attached.',
 'inventory', 'daily_shelf', 'Daily shelf and stock check', ['Gaps on shelves filled', 'Short-dated stock marked down', 'Price labels match the till', 'Damaged stock removed', 'Fast sellers reordered'],
 'revenue', 'price_list', 'Trade price list', ['{items} with codes', 'Pack sizes', 'Price breaks by quantity', 'Order cut-off and delivery days'], ['item', 'pack_size', 'price', 'break_qty'],
 'ecommerce', 'ready', 'Order ready to collect', '{company}: your {order} {order_no} is ready to collect. Bring this text with you.',
 'shop', 'margin', 'Margin by product group', ['sales', 'cost', 'margin', 'markdowns'], 'category')
sector('transportation_8',
 'Hello {name},\n\nThank you for choosing {company}. Book collections through your account or by reply. Every shipment gets a tracking link and proof of delivery.',
 'field', 'vehicle_check', 'Vehicle walk-round check', ['Tyres and wheel nuts', 'Lights and indicators', 'Brakes and air pressure', 'Load secured', 'Mirrors and windscreen', 'Defects reported before driving'],
 'supply_chain', 'cmr', 'Consignment note', ['Sender and receiver', 'Goods, packages and weight', 'Collection and delivery points', 'Special instructions', 'Signatures at collection and delivery'], ['consignment_no', 'sender', 'receiver', 'weight', 'packages'],
 'field', 'on_way', 'Driver on the way', '{company}: your delivery is about {eta} away. Driver: {technician}.',
 'supply_chain', 'cost_per_drop', 'Cost per delivery', ['deliveries', 'km', 'fuel_cost', 'cost_per_drop'], 'vehicle')
sector('real_6',
 'Dear {name},\n\nWelcome to {company}. Your tenancy pack, deposit protection details and how to report repairs are attached. For emergencies call {phone} at any time.',
 'field', 'inspection', 'Property inspection', ['Meter readings taken', 'Smoke and CO alarms tested', 'Damp and leaks checked', 'Photos of every room', 'Repairs listed with priority', 'Report sent to owner'],
 'contracts', 'tenancy', 'Tenancy agreement', ['Parties and property', 'Rent, due date and deposit', 'Term and notice', 'Repairs and responsibilities', 'House rules', 'Signatures'], ['tenant', 'property', 'rent', 'deposit', 'start_date', 'term_months'],
 'accounting', 'rent_due', 'Rent reminder', '{company}: rent of {amount} for {property} is due on {due_date}. Thank you.',
 'accounting', 'arrears', 'Rent arrears', ['rent_due', 'paid', 'arrears', 'days_late'], 'tenant')
sector('education_14',
 'Dear {name},\n\nWelcome to {company}. Your timetable, fee schedule and the parent app login are attached. Please send medical and allergy details before the first day.',
 'school', 'daily_register', 'Daily register', ['Register taken in the first 10 minutes', 'Absent without notice: parent called', 'Late arrivals signed in', 'Visitors signed in and badged', 'Pick-up list checked'],
 'school', 'report_card', 'Progress report', ['Attendance', 'Progress by subject', 'Teacher comments', 'Targets for next term'], ['student', 'term', 'attendance', 'grades', 'comments'],
 'school', 'absence', 'Absence alert', '{company}: {student} is not in class today. Please reply or call us to let us know.',
 'school', 'attendance', 'Attendance', ['sessions', 'present', 'attendance_rate', 'persistent_absence'], 'class')
sector('banking_11',
 'Dear {name},\n\nWelcome to {company}. Your account is open. Please keep your login private; we will never ask for your password or one-time codes.',
 'compliance', 'kyc', 'Account opening checks', ['Identity document verified', 'Proof of address', 'Source of funds recorded', 'Sanctions and PEP screening', 'Risk rating set', 'Approved by second person'],
 'contracts', 'loan', 'Loan agreement', ['Borrower and amount', 'Interest rate and fees', 'Repayment schedule', 'Security and guarantees', 'Default and remedies', 'Signatures'], ['borrower', 'amount', 'rate', 'term_months', 'security'],
 'finance', 'instalment', 'Instalment reminder', '{company}: your instalment of {amount} is due on {due_date}. Please keep funds in your account.',
 'finance', 'portfolio', 'Loan portfolio quality', ['outstanding', 'in_arrears', 'par_30', 'write_offs'], 'product')
sector('insurance_12',
 'Dear {name},\n\nThank you for choosing {company}. Your policy schedule and wording are attached. To make a claim, reply to this email or call {phone}.',
 'compliance', 'claim', 'Handling a claim', ['Claim acknowledged within 1 working day', 'Policy cover checked', 'Evidence and photos collected', 'Fraud checks', 'Decision letter with reasons', 'Payment made'],
 'contracts', 'policy_schedule', 'Policy schedule', ['Policyholder', 'What is covered and limits', 'Excess', 'Premium and payment', 'Period of cover'], ['policyholder', 'cover', 'limit', 'excess', 'premium', 'period'],
 'subscriptions', 'renewal_sms', 'Renewal reminder', '{company}: your policy renews on {renewal_date}. Reply if anything has changed.',
 'revenue', 'loss_ratio', 'Loss ratio', ['premiums', 'claims_paid', 'loss_ratio', 'open_claims'], 'product')
sector('agriculture_1',
 'Hello {name},\n\nThank you for buying from {company}. Every delivery comes with its field or batch reference so you can trace it back to the farm.',
 'field', 'field_walk', 'Field walk', ['Crop stage recorded', 'Pests and disease noted', 'Irrigation checked', 'Fences and water troughs', 'Photos with field name'],
 'supply_chain', 'delivery_note', 'Produce delivery note', ['Buyer', 'Produce, grade and weight', 'Field or batch reference', 'Harvest date', 'Received by'], ['buyer', 'produce', 'grade', 'weight', 'batch'],
 'field', 'harvest', 'Harvest ready', '{company}: your {item} order is harvested and will be with you on {eta}.',
 'manufacturing', 'yield_field', 'Yield per field', ['area', 'harvested', 'yield_per_area', 'input_cost'], 'field')
sector('mining_2',
 'Hello {name},\n\nWelcome to {company}. Each shipment comes with its assay certificate and weighbridge ticket.',
 'governance', 'shift_safety', 'Shift safety check', ['Gas readings taken', 'Ground and roof checked', 'Equipment pre-start checks', 'Everyone signed in on the tally board', 'Emergency exits clear'],
 'manufacturing', 'assay', 'Assay certificate', ['Sample reference', 'Grade results', 'Moisture', 'Laboratory and date'], ['sample', 'grade', 'moisture', 'lab', 'date'],
 'governance', 'alert', 'Safety alert', '{company} SAFETY: {message}. Follow your supervisor\'s instructions.',
 'manufacturing', 'tonnes', 'Tonnes and grade', ['tonnes_mined', 'tonnes_processed', 'grade', 'recovery'], 'site')
sector('energy_3',
 'Dear {name},\n\nWelcome to {company}. Your supply starts on {start_date}. Please send a meter reading on that day so your first bill is accurate.',
 'field', 'site_check', 'Site check', ['Meter reading taken', 'Equipment alarms reviewed', 'Fencing and signs intact', 'Output compared with forecast', 'Faults logged'],
 'accounting', 'invoice', 'Energy bill', ['Account and supply address', 'Meter readings (start and end)', 'Units used and tariff', 'Standing charge', 'Taxes and total'], ['account', 'meter', 'units', 'tariff', 'total'],
 'iot', 'outage', 'Outage notice', '{company}: planned work in your area on {date} from {from} to {to}. Supply may be off during this time.',
 'iot', 'output', 'Output and availability', ['generated', 'forecast', 'availability', 'downtime'], 'site')
sector('information_9',
 'Hello {name},\n\nWelcome to {company}. Your account is ready. Here is your onboarding plan, your support contact and our status page.',
 'projects', 'release', 'Before a release', ['Tests pass', 'Change reviewed by a second person', 'Backup taken', 'Rollback plan written', 'Customers told about downtime', 'Release notes published'],
 'contracts', 'sla', 'Service level agreement', ['Services covered', 'Uptime target', 'Response and fix times by priority', 'Service credits', 'Support hours and contacts'], ['customer', 'uptime_pct', 'p1_response', 'credits'],
 'chat', 'incident', 'Incident update', '{company}: we are fixing an issue affecting {service}. Next update by {time}.',
 'chat', 'tickets', 'Support performance', ['tickets', 'first_response', 'resolution_time', 'satisfaction'], 'priority')
sector('telecommunications_10',
 'Dear {name},\n\nWelcome to {company}. Your service will be active on {start_date}. Your contract summary and how to get help are attached.',
 'field', 'install', 'Installation visit', ['Line or signal tested', 'Equipment installed and labelled', 'Speed test with the customer', 'Customer shown how to get help', 'Signed off'],
 'contracts', 'contract_summary', 'Contract summary', ['Service and speed', 'Monthly price and price rises', 'Minimum term', 'How to cancel', 'Complaints and dispute scheme'], ['customer', 'plan', 'price', 'term_months'],
 'chat', 'outage_sms', 'Outage notice', '{company}: there is a fault in your area. We expect service back by {time}.',
 'subscriptions', 'arpu', 'Revenue per subscriber', ['subscribers', 'arpu', 'churn_rate', 'faults_per_100'], 'plan')
sector('professional_15',
 'Dear {name},\n\nThank you for instructing {company}. Our engagement letter, fees and the team working for you are attached.',
 'projects', 'new_matter', 'Opening a new engagement', ['Conflict check cleared', 'Identity checked', 'Engagement letter signed', 'Fee estimate agreed', 'Deadlines diarised'],
 'contracts', 'engagement', 'Engagement letter', ['Scope of work', 'Who does the work', 'Fees and billing', 'Client responsibilities', 'Limits of liability', 'Complaints'], ['client', 'scope', 'fee_basis', 'estimate'],
 'projects', 'deadline', 'Deadline reminder', '{company}: we need {document} from you by {date} to meet your deadline.',
 'projects', 'realisation', 'Billable time and realisation', ['hours_logged', 'hours_billed', 'realisation', 'wip'], 'person')
sector('administrative_16',
 'Hello {name},\n\nWelcome to {company}. Your service starts on {start_date}. Your account manager and our service levels are listed in the attached pack.',
 'field', 'shift', 'Shift handover', ['Tasks completed listed', 'Issues raised to the client', 'Keys and equipment returned', 'Timesheet signed'],
 'contracts', 'sow', 'Statement of work', ['Services and locations', 'Hours and staffing', 'Service levels', 'Rates and billing', 'Review meetings'], ['client', 'services', 'hours', 'rate'],
 'hr', 'shift_sms', 'Shift reminder', '{company}: your shift at {site} starts at {time} tomorrow. Reply Y to confirm.',
 'hr', 'fill_rate', 'Shift fill rate', ['shifts', 'filled', 'fill_rate', 'late_cancellations'], 'client')
sector('marketing_17',
 'Hello {name},\n\nThank you for choosing {company}. Our kick-off agenda, the brief template and your project lead are attached.',
 'projects', 'campaign_launch', 'Campaign launch', ['Brief signed off', 'Creative approved by client', 'Tracking links set', 'Budget caps set', 'Launch date confirmed'],
 'contracts', 'brief', 'Creative brief', ['Objective', 'Audience', 'Key message', 'Deliverables', 'Budget and dates'], ['client', 'objective', 'audience', 'deliverables', 'budget'],
 'projects', 'approval', 'Approval needed', '{company}: {deliverable} is ready for your approval. Please reply by {date}.',
 'marketing', 'roas', 'Return on ad spend', ['spend', 'conversions', 'cost_per_conversion', 'roas'], 'campaign')
sector('sports_19',
 'Hello {name},\n\nWelcome to {company}. Your membership is active. Book your free induction and download the app to book classes.',
 'governance', 'open_facility', 'Opening the facility', ['Equipment checked for damage', 'Pool or water tested and logged', 'First aid kit and defibrillator checked', 'Changing rooms clean', 'Class instructors confirmed'],
 'docs', 'health_form', 'Health questionnaire', ['Medical conditions', 'Injuries', 'Medicines', 'Emergency contact', 'Declaration'], ['member', 'conditions', 'injuries', 'emergency_contact'],
 'scheduler', 'reminder_24h', 'Class reminder', '{company}: you are booked into {class} tomorrow at {time}. Cancel by {cutoff} to avoid a fee.',
 'subscriptions', 'retention', 'Member retention', ['members', 'visits_per_member', 'cancellations', 'retention_rate'], 'month')
sector('entertainment_20',
 'Hello {name},\n\nThank you for booking with {company}. Your tickets and venue information are attached. Doors open at {doors}.',
 'governance', 'event_day', 'Event day', ['Capacity and stewards briefed', 'Fire exits clear', 'First aid in place', 'Sound and lights tested', 'Box office float ready'],
 'contracts', 'performer', 'Performer agreement', ['Parties', 'Date, venue and set times', 'Fee and payment', 'Technical rider', 'Cancellation'], ['performer', 'date', 'venue', 'fee'],
 'scheduler', 'reminder_24h', 'Event reminder', '{company}: see you tomorrow! Doors open {time}. Show your ticket on your phone.',
 'revenue', 'event', 'Event results', ['tickets_sold', 'capacity', 'sell_through', 'revenue_per_head'], 'event')
sector('automotive_21',
 'Hello {name},\n\nThank you for choosing {company}. We will call you before doing any work beyond what you have approved.',
 'field', 'job', 'Vehicle job card', ['Customer complaint in their words', 'Mileage and registration', 'Damage noted with photos', 'Extra work approved before doing it', 'Road test', 'Old parts offered back'],
 'revenue', 'quote', 'Repair estimate', ['Vehicle and registration', 'Work needed and why', 'Parts and labour', 'Valid until'], ['vehicle', 'registration', 'parts', 'labour', 'total'],
 'field', 'ready', 'Vehicle ready', '{company}: your vehicle is ready to collect. We are open until {close_time}.',
 'field', 'tech', 'Technician productivity', ['clocked_hours', 'billed_hours', 'productivity', 'comebacks'], 'technician')
sector('environmental_22',
 'Hello {name},\n\nWelcome to {company}. Your collection days and waste transfer notes are attached.',
 'field', 'collection', 'Collection run', ['Vehicle checks done', 'Every bin weighed or counted', 'Contamination photographed', 'Transfer notes signed', 'Missed collections logged with reason'],
 'docs', 'transfer_note', 'Waste transfer note', ['Producer and carrier', 'Waste type and code', 'Quantity', 'Destination site', 'Signatures'], ['producer', 'waste_code', 'quantity', 'site'],
 'field', 'missed', 'Missed collection', '{company}: we could not collect today because {reason}. We will return on {date}.',
 'sustainability', 'diversion', 'Recycling and diversion', ['collected', 'recycled', 'landfill', 'diversion_rate'], 'customer')
sector('government_23',
 'Dear {name},\n\nThank you for contacting {company}. Your reference is {ref}. We aim to reply within {days} working days.',
 'procurement', 'tender', 'Running a tender', ['Need and budget approved', 'Specification written', 'Published for the required period', 'Bids scored by a panel', 'Decision recorded', 'Award published'],
 'docs', 'decision', 'Decision record', ['Matter', 'Options considered', 'Decision and reasons', 'Who decided and when', 'Publication'], ['matter', 'decision', 'decided_by', 'date'],
 'chat', 'case_update', 'Case update', '{company}: your case {ref} has been updated. Status: {status}.',
 'chat', 'cases', 'Cases and response times', ['cases', 'closed', 'within_target', 'average_days'], 'service')
sector('nonprofit_24',
 'Dear {name},\n\nThank you for supporting {company}. Here is what your gift makes possible, and how to change how you hear from us.',
 'accounting', 'grant', 'Grant reporting', ['Spend tracked against the grant budget', 'Outcomes measured', 'Receipts kept', 'Report sent by the deadline', 'Unspent funds agreed with funder'],
 'docs', 'receipt', 'Donation receipt', ['Donor', 'Amount and date', 'Tax relief statement', 'Thank you'], ['donor', 'amount', 'date', 'tax_relief'],
 'crm', 'thank_you_sms', 'Donation thank you', 'Thank you {name} for your gift to {company}. It makes a real difference.',
 'crm', 'donors', 'Donors', ['donors', 'gifts', 'average_gift', 'retention_rate'], 'campaign')
sector('legal_25',
 'Dear {name},\n\nThank you for instructing {company}. Our client care letter, fees and who is handling your matter are attached.',
 'projects', 'new_matter', 'Opening a new matter', ['Conflict check cleared', 'Client identity and source of funds', 'Client care letter signed', 'Costs estimate given', 'Key dates diarised'],
 'contracts', 'client_care', 'Client care letter', ['Scope of the matter', 'Who does the work', 'Fees and estimate', 'Client money', 'Complaints'], ['client', 'matter', 'estimate', 'fee_earner'],
 'projects', 'deadline', 'Court or filing date', '{company}: reminder that {event} is on {date}. Please call us with any questions.',
 'projects', 'wip', 'Unbilled work', ['wip', 'billed', 'lock_up_days', 'write_offs'], 'fee_earner')
sector('specialized_26',
 'Hello {name},\n\nWelcome to {company}. Your onboarding plan and who to contact are attached.',
 'projects', 'pilot', 'Running a pilot', ['Success measures agreed', 'Risks and safety reviewed', 'Data captured from day one', 'Weekly review', 'Go or no-go decision'],
 'contracts', 'pilot_agreement', 'Pilot agreement', ['Scope and duration', 'Success measures', 'Data and IP', 'Fees', 'What happens after'], ['customer', 'duration', 'measures', 'fee'],
 'projects', 'update', 'Weekly update', '{company}: this week on {project}: {summary}.',
 'projects', 'pilots', 'Pilot results', ['pilots', 'converted', 'conversion_rate'], 'month')

# Fill the remaining three sectors' gaps (already had some overrides)
email(HO, 'crm', 'welcome', 'Welcome new {customer}', 'Welcome to {company}',
      'Hello {name},\n\nThank you for booking with {company}. Let us know about allergies, occasions or access needs and we will be ready for you.')
doc(HO, 'docs', 'allergen', 'Allergen sheet', ['Each dish', 'The 14 major allergens marked', 'May-contain warnings', 'Date checked'], ['dish', 'allergens', 'checked_on'])
report(HO, 'pos', 'covers', 'Covers and spend per head', ['covers', 'sales', 'spend_per_head', 'table_turns'], 'service')
email(C, 'crm', 'welcome', 'Welcome new {customer}', 'Welcome to {company}',
      'Hello {name},\n\nThank you for choosing {company}. Your project lead, programme and how we handle variations are attached.')
sms(C, 'field', 'on_way', 'Crew on the way', '{company}: our crew is on the way to site and should arrive around {eta}.')
report(C, 'projects', 'profit', 'Job profit and retention', ['contract_value', 'cost_to_date', 'margin', 'retention_held'], 'project')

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
