import json, os
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
G = 'marketing_17.sales_services.'
base = json.load(open(os.path.join(ROOT, 'in', G + 'sales_outsourcing.json'), encoding='utf-8'))
B = {r['key']: r for r in base}
SHARED_HEAD = ['invoice_sent', 'receipt', 'reminder_1', 'reminder_2', 'reminder_final', 'common']
SHARED_MID = ['thank_you']
SHARED_TAIL = ['welcome', 'win_back', 'thank_you_sms', 'first_touch', 'follow_up', 'newsletter', 'offer', 'offer_sms',
               'approval', 'pack_message', 'quote_follow', 'quote_sent', 'confirmed', 'no_show', 'recall', 'reminder',
               'reminder_24h', 'reminder_2h', 'cancel', 'failed', 'plan_change', 'renewal', 'trial_ending']


def faq(replies):
    return {"key": "trade_faq", "body": {"replies": replies}, "kind": "canned", "title": "Answers to common questions", "module_key": "chat"}


def send(key, label, fields):
    lines = '\n'.join(f'{a}: {{f:{b}}}' for a, b in fields)
    return {"key": key, "body": {"body": f"Hello {{name}},\n\nHere are the details of your {label} with us:\n\n{lines}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{{company}}",
            "subject": f"Your {label} details from {{company}}"}, "kind": "email", "title": f"Send: {label}", "module_key": "crm"}


def welcome(intro, items, subject):
    pts = '\n'.join(f'- {a}: {b}' for a, b in items)
    return {"key": "trade_welcome", "body": {"body": f"Hello {{name}},\n\n{intro}\n\nWhat you get with us:\n{pts}\n\nReply any time if you have a question.\n\n{{company}}", "subject": subject},
            "kind": "email", "title": "Welcome, in your words", "module_key": "crm"}


def build(f, sends, w, head_extra=None, tail=None):
    rows = [B[k] for k in SHARED_HEAD] + [f, B['auto_reply']] + (head_extra or []) + [B['renewal_due'], B['birthday'], B['review_ask']] + sends + [B['thank_you'], w]
    rows += tail if tail is not None else [B[k] for k in SHARED_TAIL]
    return rows


T = {}
T['appointment_setting'] = build(
    faq(["How do you charge? [Your fee model, for example monthly or per qualified meeting].", "What counts as qualified? You set the criteria with us before outreach starts.", "Do you follow data rules? Yes. Outreach follows [your local data protection and calling rules].", "How soon do meetings start? Usually [your typical ramp-up time] after lists and scripts are approved."]),
    [send('send_appointment_billing', 'appointment billing', [('Client', 'client'), ('Appointments billed', 'appointments_billed'), ('Rate per appointment', 'rate_per_appointment'), ('Period', 'period')]),
     send('send_appointment_setting_agreements', 'client appointment setting agreements', [('Client', 'client'), ('Model', 'model'), ('Qualification criteria agreed', 'qualification_criteria'), ('Credit for no shows', 'credit_for_no_shows'), ('Renewal date', 'renewal_date'), ('Monthly fee', 'monthly_fee')]),
     send('send_booked_appointments', 'booked appointments', [('Prospect', 'prospect'), ('Sales rep', 'sales_rep'), ('Appointment date', 'appointment_date'), ('Meeting type', 'meeting_type'), ('Duration (minutes)', 'duration_minutes')]),
     send('send_call_attempts', 'call attempts', [('Prospect', 'prospect'), ('Outcome', 'outcome'), ('Attempts', 'attempts'), ('Connected', 'connected')]),
     send('send_call_recording_qa', 'call recording qa', [('Agent', 'agent'), ('Calls scored', 'calls_scored'), ('Average score', 'average_score'), ('Compliant', 'compliant')]),
     send('send_call_screening_against_do_not_call', 'call screening against do not call', [('List', 'list_name'), ('Register', 'register'), ('Screened on', 'screened_on'), ('Numbers screened', 'numbers_screened'), ('Numbers removed', 'removed')]),
     send('send_contact_consent', 'contact consent', [('Capture source', 'source'), ('Channel', 'channel'), ('Contacts captured', 'contacts'), ('Consent wording version', 'wording_version'), ('Double opt in', 'double_opt_in')]),
     send('send_show_rates', 'show rates', [('Week', 'week'), ('Number booked', 'booked'), ('Number attended', 'attended'), ('No shows', 'no_shows')])],
    welcome("For B2B sales teams whose best sellers spend their days prospecting. Book a call and see how we would fill your calendar with meetings that fit.",
            [("Target lists built for you", "Companies and contacts matched to your ideal customer profile."), ("Multi-touch outreach", "Calls, emails and LinkedIn messages in a planned sequence."), ("Meetings qualified before booking", "Each meeting checked against criteria you agree, such as role, need and timing."), ("Notes handed over", "Your rep gets context on every meeting before it starts.")],
            "More qualified meetings, less time chasing cold leads"))

