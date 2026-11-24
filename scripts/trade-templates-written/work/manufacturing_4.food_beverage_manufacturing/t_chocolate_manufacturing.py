import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen import make, contract, supplier
P = dict(noun='chocolate', site='our chocolate kitchen', cust='chocolate buyer',
 inv_title='chocolate', inv_line='for the chocolate bars, boxes and gifts in your recent delivery',
 inv_check='If a case arrived short or bloomed from heat, reply before paying and we will check.',
 query='a short case or heat-damaged chocolate', common_title='Chocolate kitchen replies', check_with='the chocolate kitchen', next='chocolate order',
 office='chocolate kitchen office', renew_if='Seasonal chocolate is made months ahead, so if your ranges or volumes are changing,', plan='the season',
 bday='from the tempering room to the packing bench', review_subj='How is our chocolate selling?',
 review_line='A few words on taste, packaging and how the chocolate sells help other shops and hotels choose.',
 thanks_line='We hope the chocolate arrived cool, unmarked and ready for your shelf.',
 lead_for='each line and season', wb_subj='New chocolate from {company}',
 wb_line='We have new bars and gift lines since then. Reply and we will send samples and the current list.',
 ft_subj='Chocolate', ft_line='makes chocolate bars, boxes and gifts for retailers, hotels and own-label brands',
 fu='chocolate for your range', hold='Take it off sale', news_subj='From the chocolate kitchen this month',
 qchange='the lines, packaging or delivery dates', arrives='chocolate delivery', transport=', packed cool')
X = {
 'trade_faq': ('Chocolate buyer questions', [
  "What is the minimum chocolate order? Shelf and gift orders start at [your minimum order].",
  "Where does your cocoa come from? We source from [your cocoa origins].",
  "How long does the chocolate keep? Each product sheet gives the shelf life.",
  "How early should we book seasonal chocolate? Book by [your seasonal cut-off].",
  "Can you ship chocolate in warm weather? We ship to [your delivery area]. In warm months we use [your cool packing method] and will tell you honestly if a route is too risky."]),
 'send_chocolate_retailer_and_co_manufacturing': contract('Send: chocolate retail or co-manufacturing agreement',
  'Your chocolate agreement with {company}', 'Here is a summary of your chocolate retail or co-manufacturing agreement with us:',
  [('Buyer', '{f:buyer}'), ('Contract type', '{f:contract_type}'), ('Contract value', '{f:contract_value}'),
   ('Start date', '{f:starts_on}'), ('Renewal due', '{f:renewal_due}'), ('Scope and service levels', '{f:key_terms}'),
   ('Notice period', '{f:notice}'), ('Season', '{f:season}')], 'Please check the season and dates.'),
 'send_cocoa_sustainability': contract('Send: cocoa sourcing certificate',
  'Your cocoa sourcing certificate from {company}', 'Here are the cocoa sourcing details for your chocolate:',
  [('Certificate reference', '{f:cert_ref}'), ('Scheme', '{f:scheme}'), ('Origin', '{f:origin}'),
   ('Tonnes covered', '{f:tonnes}'), ('Deforestation due diligence done', '{f:eudr_ok}')],
  'Keep this with your sourcing records.'),
 'send_supplier_approvals': supplier('chocolate kitchen'),
 'trade_welcome': ('Welcome for chocolate buyers', 'Chocolate your customers come back for',
  "Hello {name},\n\nWe make chocolate for retailers, hotels and brands. Ask for samples and prices for stock or own-label lines.\n\nWhat you get:\n- Taste the range before you stock it.\n- Own-label and custom moulds: ask about [your custom options].\n- Seasonal orders planned early, so they land before your selling season.\n- Packaging made for shelf, gift or hotel use.\n\nReply any time with a question.\n\n{company}"),
}
T = make(P, X)
