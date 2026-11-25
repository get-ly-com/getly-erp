import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen import make, contract, supplier
P = dict(noun='oil', site='the oil mill', cust='oil buyer',
 inv_title='edible oil', inv_line='for the cooking oil delivered to you, by bottle, drum or bulk',
 inv_check='If the litres or drum count do not match your delivery note, reply and we will check.',
 query='a short delivery or a damaged drum', common_title='Oil mill replies', check_with='the oil mill dispatch team', next='oil delivery',
 office='oil mill office', renew_if='If your oil types, volumes or pack sizes are changing,', plan='pressing and refining',
 bday='from the press hall to the tanker drivers', review_subj='How is our oil working in your kitchen?',
 review_line='A few words on frying life, quality and delivery help other kitchens and food makers choose.',
 thanks_line='We hope the oil arrived on time, sealed and to spec.',
 lead_for='each oil and pack', wb_subj='Need cooking oil again?',
 wb_line='If you need oil again, reply with the types and volumes you use and we will send a fresh quote.',
 ft_subj='Edible oil', ft_line='presses, refines and delivers edible oils for restaurants, food makers and wholesalers',
 fu='edible oil supply', hold='Do not use or sell it', news_subj='News from the oil mill this month',
 qchange='oil types, pack sizes or delivery days', arrives='oil delivery')
X = {
 'trade_faq': ('Oil buyer questions', [
  "What is the minimum oil order? Orders start at [your minimum order], by bottle, drum or bulk.",
  "Which oils do you supply? We supply [your oil types].",
  "Do you collect used cooking oil? Ask about [your used oil collection].",
  "How soon can oil arrive? Usually [your lead time], depending on oil type and pack.",
  "Can you deliver bulk oil to our plant? We deliver to [your delivery area]. Tell us your tank or IBC set-up and we will confirm the right delivery method."]),
 'send_oil_supply_and_tolling_contracts': contract('Send: oil supply or tolling contract',
  'Your oil contract details from {company}', 'Here is a summary of your oil supply or tolling contract with us:',
  [('Buyer', '{f:buyer}'), ('Contract type', '{f:contract_type}'), ('Tonnes contracted', '{f:contract_tonnes}'),
   ('Effective from', '{f:effective_from}'), ('Expiry date', '{f:expires_on}'), ('Key terms and service levels', '{f:key_terms}'),
   ('Notice period', '{f:notice}'), ('Executed copy held', '{f:signed}')], 'Please check the tonnes and dates.'),
 'send_supplier_approvals': supplier('oil mill'),
 'trade_welcome': ('Welcome for oil buyers', 'Cooking oil in the pack you use, at a steady price',
  "Hello {name},\n\nWe supply restaurants, food makers and wholesalers with edible oils. Ask for a quote by oil type and pack size.\n\nWhat you get:\n- Packs from [your pack sizes] up to bulk tanker.\n- A spec sheet with each oil.\n- Prices fixed for a term: ask about [your contract terms].\n- Standing orders, so you do not run dry.\n\nReply any time with a question.\n\n{company}"),
}
T = make(P, X)
