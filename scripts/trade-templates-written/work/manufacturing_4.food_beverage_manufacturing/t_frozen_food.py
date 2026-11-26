import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen import make, contract, supplier
P = dict(noun='frozen food', what='frozen order', site='our cold store', cust='frozen food buyer',
 inv_title='frozen food', inv_line='for the frozen cases delivered to you',
 inv_check='If a case arrived short or thawed, reply before paying and we will check the delivery record.',
 query='a short case or a thawed delivery', common_title='Cold store replies', check_with='the cold store team', next='frozen delivery',
 office='sales office', renew_if='If your range, case volumes or drop days are changing,', plan='production and freezer space',
 bday='from the production line to the cold store', review_subj='How are our frozen lines working for you?',
 review_line='A few words on how the food cooks, sells and arrives frozen help other caterers and shops choose.',
 thanks_line='We hope everything arrived frozen solid and ready for your freezer.',
 lead_for='your range', wb_subj='Room in your freezer for us again?',
 wb_line='If you need frozen lines again, reply with what you use now and we will send the current list and a quote.',
 ft_subj='Frozen food', ft_line='makes frozen mains, sides and desserts for caterers, shops and wholesalers',
 fu='frozen food supply', hold='Keep it frozen, take it off sale', news_subj='New frozen lines this month',
 qchange='the lines, case sizes or drop days', arrives='frozen delivery', transport=' in a freezer truck')
X = {
 'trade_faq': ('Frozen food buyer questions', [
  "Is there a minimum frozen order? Orders start at [your minimum order].",
  "How long do the products keep? Each product sheet gives the frozen shelf life.",
  "Do you make own-label frozen lines? Ask about [your own-label service].",
  "What if a delivery arrives thawed? Refuse it or photograph it, and call [your contact].",
  "Do you deliver frozen to our site? Frozen routes cover [your delivery area]. Send your postcode and we will confirm drop days and how temperature is kept on the way."]),
 'send_frozen_food_supply_agreements': contract('Send: frozen food supply agreement',
  'Your frozen food agreement with {company}', 'Here is a summary of your frozen food supply agreement with us:',
  [('Buyer', '{f:buyer}'), ('Contract type', '{f:contract_type}'), ('Contract value', '{f:contract_value}'),
   ('Start date', '{f:starts_on}'), ('Expiry date', '{f:expires_on}'), ('Key terms and service levels', '{f:key_terms}'),
   ('Notice period', '{f:notice}'), ('Executed copy held', '{f:signed}')], 'Please check the dates and terms.'),
 'send_supplier_approvals': supplier('frozen food plant'),
 'trade_welcome': ('Welcome for frozen food buyers', 'Frozen lines that cook well and keep your freezer full',
  "Hello {name},\n\nWe supply caterers, shops and wholesalers with frozen food. Ask for the range, trade prices and frozen delivery days.\n\nWhat you get:\n- Temperature-controlled delivery by [your delivery method].\n- Mains, sides and desserts on one order.\n- Catering cases for kitchens and retail bags for shop freezers.\n- Cooking instructions with every product for your staff.\n\nReply any time with a question.\n\n{company}"),
 'thank_you_sms': ('Frozen order thank-you text', "{company}: thanks for your frozen order, {name}. If anything arrived soft or short, reply here."),
}
T = make(P, X)
