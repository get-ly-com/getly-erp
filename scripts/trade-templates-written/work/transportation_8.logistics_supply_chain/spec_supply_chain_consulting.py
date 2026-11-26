V = dict(
    job='engagement', jobs='supply chain project', client='client', clients='operations and supply chain leaders',
    ref='engagement or proposal number', inv_cover='consulting work on your engagement for the period',
    pause_what='further work on your engagement', check_what='this with the lead consultant',
    team='consulting team', agreement='engagement letter', change_what='scope, sites or timelines',
    thanks_line='We hope the findings and the action list are useful to your team.',
    welcome_line='Our first step is a short call to agree the question we are answering. Then we will send the list of data we need, usually orders, stock and freight costs.',
    win_what='a supply chain review', win_line='If costs or service have moved since then, a short follow-up review could show where.',
    pitch_line='reviews network, stock and transport for businesses whose logistics costs are rising or service is slipping, and gives you a short list of actions.',
    follow_what='a supply chain review', delivery='document delivery', news_subject='Supply chain notes',
    quote_vars='scope, sites or timelines', quote_line='It is based on the scope we agreed on our call.',
    booking='workshop', remind_line='Please bring anyone who owns the data or decisions we will discuss.',
    two_h_line='Please have the data we asked for to hand.',
    visit='site visit', cancel_line='', service_noun='engagement', plan_line='',
    welcome_tail='You will get a written summary after each stage.', win_tail='If you have a question on your supply chain, reply and we will take a look.',
)

FOOT = '\n\nIf anything here is wrong, reply to this email and we will correct it.\n\n{company}'
O = {
    'trade_faq': ('Answers to common questions', {'replies': [
        'How much does a project cost? It depends on the scope. We send a fixed price after our first call.',
        'How long does it take? Most of our work is scoped in weeks, not months. The proposal sets the dates.',
        'Do you sell software or services? [your independence policy].',
        'What data do you need? Usually orders, stock and freight costs. We send you a list.',
        'Is our data kept confidential? Yes. We can sign an NDA if you want one.']}),
    'send_client_data_sharing_permissions': ('Send: data sharing permission', {
        'subject': 'Your data sharing permission with {company}',
        'body': 'Hello {name},\n\nThis is the permission we hold to use and share your data for the engagement:\n\nClient: {f:full_name}\nConsent type: {f:consent_type}\nDate given: {f:given_on}\nConsent status: {f:consent_status}\nPeople covered: {f:people_covered}\nMethod: {f:method}\nReview by: {f:review_by}' + FOOT}),
    'send_client_deliverables': ('Send: deliverable', {
        'subject': 'Deliverable: {f:deliverable}',
        'body': 'Hello {name},\n\nHere is where this deliverable stands:\n\nDeliverable: {f:deliverable}\nType: {f:type}\nDue date: {f:due_date}\nReview rounds: {f:review_rounds}\nAccepted by you: {f:client_accepted}\n\nPlease send your comments by reply so we can close the review.' + FOOT}),
    'send_current_state_assessments': ('Send: current state assessment', {
        'subject': 'Current state assessment for {f:site}',
        'body': 'Hello {name},\n\nHere is a summary of the current state assessment:\n\nSite: {f:site}\nLead consultant: {f:lead_consultant}\nAssessment date: {f:assessment_date}\nMaturity score: {f:maturity_score}\nGaps found: {f:gaps_found}\n\nWe will go through each gap with you before we agree the actions.' + FOOT}),
    'send_engagement_scoping': ('Send: engagement scope', {
        'subject': 'Scope for {f:engagement}',
        'body': 'Hello {name},\n\nHere is the scope we agreed for your engagement:\n\nEngagement: {f:engagement}\nStart date: {f:start_date}\nWorkstreams: {f:workstreams}\nConsultant days: {f:consultant_days}\nFee: {f:fee}' + FOOT}),
    'send_implementation_milestones': ('Send: implementation milestone', {
        'subject': 'Milestone update: {f:milestone}',
        'body': 'Hello {name},\n\nHere is the latest on this implementation milestone:\n\nMilestone: {f:milestone}\nStatus: {f:status}\nDue date: {f:due_date}\nPercent complete: {f:percent_complete}' + FOOT}),
    'send_savings_opportunities': ('Send: savings opportunity', {
        'subject': 'Savings opportunity: {f:opportunity}',
        'body': 'Hello {name},\n\nHere is a savings opportunity we found in your supply chain:\n\nOpportunity: {f:opportunity}\nArea: {f:area}\nConfidence: {f:confidence}\nEstimated annual saving: {f:annual_saving}\n\nThis is an estimate from your data. We can test it with your team before you act on it.' + FOOT}),
    'send_supply_chain_engagement_letters': ('Send: engagement letter', {
        'subject': 'Your engagement letter with {company}',
        'body': 'Hello {name},\n\nHere is a summary of your engagement letter with us:\n\nClient: {f:counterparty}\nContract type: {f:contract_type}\nContract value: {f:contract_value}\nEffective from: {f:effective_from}\nRenewal date: {f:renewal_date}\nBreak notice: {f:break_notice}\nSigned copy held: {f:signed_copy}\nService terms: {f:sla_terms}' + FOOT}),
    'trade_welcome': ('Welcome, in your words', {
        'subject': 'Find where your supply chain leaks money',
        'body': 'Hello {name},\n\nWe work with businesses whose logistics costs are rising or whose service is slipping. We give you a practical review of network, stock and transport, with actions you can take.\n\nWhat you get with us:\n- We agree the question first, then scope the work to it.\n- We work from your own orders, stock and freight bills, not a template.\n- A short list of changes, each with an owner and an expected effect.\n- Help with tenders, layout or planning if you want it.\n\nReply any time with a question.\n\n{company}'}),
    'pack_message': ('Weekly status', {'body': '{company}: this week on your engagement: {summary}. Reply with any questions.'}),
}
