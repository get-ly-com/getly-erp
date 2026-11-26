import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen import make, contract, supplier
P = dict(noun='sweets', site='our sweet factory', cust='sweets buyer', what='sweets',
 inv_title='sweets and confectionery', inv_line='for the sweets, jars and counter boxes in your recent delivery',
 inv_check='If a case count does not match your delivery note, reply and we will check.',
 query='a short case or crushed boxes', common_title='Sweet factory replies', check_with='the packing room', next='sweets order',
 office='sales office', renew_if='If you want new lines, seasonal ranges or different volumes,', plan='production',
 bday='from the boiling room to the packing line', review_subj='How are our sweets selling?',
 review_line='A few words on taste, packaging and how quickly the sweets sell help other shops decide.',
 thanks_line='We hope the sweets arrived in good order and are already moving at the till.',
 lead_for='each line', wb_subj='New sweets in the range at {company}',
 wb_line='We have new flavours and seasonal lines since then. Reply and we will send samples and the current trade list.',
 ft_subj='Sweets', ft_line='makes sweets and confectionery for shops, wholesalers and own-label brands',
 fu='sweets for your shelves', hold='Take it off sale', news_subj='New from the sweet factory this month',
 qchange='flavours, pack sizes or delivery dates', arrives='sweets delivery')
X = {
 'trade_faq': ('Sweets buyer questions', [
  "What is the minimum sweets order? Orders start at [your minimum order].",
  "Do you make sugar-free or vegan sweets? We make [your free-from range], with allergens printed on every bag.",
  "How soon can sweets ship? Usually [your lead time] for stock lines.",
  "How long do the sweets keep? Each product sheet gives the best-before.",
  "Do you deliver to shops outside our area? We supply [your delivery area]. Send your address and we will confirm delivery days and the minimum drop for you."]),
 'send_confectionery_customer_agreements': contract('Send: confectionery customer agreement',
  'Your confectionery agreement with {company}', 'Here is a summary of your confectionery agreement with us:',
  [('Buyer', '{f:buyer}'), ('Contract type', '{f:contract_type}'), ('Contract value', '{f:contract_value}'),
   ('Start date', '{f:starts_on}'), ('Renewal due', '{f:renewal_due}'), ('Key terms and service levels', '{f:key_terms}'),
   ('Notice period', '{f:notice}'), ('Signed by both parties', '{f:signed}')], 'Please check the dates and terms.'),
 'send_supplier_approvals': supplier('sweet factory'),
 'trade_welcome': ('Welcome for sweets buyers', 'Sweets that sell at the till and fill seasonal shelves',
  "Hello {name},\n\nWe make sweets for shops, wholesalers and brands. Ask for samples and trade prices, including own-label.\n\nWhat you get:\n- Bags, jars and counter boxes to suit your shelf.\n- Sweets under your own brand: ask about [your own-label terms].\n- Seasonal lines on time, if you book production early.\n- Allergens and ingredients clearly printed on every pack.\n\nReply any time with a question.\n\n{company}"),
}
T = make(P, X)