T['business_development'] = build(
    faq(["Are you an employee or an adviser? We work as [your engagement model].", "How do you charge? [Your fee model].", "Do you work in our sector? We focus on [your sectors].", "How long until results? Business development takes time. We agree milestones up front."]),
    [send('send_confidentiality_agreements', 'confidentiality agreements', [('Counterparty', 'counterparty'), ('Scope', 'scope'), ('Signed on', 'signed_on'), ('Term (months)', 'term_months'), ('Data returned at end', 'data_returned')]),
     send('send_gifts_and_entertainment', 'gifts and entertainment', [('Recipient', 'recipient'), ('Description', 'description'), ('Value', 'value'), ('Approved', 'approved')]),
     send('send_introducer_agreements', 'agent and introducer agreements', [('Agent or introducer', 'introducer'), ('Territory', 'territory'), ('Commission (%)', 'commission_percent'), ('Anti bribery clause', 'anti_bribery_clause'), ('Signed on', 'signed_on'), ('Expected annual value', 'expected_value')]),
     send('send_market_entry_plans', 'market entry plans', [('Market', 'market'), ('Launch date', 'launch_date'), ('Target accounts', 'target_accounts'), ('Budget', 'budget')]),
     send('send_networking_events', 'networking events', [('Event', 'event'), ('Event date', 'event_date'), ('Contacts made', 'contacts_made'), ('Follow ups', 'follow_ups')]),
     send('send_partner_due_diligence', 'partner due diligence', [('Partner', 'partner'), ('Risk score', 'risk_score'), ('Sanctions checked', 'sanctions'), ('Anti bribery signed', 'anti_bribery')]),
     send('send_partner_meetings', 'partner meetings', [('Partner', 'partner'), ('Meeting on', 'meeting_on'), ('Stage', 'stage'), ('Location', 'location'), ('Pipeline value discussed', 'pipeline_value')]),
     send('send_partnership_pipeline', 'partnership pipeline', [('Partner', 'partner'), ('Partnership type', 'partnership_type'), ('Estimated value', 'estimated_value'), ('Stage', 'stage')]),
     send('send_proposal_tracker', 'proposal tracker', [('Opportunity', 'opportunity'), ('Submitted on', 'submitted_on'), ('Proposal value', 'proposal_value'), ('Won', 'won')]),
     send('send_prospect_outreach_consent', 'prospect data and outreach basis', [('Prospect list', 'prospect_list'), ('Source', 'source'), ('Lawful basis', 'lawful_basis'), ('LIA done', 'lia_done'), ('Checked on', 'checked_on'), ('Contacts', 'contacts')])],
    welcome("For owners and directors who know where they want to grow but lack time or contacts. Book a session and leave with a plan.",
            [("Opportunities ranked", "Markets, partners and accounts scored by fit and effort."), ("Introductions made", "Warm approaches to decision-makers, not cold lists."), ("Proposals and pitches built", "Offers and decks shaped for each target."), ("Pipeline you can see", "Every opportunity tracked with next steps.")],
            "A clear route to your next market, partner or big account"))

