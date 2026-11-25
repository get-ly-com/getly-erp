import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen import make, contract, supplier
P = dict(noun='sugar', site='the refinery', cust='sugar buyer',
 inv_title='sugar deliveries', inv_line='for the sugar delivered to your site, by grade and tonnage',
 inv_check='If the weighbridge tickets do not match the tonnes invoiced, reply and we will check.',
 query='a tonnage difference or a grade issue', common_title='Refinery sales replies', check_with='the refinery dispatch team', next='sugar delivery',
 office='refinery sales office', renew_if='If your grades, tonnes or delivery pattern are changing,', plan='refinery output',
 bday='from the refinery floor to the dispatch team', review_subj='How is our sugar running on your line?',
 review_line='A few words on grade consistency and delivery reliability help other food and drinks makers choose a supplier.',
 thanks_line='We hope the sugar arrived on time, to spec and ready for your line.',
 lead_for='each grade and pack', wb_subj='Sugar supply for your next production run',
 wb_line='If you need sugar again, reply with your grades and monthly tonnes and we will send a fresh quote.',
 ft_subj='Sugar supply', ft_line='refines and delivers sugar in the grade and pack food and drinks makers need',
 fu='sugar supply', hold='Do not use it in production', news_subj='Refinery news this month',
 qchange='grades, pack sizes or delivery schedule', arrives='sugar delivery')
X = {
 'trade_faq': ('Sugar buyer questions', [
  "What is the minimum sugar order? Orders start at [your minimum order], bagged or bulk.",
  "Which food safety certificates cover your sugar? Our refinery holds [your certifications].",
  "Do you supply liquid sugar? Ask about [your liquid range].",
  "How soon can sugar arrive? Usually [your lead time] for stocked grades.",
  "Can you deliver bulk sugar to our silo? We deliver to [your delivery area]. Tell us your silo or bag storage set-up and we will confirm tanker or pallet delivery."]),
 'send_sugar_and_molasses_sales_contracts': contract('Send: sugar or molasses sales contract',
  'Your sugar contract details from {company}', 'Here is a summary of your sugar or molasses contract with us:',
  [('Buyer or grower', '{f:buyer}'), ('Contract type', '{f:contract_type}'), ('Tonnes contracted', '{f:contract_tonnes}'),
   ('Start date', '{f:starts_on}'), ('Renewal due', '{f:renewal_due}'), ('Key obligations', '{f:key_terms}'),
   ('Notice period', '{f:notice}'), ('Executed copy held', '{f:signed}')], 'Please check the tonnes and dates.'),
 'send_supplier_approvals': supplier('refinery'),
 'trade_welcome': ('Welcome for sugar buyers', 'Sugar in the grade and pack your line needs',
  "Hello {name},\n\nWe supply bakeries, drinks makers and food factories with sugar in volume. Ask for a quote by grade and pack.\n\nWhat you get:\n- Grades to spec, from [your sugar grades].\n- Packs from [your pack sizes] up to bulk tanker.\n- Prices fixed for a term: ask about [your contract terms].\n- Deliveries scheduled to your production plan.\n\nReply any time with a question.\n\n{company}"),
}
T = make(P, X)
