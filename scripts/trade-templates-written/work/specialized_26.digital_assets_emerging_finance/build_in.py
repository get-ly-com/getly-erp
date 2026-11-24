"""Rebuild in/<code>.json for digital_assets_emerging_finance trades; prints md5 of the jsonb text form."""
import json, hashlib, os
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
G = 'specialized_26.digital_assets_emerging_finance.'
def E(mk,key,title,subject,body): return {"key":key,"body":{"body":body,"subject":subject},"kind":"email","title":title,"module_key":mk}
def S(mk,key,title,body): return {"key":key,"body":{"body":body},"kind":"sms","title":title,"module_key":mk}
def C(mk,key,title,replies): return {"key":key,"body":{"replies":replies},"kind":"canned","title":title,"module_key":mk}
TAIL = "\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}"
def SEND(key, thing, fields):
    return E('crm', key, 'Send: '+thing, 'Your %s details from {company}' % thing,
             "Hello {name},\n\nHere are the details of your %s with us:\n\n" % thing + "\n".join(fields) + TAIL)
def FAQ(a, b, cost):
    return C('chat','trade_faq','Answers to common questions',[a,b,"What does %s cost? It depends on scope, volumes and timeline. After a short call we send a written quote for your case. Typical starting points: [your pricing guide]." % cost,"How quickly will we hear back? We reply [within 1 working day]. We serve [your area or regions served] and can meet in person or online."])
def WEL(intro, items, subject):
    return E('crm','trade_welcome','Welcome, in your words',subject,"Hello {name},\n\n"+intro+"\n\nWhat you get with us:\n"+"\n".join("- "+i for i in items)+"\n\nReply any time if you have a question.\n\n{company}")

