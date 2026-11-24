import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen import make, contract, supplier
P = dict(noun='snack', what='snacks', site='our snack factory', cust='snack buyer',
 inv_title='snacks', inv_line='for the cases of snacks in your recent delivery',
 inv_check='If a case count does not match your delivery note, reply and we will check.',
 query='a short case or crushed bags', common_title='Snack factory replies', check_with='the packing line', next='snack order',
 office='sales office', renew_if='If you want new flavours, pack sizes or volumes,', plan='production',
 bday='from the fryers to the packing line', review_subj='How are our snacks selling?',
 review_line='A few words on flavour, freshness and how fast the snacks sell help other shops and vending operators choose.',
 thanks_line='We hope the snacks arrived in good order and are selling well.',
 lead_for='each flavour and pack', wb_subj='New flavours at {company}',
 wb_line='We have new flavours and packs since then. Reply and we will send samples and the trade list.',
 ft_subj='Snacks', ft_line='makes snacks for shops, vending operators and own-label brands',
 fu='snacks for your shelves', hold='Take it off sale', news_subj='New flavours this month',
 qchange='flavours, pack sizes or delivery dates', arrives='snack delivery')
X = {
 'trade_faq': ('Snack buyer questions', [
  "What is the minimum snack order? Orders start at [your minimum order].",
  "Do you make free-from snacks? We make [your free-from range].",
  "How long do the snacks keep? Each product shows its date.",
  "How soon can snacks ship? Usually [your lead time] for stock flavours.",
  "Do you supply vending routes outside our area? We supply [your delivery area]. Send the depot or shop address and we will confirm drop days and minimum cases."]),
 'send_snack_customer_and_distributor_contracts': contract('Send: snack customer or distributor contract',
  'Your snack contract with {company}', 'Here is a summary of your snack contract with us:',
  [('Buyer', '{f:buyer}'), ('Contract type', '{f:contract_type}'), ('Annual value', '{f:annual_value}'),
   ('Start date', '{f:starts_on}'), ('Renewal due', '{f:renewal_due}'), ('Key obligations', '{f:key_terms}'),
   ('Notice period', '{f:notice}'), ('Executed copy held', '{f:signed}')], 'Please check the dates and obligations.'),
 'send_supplier_approvals': supplier('snack factory'),
 'trade_welcome': ('Welcome for snack buyers', 'Snacks that move off the shelf and get reordered',
  "Hello {name},\n\nWe make snacks for shops, vending operators and brands. Ask for samples and trade prices, including own-label.\n\nWhat you get:\n- Taste the range before you order.\n- Snacks under your brand: ask about [your own-label terms].\n- Single, sharing or multipacks.\n- Allergens and ingredients on every bag.\n\nReply any time with a question.\n\n{company}"),
}
T = make(P, X)
