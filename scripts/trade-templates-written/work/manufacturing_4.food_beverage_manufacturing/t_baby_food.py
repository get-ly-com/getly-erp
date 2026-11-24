import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen import make, contract, supplier
P = dict(noun='baby food', site='our baby food kitchen', cust='baby food stockist',
 inv_title='baby food', inv_line='for the baby food cases in your recent delivery',
 inv_check='If a case count or batch code does not match your goods-in record, reply and we will check.',
 query='a short case or damaged packs', common_title='Baby food team replies', check_with='our quality team', next='store delivery',
 office='customer office', renew_if='If your range, age stages or volumes are changing,', plan='production',
 bday='from the kitchen to the quality team', review_subj='How is our baby food selling?',
 review_line='A few words on what parents say, how the range sells and how deliveries arrive help other stores choose.',
 thanks_line='We hope every case arrived sealed, in date and ready for your shelf.',
 lead_for='each product', wb_subj='Our baby food range for your shelves',
 wb_line='If you would like to stock our range again, reply and we will send the current list with full spec sheets.',
 ft_subj='Baby food', ft_line='makes baby food for retailers, pharmacies and distributors, with full ingredient and allergen sheets',
 fu='stocking our baby food', hold='Take it off sale now', news_subj='Baby food range news this month',
 qchange='products, case sizes or delivery dates', arrives='baby food delivery')
X = {
 'trade_faq': ('Baby food stockist questions', [
  "Which food safety certificates do you hold? We hold [your certifications]. Copies are available on request.",
  "What is the smallest trade order? Store orders start at [your minimum order].",
  "What shelf life do products have? It varies by product. Each sheet states it, and we ship with [your minimum remaining shelf life].",
  "Can you make own-label products? Ask about [your own-label service].",
  "Do you supply stores outside our area? We supply [your delivery area]. Send your store or warehouse address and we will confirm delivery days and how stock is protected in transit."]),
 'send_baby_food_distribution_agreements': contract('Send: baby food distribution agreement',
  'Your baby food distribution agreement', 'Here is a summary of your baby food distribution agreement with us:',
  [('Buyer', '{f:buyer}'), ('Contract type', '{f:contract_type}'), ('Annual value', '{f:annual_value}'),
   ('Effective from', '{f:effective_from}'), ('End date', '{f:ends_on}'), ('Key obligations', '{f:key_terms}'),
   ('Notice period', '{f:notice}'), ('Signed by both parties', '{f:signed}')], 'Please check the dates and obligations.'),
 'trade_welcome': ('Welcome for baby food stockists', 'Baby food your shelf can trust, with every label detail ready',
  "Hello {name},\n\nWe supply retailers, pharmacies and distributors with baby food. Ask for trade samples and a price list, with full ingredient and allergen sheets.\n\nWhat you get:\n- Ingredient, allergen and nutrition sheets with the samples, so your buyers can check them.\n- A batch code on every case, linked to [your traceability records].\n- Ranges grouped by [your age stages], so parents find what they need.\n- Orders on an agreed schedule, with notice if a line changes.\n\nReply any time with a question.\n\n{company}"),
 'pack_message': ('Baby food recall hold', "{company}: please hold batch {batch} of {product}. Take it off sale now and wait for our instructions."),
}
T = make(P, X)