HEAD = [
 E('accounting','invoice_sent','Invoice sent','Invoice {invoice_no} from {company}',"Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}."),
 E('accounting','receipt','Payment receipt','Thank you, payment received',"Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}."),
 E('accounting','reminder_1','Payment reminder (friendly)','Reminder: invoice {invoice_no} is due',"Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this."),
 E('accounting','reminder_2','Payment reminder (overdue)','Invoice {invoice_no} is now overdue',"Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice."),
 E('accounting','reminder_final','Final notice','Final notice: invoice {invoice_no}',"Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection."),
 C('chat','common','Saved replies',["Thanks, I am looking into this now.","Could you send your subscription number so I can check?","Sorry for the trouble. Here is what we will do: ...","Glad that is sorted. Anything else?"]),
]
MID = [
 S('chat','auto_reply','Out-of-hours reply',"Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."),
 E('contracts','renewal_due','Renewal coming up','Your agreement renews on {renewal_date}',"Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then."),
 E('crm','birthday','Birthday greeting','Happy birthday from {company}',"Hello {name},\n\nEveryone at {company} wishes you a happy birthday."),
 E('crm','review_ask','Ask for a review','How did we do?',"Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot."),
]
THANK = E('crm','thank_you','Thank you after Subscription','Thank you from {company}',"Hello {name},\n\nThank you for your subscription. We hope everything was as you expected. Reply any time if not.")
TAILROWS = [
 E('crm','welcome','Welcome new Customer','Welcome to {company}',"Hello {name},\n\nWelcome to {company}. Your onboarding plan and who to contact are attached."),
 E('crm','win_back','Win back a lapsed Customer','We miss you at {company}',"Hello {name},\n\nIt has been a while since your last subscription. Here is what is new, and we would love to see you again."),
 S('crm','thank_you_sms','Thank-you text',"Thanks for your subscription with {company}, {name}. Reply here if you need anything."),
 E('discovery','first_touch','First touch to a lead','A quick idea for {lead_company}',"Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?"),
 E('discovery','follow_up','Lead follow-up','Following up',"Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later."),
 E('marketing','newsletter','Monthly newsletter','News from {company} this month',"Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon."),
 E('marketing','offer','Seasonal offer','{offer_title} at {company}',"Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}."),
 S('marketing','offer_sms','Offer text',"{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
 S('projects','update','Weekly update',"{company}: this week on project: {summary}."),
 E('revenue','quote_follow','Quote follow-up','Any questions about your quote?',"Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need."),
 E('revenue','quote_sent','Quote sent','Your quote from {company}',"Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead."),
 E('scheduler','confirmed','Booking confirmed','Your subscription is booked for {date}',"Hello {name},\n\nYour subscription is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link."),
 E('scheduler','no_show','Missed booking','We missed you today',"Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?"),
 E('scheduler','recall','Time to book again','Time to book your next {service}',"Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}"),
 E('scheduler','reminder','Appointment reminder email','Reminder: {service} on {date}',"Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}"),
 S('scheduler','reminder_24h','Reminder 24 hours before',"Reminder: your subscription with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."),
 S('scheduler','reminder_2h','Reminder 2 hours before',"See you at {time} today at {company}."),
 E('subscriptions','cancel','Cancellation confirmed','Your plan has been cancelled',"Hello {name},\n\nYour {plan} plan ends on {end_date}. We are sorry to see you go; reply to tell us why if you have a moment."),
 E('subscriptions','failed','Payment failed','We could not take your payment',"Hello {name},\n\nYour payment for {plan} did not go through. Please update your card here: {link}"),
 E('subscriptions','plan_change','Plan changed','Your {company} plan has changed',"Hi {name},\n\nYour plan with {company} is now {plan} at {amount}.\n\nThank you for staying with us."),
 E('subscriptions','renewal','Renewal notice','Your plan renews on {renewal_date}',"Hello {name},\n\nYour {plan} plan renews on {renewal_date} for {amount}. No action needed."),
 E('subscriptions','trial_ending','Trial ending','Your trial ends on {end_date}',"Hi {name},\n\nYour trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep it.\n\nIf you would rather not continue, you can cancel before then."),
 S('subscriptions','pack_message','Trial ending',"{company}: your trial ends in {days} days. Pick a plan to keep your data."),
]
T = {
'digital_asset_infrastructure': (
 FAQ("Which countries do you serve? [your supported jurisdictions]. Rules change, so we confirm for your case.","Is this financial advice? No. We provide technology. Your legal and compliance teams decide what you offer.","a platform demo"),
 [SEND('send_client_service_agreements','client service agreements and slas',["Client: {f:client}","Service: {f:service}","Annual value: {f:value}","Uptime target: {f:uptime_target}","Term end: {f:term_end}"]),
  SEND('send_exchange_connectivity','exchange connectivity',["Venue: {f:venue}","Status: {f:status}","Checked on: {f:checked_on}","API latency (ms): {f:api_latency_ms}"]),
  SEND('send_wallet_provisioning','wallet provisioning',["Client: {f:client}","Wallet type: {f:wallet_type}","Created on: {f:created_on}","Wallets created: {f:wallets_created}"])],
 WEL("For fintechs, payment firms and platforms adding wallets, stablecoin payments or settlement. Book a demo.",["APIs for the core flows: Wallet creation, transfers and settlement through clear APIs.","Compliance checks built in: Screening and reporting tools for your compliance team.","Sandbox first: Test everything in a sandbox before going live.","Support for your launch: A named contact through integration and go-live."],"Add digital assets to your product without building the plumbing")),
'tokenization': (
 FAQ("Is tokenization legal for our asset? It depends on the asset and jurisdiction. Get legal advice; we work with your lawyers.","Will this attract investors? We cannot promise that. Tokenization changes how assets are held, not their value.","a tokenization project"),
 [SEND('send_cap_table','cap table',["Holder: {f:holder}","Lock up end: {f:lock_up_end}","Tokens held: {f:tokens_held}","Transferable: {f:transferable}"]),
  SEND('send_corporate_actions','corporate actions',["Token: {f:token}","Action: {f:action}","Record date: {f:record_date}","Distribution amount: {f:distribution_amount}"]),
  SEND('send_investor_data_privacy','investor data and privacy consents',["Investor: {f:investor}","Data: {f:data}","Consent given: {f:consent_given}","Data request: {f:request}","Records: {f:records}","Given on: {f:given_on}"]),
  SEND('send_investor_whitelisting','investor whitelisting',["Investor: {f:investor}","Allocation: {f:allocation}","KYC passed: {f:kyc_passed}","Accredited: {f:accredited}"]),
  SEND('send_issuer_spv_agreements','issuer mandate and spv agreements',["Issuer: {f:issuer}","Underlying asset: {f:asset}","Target raise: {f:raise_value}","Platform fee: {f:fee}","Signed on: {f:signed_on}"]),
  SEND('send_kyc_aml_reviews','investor kyc and aml',["Investor: {f:investor}","Risk: {f:risk}","Checks: {f:checks}","Accredited: {f:accredited}"]),
  SEND('send_regulatory_filings','securities filings',["Filing: {f:filing}","Jurisdiction: {f:jurisdiction}","Filed on: {f:filed_on}","Investors reported: {f:investors_reported}"]),
  SEND('send_token_offerings','token offerings',["Issuer: {f:issuer}","Asset class: {f:asset_class}","Issue date: {f:issue_date}","Tokens issued: {f:tokens_issued}"])],
 WEL("For asset owners, fund managers and issuers exploring tokenization. Book a consultation on how it could work for your asset.",["Structure options: We explain common structures and what your lawyers will need to review.","Investor onboarding: Identity checks and whitelists built into the token.","Registry and reporting: Cap table and distributions managed on the platform.","Clear next steps: A plan covering technology, partners and timeline."],"Turn your asset into a token investors can actually hold")),
'blockchain_infrastructure': (
 FAQ("Do you hold our keys? No. Node infrastructure does not need your private keys.","Can we leave easily? Yes. Contract terms are [your contract terms].","a node infrastructure plan"),
 [SEND('send_customer_slas_credits','customer slas and service credits',["Customer: {f:customer}","Plan: {f:plan}","Uptime commitment: {f:uptime_commitment}","Value: {f:value}","Service credits issued: {f:credits_issued}","End on: {f:end_on}"]),
  SEND('send_customer_support_tickets','customer support tickets',["Customer: {f:customer}","Topic: {f:topic}","Opened on: {f:opened}","Hours to resolve: {f:hours_to_resolve}","SLA credit: {f:sla_credit}"]),
  SEND('send_gas_usage','gas usage',["Project: {f:project}","Month: {f:month}","Gas spent: {f:gas_spent}","Transactions: {f:transactions}"]),
  SEND('send_rpc_endpoints','rpc endpoints',["Customer: {f:customer}","Chain: {f:chain}","Plan tier: {f:plan_tier}","Requests per day: {f:requests_per_day}"])],
 WEL("For wallets, exchanges and app teams who need fast RPC, archive nodes or validators without running them in-house. Book a demo.",["Dedicated endpoints: Your own capacity, not a shared public pool.","Archive and indexing: Historical data and indexed queries for analytics and wallets.","Monitoring included: Alerts on sync and latency, with a person to call.","Many chains: Support for [your supported chains] from one account."],"Nodes that stay up when your users show up")),
'digital_custody': (
 FAQ("Are our assets insured? It depends on [your insurance terms]. We explain what is and is not covered.","Is this investment advice? No. We provide custody services, not advice on what to hold.","a custody setup"),
 [SEND('send_custody_accounts','custody accounts',["Client: {f:client}","Opened on: {f:opened_on}","Assets under custody: {f:assets_under_custody}","Segregated: {f:segregated}"]),
  SEND('send_custody_agreements','custody agreements and slas',["Client: {f:client}","Segregation: {f:segregation}","Annual custody fee: {f:fee}","Withdrawal SLA (hours): {f:withdrawal_sla_hours}","Signed on: {f:signed_on}"]),
  SEND('send_insurance_coverage','insurance coverage',["Policy: {f:policy}","Coverage: {f:coverage}","Expiry date: {f:expiry}","Limit: {f:limit}"]),
  SEND('send_kyc_and_travel_rule','kyc and travel rule',["Client: {f:client}","Transfers screened: {f:transfers}","Travel rule data sent: {f:travel_rule_sent}","Sanctions clear: {f:sanctions_clear}"]),
  SEND('send_withdrawal_approvals','withdrawal approvals',["Request ref: {f:request_ref}","Asset: {f:asset}","Amount: {f:amount}","Approvals received: {f:approvals_received}"])],
 WEL("For funds, corporate treasuries and platforms that hold digital assets. Book a consultation on custody, approvals and reporting.",["Clear control setup: Approval rules and roles set so no single person can move funds.","Reporting for audits: Statements and logs your auditors can use.","Onboarding support: We help you move assets in a controlled way.","Plain terms: We explain how assets are held and what protections apply, as [your custody terms]."],"Know exactly who can move your digital assets")),
'decentralized_finance': (
 FAQ("Does a review mean the protocol is safe? No review can promise that. It lowers risk; it does not remove it.","Is this financial or legal advice? No. Get legal advice for your jurisdiction separately.","a protocol review"),
 [SEND('send_governance_proposals','governance proposals',["Proposal: {f:proposal}","Votes for: {f:votes_for}","Votes against: {f:votes_against}","Passed: {f:passed}"]),
  SEND('send_liquidation_events','liquidation events',["Position ID: {f:position_id}","Event date: {f:event_date}","Collateral liquidated: {f:collateral_liquidated}","Health factor: {f:health_factor}"]),
  SEND('send_user_loss_claims','user loss claims',["User wallet: {f:wallet}","Cause: {f:cause}","Claimed on: {f:claimed}","Amount lost: {f:amount_lost}","Reimbursed: {f:reimbursed}"])],
 WEL("For DeFi teams preparing a launch or upgrade. Book a call to scope a smart contract and economic risk review.",["Code and economics: We review smart contracts and incentive design, including oracle and liquidity risks.","Findings you can fix: Clear issues with severity and suggested fixes.","Re-check after fixes: We review your fixes before you launch.","Plain summary: A summary your community can read."],"Launch your protocol with fewer surprises")),
'digital_identity': (
 FAQ("Where is user data stored? In [your data locations]. We explain retention and deletion.","Does it meet our KYC rules? It supports common checks; your compliance team confirms fit for your rules.","an identity verification demo"),
 [SEND('send_biometric_consent_records','biometric consent records',["User: {f:user}","Purpose: {f:purpose}","Explicit consent recorded: {f:explicit_consent}","Withdrawn: {f:withdrawn}","Records: {f:records}","Given on: {f:given_on}"]),
  SEND('send_credential_issuance','credential issuance',["Holder: {f:holder}","Credential type: {f:credential_type}","Issued on: {f:issued_on}","Credentials issued: {f:credentials_issued}"]),
  SEND('send_data_protection_requests','data subject requests',["Subject: {f:subject}","Request: {f:request}","Days to complete: {f:days_to_complete}","Completed: {f:completed}"]),
  SEND('send_identity_verifications','identity verifications',["Applicant: {f:applicant}","Document type: {f:document_type}","Match score: {f:match_score}","Verified: {f:verified}"]),
  SEND('send_liveness_checks','liveness checks',["Session ID: {f:session_id}","Check date: {f:check_date}","Liveness score: {f:liveness_score}","Passed: {f:passed}"]),
  SEND('send_relying_party_agreements','relying party agreements and slas',["Client: {f:client}","Service: {f:service}","Checks per month: {f:checks_per_month}","Value: {f:value}","End on: {f:end_on}"]),
  SEND('send_user_disputes','user verification disputes',["User: {f:user}","Topic: {f:topic}","Raised on: {f:raised}","Days to close: {f:days_to_close}","Decision overturned: {f:overturned}"])],
 WEL("For platforms, banks and marketplaces that need to know who their users are. Book a demo of identity checks and reusable credentials.",["Shorter sign-up: Document and liveness checks in a few steps on mobile.","Reusable credentials: Users can share verified details again without repeating checks.","Fraud signals: Risk checks on devices and documents for your review team.","Privacy by design: Only the data you need is shared and stored."],"Verify real people without losing them at sign-up")),
}
def jtext(v):
    if isinstance(v, dict):
        ks = sorted(v, key=lambda k: (len(k.encode()), k.encode()))
        return '{' + ', '.join(json.dumps(k, ensure_ascii=False) + ': ' + jtext(v[k]) for k in ks) + '}'
    if isinstance(v, list): return '[' + ', '.join(jtext(x) for x in v) + ']'
    return json.dumps(v, ensure_ascii=False)
for short, (faq, sends, wel) in T.items():
    rows = HEAD + [faq] + MID + sends + [THANK, wel] + TAILROWS
    json.dump(rows, open(os.path.join(ROOT, 'in', G + short + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(short, hashlib.md5(jtext(rows).encode()).hexdigest())
