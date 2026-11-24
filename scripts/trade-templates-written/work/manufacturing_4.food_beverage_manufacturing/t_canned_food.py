import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen import make, contract, supplier
P = dict(noun='canned goods', what='pallets', site='the cannery', cust='canned goods buyer', drop='pallet delivery',
 inv_title='canned goods', inv_line='for the cases of tins on your recent pallets',
 inv_check='If the case count or any dented tins do not match your goods-in note, reply and we will check.',
 query='a short pallet or dented tins', common_title='Cannery replies', check_with='the cannery warehouse', next='pallet order',
 office='cannery office', renew_if='If your lines, labels or volumes are changing,', plan='the canning runs',
 bday='from the canning line to the warehouse', review_subj='How are our tins selling?',
 review_line='A few words on quality, labels and how reliably the pallets arrive help other wholesalers and shops choose.',
 thanks_line='We hope the pallets arrived complete, tins undamaged and ready to shelve.',
 lead_for='each line and label', wb_subj='Canned lines for your shelves again?',
 wb_line='If you need canned goods again, reply with the lines and volumes you want and we will send a fresh quote.',
 ft_subj='Canned goods', ft_line='cans vegetables, beans, soups and more for wholesalers, retailers and own-label brands',
 fu='canned goods supply', hold='Take it off sale', news_subj='News from the cannery this month',
 qchange='lines, labels or pallet quantities', arrives='pallet delivery')
X = {
 'trade_faq': ('Canned goods buyer questions', [
  "What is the minimum can order? [your minimum order] per product.",
  "Which food safety certificates do you hold? Our canning lines hold [your certifications].",
  "How long from order to pallet? Usually [your lead time], longer for own-label tins.",
  "Can you develop a new recipe? Ask about [your product development service].",
  "Do you ship by pallet to our warehouse? We ship to [your delivery area]. Send the warehouse address and booking rules and we will include freight in the price."]),
 'send_canned_goods_supply_contracts': contract('Send: canned goods supply contract',
  'Your canned goods contract with {company}', 'Here is a summary of your canned goods supply contract with us:',
  [('Buyer', '{f:buyer}'), ('Contract type', '{f:contract_type}'), ('Contract value', '{f:contract_value}'),
   ('Effective from', '{f:effective_from}'), ('Renewal due', '{f:renewal_due}'), ('Scope and service levels', '{f:key_terms}'),
   ('Notice period', '{f:notice}'), ('Executed copy held', '{f:signed}')], 'Please check the scope and dates.'),
 'send_supplier_approvals': supplier('cannery'),
 'trade_welcome': ('Welcome for canned goods buyers', 'Canned lines that sell steadily and store for months',
  "Hello {name},\n\nWe can for wholesalers, retailers and caterers. Ask for samples and trade prices, for your shelves or your own label.\n\nWhat you get:\n- The same recipe and fill weight on every run.\n- Your own label: ask about [your private label terms].\n- Long shelf life, stated on each spec sheet.\n- Pallets built to [your pallet configuration] for your warehouse.\n\nReply any time with a question.\n\n{company}"),
}
T = make(P, X)