T['channel_management'] = build(
    faq(["Do you recruit new partners? Yes, matched to your markets and product.", "Which tools do you use? We work with your PRM or CRM, or recommend [your tools].", "How do you charge? [Your fee model].", "Can you cover other countries? We cover [your regions served]."]),
    [send('send_deal_registrations', 'deal registrations', [('Partner', 'partner'), ('End customer', 'end_customer'), ('Expiry date', 'expiry_date'), ('Deal value', 'deal_value'), ('Approved', 'approved')]),
     send('send_mdf_claims', 'mdf claims', [('Partner', 'partner'), ('Activity', 'activity'), ('Claim amount', 'claim_amount'), ('Proof supplied', 'proof_supplied')]),
     send('send_partner_agreements', 'partner agreements', [('Partner', 'partner'), ('Expires on', 'expires_on'), ('Discount (%)', 'discount'), ('Tier', 'tier')]),
     send('send_partner_data_sharing', 'partner data sharing agreements', [('Partner', 'partner'), ('Data shared', 'data_shared'), ('Role', 'role'), ('Signed on', 'signed_on'), ('Records shared', 'records_shared')]),
     send('send_partner_tiers', 'partner tiers', [('Partner', 'partner'), ('Tier', 'tier'), ('Annual revenue', 'annual_revenue'), ('Certified staff', 'certified_staff')]),
     send('send_rebate_claims', 'rebate claims', [('Partner', 'partner'), ('Rebate amount', 'rebate'), ('Period', 'period'), ('Approved', 'approved')])],
    welcome("For manufacturers and software firms selling through resellers, dealers or distributors. Get a review of what is holding your channel back.",
            [("Partners segmented", "Active, growing and dormant partners identified and managed differently."), ("Enablement that sticks", "Training, sales kits and demo material partners actually use."), ("Deal registration and rules", "Clear rules to stop channel conflict with your direct sales."), ("Incentives tied to growth", "Rebates and tiers that reward new customers and growth.")],
            "Get your partners actively selling, not just signed up"))

crm_tail = [B[k] for k in ['welcome', 'win_back', 'thank_you_sms', 'first_touch', 'follow_up']] + [
    {"key": "arrived", "body": {"body": "{company}: {technician} has arrived for your job."}, "kind": "sms", "title": "Technician arrived", "module_key": "field"},
    {"key": "done", "body": {"body": "{company}: your job is done. Thank you, {name}. How did we do? {link}"}, "kind": "sms", "title": "Job done, rate us", "module_key": "field"},
    {"key": "on_way", "body": {"body": "{company}: {technician} is on the way and should arrive around {eta}."}, "kind": "sms", "title": "Technician on the way", "module_key": "field"},
] + [B[k] for k in ['newsletter', 'offer', 'offer_sms', 'approval', 'quote_follow', 'quote_sent', 'confirmed', 'no_show', 'recall', 'reminder', 'reminder_24h', 'reminder_2h', 'cancel', 'failed', 'plan_change', 'renewal', 'trial_ending']]
T['crm_consulting'] = build(
    faq(["Which CRMs do you work with? [Your platforms, for example HubSpot, Salesforce, Zoho or Pipedrive].", "Can you move our data? Yes, with clean-up and duplicate removal.", "How long does setup take? Usually [your typical timeline].", "Do you resell licences? [Your licensing position]. You own your account and data."]),
    [send('send_change_requests', 'change requests', [('Requested by', 'requested_by'), ('Decision', 'decision'), ('Fee impact', 'fee_impact'), ('Days impact', 'days_impact'), ('Change requested', 'request')]),
     send('send_consultant_certifications', 'consultant certifications', [('Consultant', 'consultant'), ('Platform', 'platform'), ('Certification', 'certification'), ('Expires on', 'expires'), ('Exam cost', 'exam_cost')]),
     send('send_crm_requirements', 'crm requirements', [('Requirement', 'requirement'), ('Priority', 'priority'), ('Story points', 'story_points'), ('User group', 'user_group')]),
     send('send_crm_sows_support', 'statements of work and support slas', [('Client', 'client'), ('Phase', 'phase'), ('Priority one response (hours)', 'p_one_response_hours'), ('Fixed price', 'fixed_price'), ('Signed on', 'signed_on'), ('SOW value', 'sow_value')]),
     send('send_data_migration', 'data migration', [('Object', 'object'), ('Records extracted', 'records_extracted'), ('Records loaded', 'records_loaded'), ('Errors', 'errors')]),
     send('send_uat_sign_off', 'uat sign off', [('Module', 'module'), ('Test cases', 'test_cases'), ('Defects', 'defects'), ('Signed off', 'signed_off')]),
     send('send_user_adoption', 'user adoption', [('Team', 'team'), ('Measured on', 'measured_on'), ('Licensed users', 'licensed_users'), ('Weekly active users', 'weekly_active_users')]),
     send('send_workflow_builds', 'workflow builds', [('Workflow', 'workflow'), ('Live on', 'live_on'), ('Triggers', 'triggers'), ('Tested', 'tested')])],
    welcome("For sales teams with a CRM nobody updates, or spreadsheets that have outgrown themselves. Book an assessment of what you need.",
            [("The right system for your size", "We compare options against your process and budget, or fix the one you have."), ("Pipeline that mirrors your sales", "Stages, fields and rules set to how you actually sell."), ("Admin automated", "Follow-ups, reminders and data entry handled automatically."), ("Training your team will use", "Short, role-based training and simple guides.")],
            "A CRM that shows your pipeline and saves your team time"),
    head_extra=[{"key": "pack_message", "body": {"body": "{company}: ticket {ref} is resolved. Reply if it comes back."}, "kind": "sms", "title": "Ticket resolved", "module_key": "chat"}],
    tail=crm_tail)

