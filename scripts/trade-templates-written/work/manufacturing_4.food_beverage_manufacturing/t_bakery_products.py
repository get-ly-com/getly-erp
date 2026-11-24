import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen import make, contract, supplier
P = dict(noun='bakery', what='bakes', site='the bakery', cust='bakery customer', drop='delivery',
 inv_title='cakes and pastries', inv_line='for the cakes, pastries and bakes on your recent deliveries',
 inv_check='If a tray count does not match your delivery note, reply and we will check it.',
 query='a short tray or a damaged box',
 common_title='Bakery office replies', check_with='the bakery floor', next='morning delivery',
 office='bakery office', renew_if='If your range, quantities or delivery days need to change,', plan='the bake',
 bday='from the early bakers to the drivers', review_subj='How are our bakes selling?',
 review_line='A few words on freshness, taste and how reliably we arrive before you open help other cafes and shops choose.',
 thanks_line='We hope the cakes and pastries arrived fresh and looked good on your counter.',
 lead_for='your range', wb_subj='New bakes on the counter at {company}',
 wb_line='Our range has moved on since then. Reply and we will send the current list and arrange a tasting.',
 ft_subj='Fresh bakes', ft_line='bakes cakes and pastries for cafes, hotels and shops, delivered before you open',
 fu='fresh bakes for your counter', hold='Take it off the counter', news_subj='From the bakery this month',
 qchange='the products, quantities or delivery days', arrives='bakery delivery', transport=' in our vans')
X = {
 'trade_faq': ('Bakery buyer questions', [
  "Is there a minimum bakery order? Yes, [your minimum order] per delivery.",
  "Can we taste before we order? Ask about [your tasting offer] and we will bring pastries to try.",
  "Do you make celebration cakes? Yes, ask about [your celebration cake service]. We need notice.",
  "What if an order arrives wrong? Call [your contact] and we put it right on the next run.",
  "Can you deliver before we open? We deliver to [your delivery area] from [your delivery times]. Send your address and opening time and we will tell you honestly if we can make it."]),
 'send_retailer_and_in_store_bakery_agreements': contract('Send: retailer or in-store bakery agreement',
  'Your bakery agreement with {company}', 'Here is a summary of your bakery agreement with us:',
  [('Buyer', '{f:buyer}'), ('Contract type', '{f:contract_type}'), ('Annual value', '{f:annual_value}'),
   ('Start date', '{f:starts_on}'), ('Renewal due', '{f:renewal_due}'), ('Key obligations', '{f:key_terms}'),
   ('Notice period', '{f:notice}'), ('Deliveries', '{f:drop_frequency}')],
  'Please check the delivery pattern and dates.'),
 'send_supplier_approvals': supplier('bakery'),
 'trade_welcome': ('Welcome for bakery buyers', 'Fresh cakes and pastries on your counter every morning',
  "Hello {name},\n\nWe bake for cafes, hotels and shops that want good bakes without running an oven of their own. Ask for the wholesale range, prices and delivery days.\n\nWhat you get:\n- Delivered before you open, by [your delivery time] on [your delivery days].\n- Seasonal lines that keep the counter interesting.\n- Change quantities by [your order cut-off] the day before, so you waste less.\n- An allergen sheet with every line for your staff.\n\nReply any time with a question.\n\n{company}"),
 'pack_message': ('Bakery order ready', "{company}: your bakery order is ready for {date} at {time}. Reply if you need to change anything."),
 'abandoned': ('Bakes left in basket', 'Your bakery order is waiting',
  "Hello {name},\n\nYou left some bakes in your basket. It is saved, so you can finish your order here: {basket_link}\n\n{company}"),
 'order_confirm': ('Bakery order confirmed', 'Bakery order {order_no} confirmed',
  "Hello {name},\n\nThank you for your order. We have it and will bake it fresh. We will let you know when it leaves the bakery.\n\n{company}"),
 'shipped': ('Bakery order sent', 'Your bakes are on the way',
  "Hello {name},\n\nOrder {order_no} has left the bakery. You can follow it here: {tracking_link}\n\n{company}"),
}
T = make(P, X)
