import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen import make, contract, supplier
P = dict(noun='meal', what='meals', site='our kitchen', cust='ready meal buyer',
 inv_title='ready meals', inv_line='for the ready meals on your recent deliveries',
 inv_check='If the meal count does not match your delivery note, reply and we will check.',
 query='a short delivery or a damaged tray', common_title='Meal kitchen replies', check_with='the kitchen', next='meal delivery',
 office='kitchen office', renew_if='If your menu, portions or delivery days are changing,', plan='the menu and production',
 bday='from the chefs to the drivers', review_subj='How are our meals going down?',
 review_line='A few words on taste, portion size and how the meals reheat help other shops, offices and care homes choose.',
 thanks_line='We hope the meals arrived cold, sealed and ready for your fridge or freezer.',
 lead_for='your menu', wb_subj='New dishes on the menu at {company}',
 wb_line='Our menu has changed since then. Reply and we will send the current menu and samples.',
 ft_subj='Ready meals', ft_line='cooks ready meals for shops, offices, care homes and caterers',
 fu='ready meals for your site', hold='Take it off sale, do not serve it', news_subj='New on the menu this month',
 qchange='dishes, portion sizes or delivery days', arrives='meal delivery', transport=' chilled')
X = {
 'trade_faq': ('Ready meal buyer questions', [
  "Is there a minimum meal order? Orders start at [your minimum order].",
  "Do you cater for special diets? We make [your diet range].",
  "How long do the meals keep? Each pack shows its date.",
  "Can you make meals under our name? Ask about [your own-label service].",
  "Do you deliver meals to our site? We deliver to [your delivery area]. Send your address and we will confirm drop days and how the meals stay cold in transit."]),
 'send_ready_meal_customer_agreements': contract('Send: ready meal customer agreement',
  'Your ready meal agreement with {company}', 'Here is a summary of your ready meal agreement with us:',
  [('Buyer', '{f:buyer}'), ('Contract type', '{f:contract_type}'), ('Annual value', '{f:annual_value}'),
   ('Effective from', '{f:effective_from}'), ('Expiry date', '{f:expires_on}'), ('Key obligations', '{f:key_terms}'),
   ('Notice period', '{f:notice}'), ('Signed by both parties', '{f:signed}')], 'Please check the dates and obligations.'),
 'send_supplier_approvals': supplier('kitchen'),
 'trade_welcome': ('Welcome for ready meal buyers', 'Ready meals your customers reheat and order again',
  "Hello {name},\n\nWe cook for shops, offices, care homes and caterers. Ask for samples and a menu with trade prices.\n\nWhat you get:\n- A menu with new dishes every [your menu cycle].\n- Allergens, ingredients and reheating steps on every pack.\n- Single portions or catering trays.\n- Chilled or frozen delivery on your days.\n\nReply any time with a question.\n\n{company}"),
 'thank_you': ('Thanks after a meal order', 'Thank you for your meal order',
  "Hello {name},\n\nThank you for your order. We hope the meals arrived cold, sealed and ready for your fridge or freezer.\n\nIf anything was not right, reply and tell us.\n\n{company}"),
 'thank_you_sms': ('Meal order thank-you text', "{company}: thanks for your meal order, {name}. If anything was not right, reply here."),
}
T = make(P, X)