T['lead_generation'] = build(
    faq(["Is this data compliant? Lists are built and used under [your local data protection rules].", "How do you charge? [Your fee model, for example per lead or monthly].", "Can you replace bad contacts? [Your replacement policy].", "What industries do you cover? [Your sectors and regions]."]),
    [send('send_data_compliance', 'data compliance', [('List name', 'list_name'), ('Lawful basis', 'lawful_basis'), ('Opt in records', 'opt_in_records'), ('Contacts suppressed', 'suppressed')]),
     send('send_lead_buyer_agreements', 'lead buyer agreements and warranties', [('Lead buyer', 'buyer'), ('Lead type', 'lead_type'), ('Consent warranty given', 'consent_warranty'), ('Return window (days)', 'return_window_days'), ('Signed on', 'signed_on'), ('Price per lead', 'price_per_lead')]),
     send('send_lead_delivery', 'lead delivery', [('Client', 'client'), ('Delivered on', 'delivered_on'), ('Leads delivered', 'leads_delivered'), ('Leads rejected', 'leads_rejected')]),
     send('send_lead_lists', 'lead lists', [('List name', 'list_name'), ('Source', 'source'), ('Records', 'records'), ('Cost', 'cost')]),
     send('send_lead_qualification', 'lead qualification', [('Company', 'company'), ('BANT score', 'bant_score'), ('Contact', 'contact'), ('Qualified', 'qualified')]),
     send('send_lead_returns', 'lead returns', [('Lead buyer', 'buyer'), ('Reason', 'reason'), ('Leads returned', 'leads_returned'), ('Credited', 'credited')]),
     send('send_marketing_consent_records', 'marketing consent records', [('Capture source', 'source'), ('Channel', 'channel'), ('Contacts captured', 'contacts'), ('Consent wording version', 'wording_version'), ('Double opt in', 'double_opt_in')]),
     send('send_opt_out_and_suppression', 'opt out and suppression', [('List', 'list_name'), ('Channel', 'channel'), ('Processed on', 'processed_on'), ('Contacts suppressed', 'removed'), ('Processed within (days)', 'processed_within_days')])],
    welcome("For B2B companies tired of bought lists full of wrong contacts. Request a sample of leads matched to your criteria and judge the quality yourself.",
            [("Built to your profile", "Industry, size, location, role and trigger events you choose."), ("Checked contacts", "Emails and roles verified before delivery."), ("Campaigns that warm them up", "Optional outreach so leads arrive with interest, not cold."), ("Delivered into your CRM", "Leads pushed straight into your system, tagged by source.")],
            "Leads that fit your ideal customer, checked before you pay"))

