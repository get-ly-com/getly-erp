import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen import make, contract, supplier
P = dict(noun='water', site='the bottling plant', cust='water customer',
 inv_title='bottled water', inv_line='for the cases of bottled water on your recent deliveries',
 inv_check='If the case or crate count does not match your delivery note, reply and we will check.',
 query='a short delivery or split packs', common_title='Bottling plant replies', check_with='the delivery team', next='water delivery',
 office='customer office', renew_if='If your bottle sizes, volumes or delivery days are changing,', plan='bottling and delivery slots',
 bday='from the bottling line to the drivers', review_subj='How is your water delivery going?',
 review_line='A few words on reliability and how the drivers handle your site help other offices, shops and venues choose.',
 thanks_line='We hope the water arrived on time and the cases went where you needed them.',
 lead_for='your sizes and delivery days', wb_subj='Need water deliveries again?',
 wb_line='If you need water again, reply with your sizes and weekly cases and we will set up a standing order.',
 ft_subj='Bottled water', ft_line='bottles and delivers water to shops, offices, hotels and events',
 fu='bottled water delivery', hold='Take it off sale', news_subj='News from the bottling plant this month',
 qchange='bottle sizes, case numbers or delivery days', arrives='water delivery')
X = {
 'trade_faq': ('Water customer questions', [
  "What is the smallest water order? Orders start at [your minimum order].",
  "Can we change our standing order? Yes, if you tell us by [your order cut-off].",
  "Where is the water sourced? Our source is [your water source]. Test reports are available on request.",
  "Do you take back crates or pallets? Ask about [your returns for crates and pallets].",
  "Do you deliver to our office or venue? We deliver to [your delivery area]. Tell us about access, lifts and storage so the driver brings cases to the right spot."]),
 'send_water_supply_contracts': contract('Send: water supply contract',
  'Your water supply contract with {company}', 'Here is a summary of your water supply contract with us:',
  [('Buyer', '{f:buyer}'), ('Contract type', '{f:contract_type}'), ('Contract value', '{f:contract_value}'),
   ('Effective from', '{f:effective_from}'), ('Expiry date', '{f:expires_on}'), ('Key obligations', '{f:key_terms}'),
   ('Notice period', '{f:notice}'), ('Executed copy held', '{f:signed}')], 'Please check the dates and obligations.'),
 'send_supplier_approvals': supplier('bottling plant'),
 'trade_welcome': ('Welcome for water customers', 'Water stocked in every size you sell, without running out',
  "Hello {name},\n\nWe supply shops, offices, hotels and events with bottled water in volume. Ask for prices by size and a delivery schedule.\n\nWhat you get:\n- Sizes from [your bottle sizes] for shelves, desks and events.\n- A standing order, so stock is topped up before you run low.\n- Own-label bottles: ask about [your custom label service].\n- Deliveries in [your delivery slots] that suit your site.\n\nReply any time with a question.\n\n{company}"),
 'welcome': ('Welcome a new water stockist', 'Welcome to {company}',
  "Hello {name},\n\nThank you for your first order with {company}. Your account manager will confirm your delivery day and lead times.\n\nEvery delivery comes with its batch details and quality certificate.\n\n{company}"),
 'win_back': ('Win back a lapsed water stockist', 'Need water deliveries again?',
  "Hello {name},\n\nIt has been a while since your last order with {company}. If you need water again, reply with your sizes and weekly cases and we will set up a standing order.\n\n{company}"),
 'pack_message': ('Weekly water order', "{company}: your weekly order day is {day}. Reply with how many crates of {product} you need."),
 'arrived': ('Driver arrived', "{company}: {technician} has arrived with your water delivery."),
 'done': ('Delivery done, rate us', "{company}: your water is delivered. Thank you, {name}. How did we do? {link}"),
 'on_way': ('Driver on the way', "{company}: {technician} is on the way with your water and should arrive around {eta}."),
}
T = make(P, X)
