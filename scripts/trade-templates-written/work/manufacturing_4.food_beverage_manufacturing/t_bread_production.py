import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen import make, contract, supplier
P = dict(noun='bread', site='the bakery', cust='bread customer', drop='delivery',
 inv_title='bread deliveries', inv_line='for the loaves and rolls on your recent bread rounds',
 inv_check='If the trays or loaf counts do not match your delivery notes, reply and we will check.',
 query='a missed drop or short loaves',
 common_title='Bread round replies', check_with='the round driver', next='bread round',
 office='bakery office', renew_if='If your daily loaves, slicing or drop time need to change,', plan='the overnight bake',
 bday='from the night bakers to the drivers on your round', review_subj='How is your daily bread delivery?',
 review_line='Other shops, schools and kitchens want to know if the bread is fresh and the round turns up on time.',
 thanks_line='We hope the bread arrived fresh, sliced as you asked and on time.',
 lead_for='your round', wb_subj='Want us back on your bread round?',
 wb_line='If you need daily bread again, reply with your usual loaves and rolls and we will check the round for you.',
 ft_subj='Daily bread', ft_line='bakes loaves and rolls overnight and delivers them each morning to shops, schools and kitchens',
 fu='daily bread delivery', hold='Take it off the shelf', news_subj='From the bakery this month',
 qchange='loaf types, slicing or delivery days', arrives='bread', transport=' on the morning round')
X = {
 'trade_faq': ('Bread buyer questions', [
  "Is there a minimum daily order? Yes, [your minimum order].",
  "Can we try samples first? Ask about [your tasting offer] and we will drop off loaves and rolls to try.",
  "Do you make free-from bread? We make [your free-from range]. Every product has an allergen sheet.",
  "What happens on holidays? We send our holiday delivery plan in advance.",
  "Is our address on your bread round? Our rounds cover [your delivery area]. Send your postcode and drop time and we will tell you honestly if it fits."]),
 'send_bread_supply_agreements': contract('Send: bread supply agreement',
  'Your bread supply agreement with {company}', 'Here is a summary of your bread supply agreement with us:',
  [('Retailer or customer', '{f:retailer}'), ('Contract type', '{f:contract_type}'), ('Annual value', '{f:annual_value}'),
   ('Effective from', '{f:effective_from}'), ('Renewal due', '{f:renewal_due}'), ('Scope and service levels', '{f:key_terms}'),
   ('Notice period', '{f:notice}'), ('Sale or return terms', '{f:returns_allowed}')],
  'Please check the sale or return terms and dates.'),
 'send_supplier_approvals': supplier('bakery'),
 'trade_welcome': ('Welcome for bread buyers', 'Fresh loaves and rolls delivered daily, sliced your way',
  "Hello {name},\n\nWe bake for shops, restaurants, schools and caterers that need bread every day. Ask for the range, prices and the round that covers you.\n\nWhat you get:\n- A daily round, with bread at your door by [your delivery time] on [your delivery days].\n- Change your order by [your order cut-off] the day before.\n- Sliced, unsliced or catering packs.\n- Loaves, rolls and flatbreads from one bakery.\n\nReply any time with a question.\n\n{company}"),
 'pack_message': ('Bread order ready', "{company}: your bread order is ready for {date} at {time}. Reply if you need to change anything."),
 'abandoned': ('Bread left in basket', 'Your bread order is waiting',
  "Hello {name},\n\nYour basket is saved with the bread you picked. Finish your order here: {basket_link}\n\n{company}"),
 'order_confirm': ('Bread order confirmed', 'Bread order {order_no} confirmed',
  "Hello {name},\n\nThank you for your order. It is on tonight's bake list and we will tell you when it leaves the bakery.\n\n{company}"),
 'shipped': ('Bread order sent', 'Your bread is on the way',
  "Hello {name},\n\nOrder {order_no} has left the bakery. Follow it here: {tracking_link}\n\n{company}"),
}
T = make(P, X)