T['sales_enablement'] = build(
    faq(["Do you replace our trainer? No. We support your managers and give them tools.", "Which tools do you use? We work with your CRM and content tools.", "How long does it take? Usually [your typical timeline] for the core playbook.", "How do you charge? [Your fee model]."]),
    [send('send_call_coaching', 'call coaching', [('Rep name', 'rep_name'), ('Score', 'score'), ('Call reference', 'call_reference'), ('Coaching focus', 'coaching_focus')]),
     send('send_call_recording_consent', 'call recording consent for coaching', [('Tool (Gong, Chorus, Teams)', 'tool'), ('Notice', 'notice'), ('Two party consent states handled', 'two_party_states'), ('Reviewed on', 'reviewed_on'), ('Calls recorded per month', 'calls_recorded')]),
     send('send_certification_tests', 'certification tests', [('Rep', 'rep'), ('Assessment', 'assessment'), ('Score', 'score'), ('Passed', 'passed')]),
     send('send_content_approval', 'content approval', [('Asset', 'asset'), ('Expires on', 'expires_on'), ('Claims made', 'claims'), ('Legal approved', 'legal_approved')]),
     send('send_content_usage', 'content usage', [('Asset title', 'asset_title'), ('Last updated', 'last_updated'), ('Shares', 'shares'), ('Deals influenced', 'deals_influenced')]),
     send('send_playbooks', 'playbooks', [('Playbook title', 'playbook_title'), ('Pages', 'pages'), ('Sales stage', 'sales_stage'), ('Published', 'published')]),
     send('send_rep_onboarding', 'rep onboarding', [('Rep name', 'rep_name'), ('Start date', 'start_date'), ('Modules completed', 'modules_completed'), ('Ramp (days)', 'ramp_days')]),
     send('send_third_party_content_licences', 'third party content licences', [('Content (analyst report, case study, video)', 'content'), ('Licensor', 'licensor'), ('Usage', 'usage'), ('Expires on', 'expires_on'), ('Licence fee', 'licence_fee')])],
    welcome("For sales leaders whose new hires take too long to ramp and whose content is hard to find. Get an audit of what your team has and needs.",
            [("A playbook from your best deals", "Talk tracks, questions and objection handling taken from what your top sellers do."), ("Content reps can find", "Case notes, decks and one-pagers organised by stage and buyer."), ("Faster onboarding", "A structured plan so new hires sell sooner."), ("Coaching from real calls", "Call reviews and practice built around your own deals.")],
            "Reps who ramp faster and win more of their deals"))

T['telemarketing'] = build(
    faq(["Is cold calling legal? Yes, when it follows [your local telemarketing and do-not-call rules]. We screen numbers before calling.", "Can we hear the calls? Yes. Recordings are shared [per your recording policy].", "Do you provide the data? We can source data or use yours.", "How do you charge? [Your fee model, for example per hour or per outcome]."]),
    [send('send_call_lists', 'call lists', [('List name', 'list_name'), ('Records', 'records'), ('Numbers dialled', 'dialled'), ('Do-not-call screened', 'tps_screened')]),
     send('send_call_outcomes', 'call outcomes', [('Campaign', 'campaign'), ('Date', 'date'), ('Dials', 'dials'), ('Contacts', 'contacts'), ('Sales', 'sales')]),
     send('send_call_recordings_qa', 'call recordings qa', [('Agent', 'agent'), ('Recordings checked', 'recordings_checked'), ('Number failed', 'failed'), ('Consent obtained', 'consent_obtained')]),
     send('send_call_screening_against_do_not_call', 'call screening against do not call', [('List', 'list_name'), ('Register', 'register'), ('Screened on', 'screened_on'), ('Numbers screened', 'numbers_screened'), ('Numbers removed', 'removed')]),
     send('send_calling_hours_compliance', 'calling hours compliance', [('Campaign', 'campaign'), ('Calls outside (hours)', 'calls_outside_hours'), ('Abandon rate (%)', 'abandon_rate'), ('Compliant', 'compliant')]),
     send('send_do_not_call_requests', 'do not call requests', [('List', 'list_name'), ('Channel', 'channel'), ('Processed on', 'processed_on'), ('Contacts suppressed', 'removed'), ('Processed within (days)', 'processed_within_days')]),
     send('send_script_versions', 'script versions', [('Campaign', 'campaign'), ('Version', 'version'), ('Compliance approved', 'compliance_approved'), ('Script', 'script')]),
     {"key": "send_telemarketing_campaign_contracts", **{k: v for k, v in send('x', 'client campaign agreements', [('Client', 'client'), ('Campaign type', 'campaign_type'), ('Data supplied by', 'data_supplied_by'), ('Pricing', 'pricing'), ('Start date', 'start_date'), ('Contract value', 'contract_value')]).items() if k != 'key'}}],
    welcome("For B2B firms who need decision-makers on the phone. Start with a small pilot so you see call quality before committing.",
            [("Callers who understand B2B", "Callers trained on your offer to hold a real conversation."), ("Scripts as guides, not cages", "Talking points and questions, not robotic reading."), ("Calls recorded and reviewed", "Recordings available so you hear exactly how you are represented."), ("Outcomes logged in your CRM", "Every call result, note and next step recorded.")],
            "Real conversations with the buyers your emails never reach"))

for code, rows in T.items():
    json.dump(rows, open(os.path.join(ROOT, 'in', G + code + '.json'), 'w', encoding='utf-8'), ensure_ascii=False)
    print(code, len(rows))
