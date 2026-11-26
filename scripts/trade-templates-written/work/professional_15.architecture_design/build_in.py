import json, os, hashlib, sys
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '..', '..'))
P = 'professional_15.architecture_design.'
TAIL = "\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}"

def E(m, k, t, s, b): return {"key": k, "body": {"body": b, "subject": s}, "kind": "email", "title": t, "module_key": m}
def S(m, k, t, b): return {"key": k, "body": {"body": b}, "kind": "sms", "title": t, "module_key": m}
def C(m, k, t, r): return {"key": k, "body": {"replies": r}, "kind": "canned", "title": t, "module_key": m}
def SEND(k, what, lines):
    return E('crm', k, 'Send: ' + what, 'Your ' + what + ' details from {company}',
             'Hello {name},\n\nHere are the details of your ' + what + ' with us:\n\n' + '\n'.join(lines) + TAIL)
def FAQ(r): return C('chat', 'trade_faq', 'Answers to common questions', r)
def TW(subj, body): return E('crm', 'trade_welcome', 'Welcome, in your words', subj, body)
def WB(intro, items):
    return 'Hello {name},\n\n' + intro + '\n\nWhat you get with us:\n' + '\n'.join('- ' + i for i in items) + '\n\nReply any time if you have a question.\n\n{company}'

B = [
 E('accounting','invoice_sent','Invoice sent','Invoice {invoice_no} from {company}',"Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}."),
 E('accounting','receipt','Payment receipt','Thank you, payment received',"Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}."),
 E('accounting','reminder_1','Payment reminder (friendly)','Reminder: invoice {invoice_no} is due',"Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this."),
 E('accounting','reminder_2','Payment reminder (overdue)','Invoice {invoice_no} is now overdue',"Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice."),
 E('accounting','reminder_final','Final notice','Final notice: invoice {invoice_no}',"Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection."),
 C('chat','common','Saved replies',["Thanks, I am looking into this now.","Could you send your order number so I can check?","Sorry for the trouble. Here is what we will do: ...","Glad that is sorted. Anything else?"]),
 FAQ(["How are your fees set? Fees are staged by work stage and agreed in writing. Typical projects are [your fee basis].","Do you handle the planning application? Yes, we prepare and submit [your planning services].","Can you recommend builders? We can suggest builders to tender. You choose who to hire.","Do you work on sites near me? We take on projects across [your area]. For sites further away, ask and we will tell you if a visit is practical."]),
 S('chat','auto_reply','Out-of-hours reply',"Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."),
 E('contracts','renewal_due','Renewal coming up','Your agreement renews on {renewal_date}',"Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then."),
 E('crm','birthday','Birthday greeting','Happy birthday from {company}',"Hello {name},\n\nEveryone at {company} wishes you a happy birthday."),
 E('crm','review_ask','Ask for a review','How did we do?',"Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot."),
 '__SEND__',
 E('crm','thank_you','Thank you after Order','Thank you from {company}',"Hello {name},\n\nThank you for your order. We hope everything was as you expected. Reply any time if not."),
 '__TW__',
 E('crm','welcome','Welcome new Client','Welcome to {company}',"Dear {name},\n\nThank you for instructing {company}. Our engagement letter, fees and the team working for you are attached."),
 E('crm','win_back','Win back a lapsed Client','We miss you at {company}',"Hello {name},\n\nIt has been a while since your last order. Here is what is new, and we would love to see you again."),
 S('crm','thank_you_sms','Thank-you text',"Thanks for your order with {company}, {name}. Reply here if you need anything."),
 E('discovery','first_touch','First touch to a lead','A quick idea for {lead_company}',"Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?"),
 E('discovery','follow_up','Lead follow-up','Following up',"Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later."),
 E('marketing','newsletter','Monthly newsletter','News from {company} this month',"Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon."),
 E('marketing','offer','Seasonal offer','{offer_title} at {company}',"Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}."),
 S('marketing','offer_sms','Offer text',"{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
 S('projects','deadline','Deadline reminder',"{company}: we need {document} from you by {date} to meet your deadline."),
 S('projects','pack_message','Drawing issue',"{company}: revision {rev} of {drawing} is issued for {purpose}."),
 E('revenue','quote_follow','Quote follow-up','Any questions about your quote?',"Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need."),
 E('revenue','quote_sent','Quote sent','Your quote from {company}',"Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead."),
 E('scheduler','confirmed','Booking confirmed','Your order is booked for {date}',"Hello {name},\n\nYour order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link."),
 E('scheduler','no_show','Missed booking','We missed you today',"Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?"),
 E('scheduler','recall','Time to book again','Time to book your next {service}',"Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}"),
 E('scheduler','reminder','Appointment reminder email','Reminder: {service} on {date}',"Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}"),
 S('scheduler','reminder_24h','Reminder 24 hours before',"Reminder: your order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."),
 S('scheduler','reminder_2h','Reminder 2 hours before',"See you at {time} today at {company}."),
]
SUBS = [
 E('subscriptions','cancel','Cancellation confirmed','Your plan has been cancelled',"Hello {name},\n\nYour {plan} plan ends on {end_date}. We are sorry to see you go; reply to tell us why if you have a moment."),
 E('subscriptions','failed','Payment failed','We could not take your payment',"Hello {name},\n\nYour payment for {plan} did not go through. Please update your card here: {link}"),
 E('subscriptions','plan_change','Plan changed','Your {company} plan has changed',"Hi {name},\n\nYour plan with {company} is now {plan} at {amount}.\n\nThank you for staying with us."),
 E('subscriptions','renewal','Renewal notice','Your plan renews on {renewal_date}',"Hello {name},\n\nYour {plan} plan renews on {renewal_date} for {amount}. No action needed."),
 E('subscriptions','trial_ending','Trial ending','Your trial ends on {end_date}',"Hi {name},\n\nYour trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep it.\n\nIf you would rather not continue, you can cancel before then."),
]
FEEDBACK = S('projects','pack_message','Feedback round',"{company}: round {round} of {deliverable} is ready. Please send comments by {date}.")
CR = SEND('send_client_change_requests','client change requests',['Requested by: {f:requested_by}','Decision: {f:decision}','Fee impact: {f:fee_impact}','Days impact: {f:days_impact}','Change requested: {f:request}'])

T = {}
T['architectural_services'] = dict(faq=None, send=[
 SEND('send_arb_registrations','arb registrations',['Architect: {f:architect}','Register: {f:register}','Renewal due: {f:renewal_due}','Retention fee paid: {f:fee_paid}','CPD hours logged: {f:cpd_hours}']),
 CR,
 SEND('send_embodied_carbon','embodied and operational carbon targets',['Project: {f:project}','RIBA stage: {f:stage}','Assessment tool: {f:tool}','RIBA 2030 target met: {f:target_met}','Assessed on: {f:assessed_on}','Upfront embodied carbon tonnes CO2e: {f:embodied_carbon_total}']),
 SEND('send_fire_strategy','fire strategy',['Building: {f:building}','Sprinklers: {f:sprinklers}','Approved by: {f:approved_by}','Max occupancy: {f:occupancy}','Escape routes: {f:escape_routes}']),
 SEND('send_professional_appointments','appointments and fee agreements',['Client: {f:client}','Form of appointment: {f:form}','RIBA stages appointed: {f:stages_appointed}','Novation to contractor: {f:novation}','Collateral warranties requested: {f:collateral_warranties}','Signed on: {f:signed_on}','Fee: {f:fee}']),
 SEND('send_professional_indemnity','professional indemnity',['Policy type: {f:policy}','Insurer: {f:insurer}','Shared with client: {f:shared_with_client}','Expires on: {f:expires_on}','Cover limit: {f:cover}'])],
 tw=TW('A building that fits your site, your budget and the planning rules', WB('For homeowners and small developers planning an extension, renovation or new build. The first consultation helps you test the idea before you spend on drawings.', ['Brief tested against the budget early: We discuss build cost ranges with you before design is fixed.','Planning considered from the first sketch: We check local planning policy and nearby approvals for your site.','Drawings builders can price: Clear technical drawings so quotes are like-for-like.','One point of contact: The same architect follows your project from sketch to site.'])))
T['interior_architecture'] = dict(faq=FAQ(["Do you manage the fit-out? We can [your fit-out services]. Tell us what you need.","Can you work in occupied spaces? Yes, we can phase work. We plan this with you.","How are fees set? By stage or by area, agreed in writing.","Do you take projects in my building or town? We work on homes and workplaces across [your area]. Further out, we can start from drawings and photos."]), send=[
 CR,
 SEND('send_design_appointments','design appointments and fee agreements',['Client: {f:client}','Scope: {f:scope}','Fee basis: {f:fee_basis}','FF and E procurement mark up applies: {f:procurement_mark_up}','Signed on: {f:signed_on}','Fee: {f:fee}']),
 SEND('send_material_declarations','material voc and epd declarations',['Material or product: {f:material}','Declaration held: {f:declaration}','Recycled content stated: {f:recycled_content}','Counts toward WELL or BREEAM: {f:well_or_breeam}','Received on: {f:received_on}','Area specified sqm: {f:area_specified}']),
 SEND('send_site_visit_bookings','client walkthroughs',['Client: {f:client}','Booked for: {f:booked_for}','Purpose: {f:purpose}','Location: {f:location}','Attendees: {f:attendees}'])],
 tw=TW('A space that works the way you use it', WB('For businesses and homeowners refitting an office, shop, restaurant or home. We plan layout, lighting and finishes, and coordinate the fit-out.', ['Layout built around how you work: We study flow, storage and use before drawing walls.','Lighting and services coordinated: Power, data, lighting and ventilation planned with the layout.','Finishes that last: Materials chosen for wear, cleaning and budget.','Contractor drawings: Clear packages so fit-out quotes are comparable.'])))
T['landscape_architecture'] = dict(faq=FAQ(["Do you build the landscape too? We design and can [your build or contractor arrangements].","How long until it matures? It depends on planting. We explain what to expect year by year.","Do you handle planning conditions? Yes, for [your project types].","What about upkeep? We can provide a maintenance plan with the design."]), send=[
 SEND('send_biodiversity_net_gain','biodiversity net gain assessments',['Scheme: {f:scheme}','Metric used: {f:metric}','Baseline habitat units: {f:baseline_units}','Post development habitat units: {f:post_development_units}','Ten percent gain met: {f:gain_target_met}','Assessed on: {f:assessed_on}']),
 SEND('send_landscape_appointments','landscape appointments and fees',['Client: {f:client}','Form: {f:form}','Work stages: {f:stages}','Site supervision included: {f:site_supervision}','Signed on: {f:signed_on}','Fee: {f:fee}']),
 SEND('send_plant_passports','plant passports and nursery stock trace',['Species: {f:species}','Nursery: {f:nursery}','Plant passport reference: {f:passport_ref}','High risk host (Xylella, oak processionary): {f:pest_risk}','Delivered on: {f:delivered_on}','Plants: {f:plants}'])],
 tw=TW('Outdoor space that people use and that still looks good for years', WB('For homeowners, developers and public clients planning gardens, courtyards or open spaces. We visit the site, then propose a design and planting plan.', ['Designed for your soil and light: Planting chosen after we assess site conditions.','Drainage and levels planned: Paving, slopes and water managed from the start.','Spaces people use: Seating, shade and routes planned around real use.','Planning conditions covered: Landscape plans and specs prepared for [your planning requirements].'])))
T['urban_planning'] = dict(faq=FAQ(["Can you guarantee planning permission? No one can. We give you an honest view of the likely outcome.","Which areas do you work in? We work across [your area].","How long does an application take? It depends on the authority and scheme size. We set out expected timings.","How are fees charged? By stage, agreed in writing."]), send=[
 SEND('send_consultation_data','consultation responses data and consent',['Consultation: {f:consultation}','Channel: {f:channel}','Consent to future contact: {f:contact_consent}','Published anonymised: {f:published_anonymised}','Retain until: {f:retention_until}','Responses: {f:responses}']),
 SEND('send_environmental_impact','environmental impact',['Topic: {f:topic}','Significance: {f:significance}','Receptors affected: {f:receptors}','Mitigation: {f:mitigation}']),
 SEND('send_planner_memberships','chartered planner memberships',['Planner: {f:planner}','Body: {f:body}','Renewal due: {f:renewal_due}','Chartered: {f:chartered}','CPD hours logged: {f:cpd_hours}']),
 SEND('send_planning_appointments','planning consultancy appointments',['Client: {f:client}','Service: {f:service}','Fee basis: {f:fee_basis}','Signed on: {f:signed_on}','Fee: {f:fee}']),
 SEND('send_planning_obligations','planning obligations',['Obligation: {f:obligation}','Trigger: {f:trigger}','Paid: {f:paid}','Contribution: {f:contribution}']),
 SEND('send_policy_compliance','policy compliance',['Policy: {f:policy}','Compliant: {f:compliant}','Weight score: {f:weight}','Deviation: {f:deviation}']),
 SEND('send_public_objections','public objections',['Objector: {f:objector}','Scheme: {f:scheme}','Received on: {f:received}','Ground: {f:ground}','Responded: {f:responded}','Signatories: {f:signatories}']),
 SEND('send_stakeholder_consultation','stakeholder consultation',['Event: {f:event}','Date: {f:date}','Attendees: {f:attendees}','Feedback summary: {f:feedback_summary}'])],
 tw=TW('Know what your site can get planning for, before you commit', WB('For landowners, developers and public bodies weighing up a site or scheme. We appraise the site, plan the scheme and handle the application.', ['Site appraisal: Policy, constraints and planning history set out for your site.','Scheme that fits policy: Masterplans shaped around local plans and context.','Application managed: We prepare and submit the application and handle officer questions.','Community engagement: Consultation planned so concerns are heard early.'])))
T['industrial_design'] = dict(faq=FAQ(["Will you sign an NDA? Yes, before any detailed discussion.","Who owns the design? Ownership is set in the contract, normally [your IP terms].","Do you find manufacturers? We can introduce [your supplier network] if needed.","What does a project cost? It depends on complexity. We price each stage separately."]), send=[
 SEND('send_confidentiality_agreements','confidentiality agreements',['Counterparty: {f:counterparty}','Scope: {f:scope}','Data returned at end: {f:data_returned}','Signed on: {f:signed_on}','Term in months: {f:term_months}']),
 SEND('send_design_agreements','design agreements and ip assignment',['Client: {f:client}','IP terms: {f:ip_terms}','Moral rights waived: {f:moral_rights_waived}','Signed on: {f:signed_on}','Fee: {f:fee}']),
 SEND('send_design_registrations','design registrations',['Design: {f:design}','Registered: {f:registered}','Filed on: {f:filed_on}','Territories: {f:territories}']),
 SEND('send_machine_competence','model shop machine competence',['Person: {f:person}','Machine: {f:machine}','Signed off by: {f:signed_off_by}','Signed off on: {f:signed_off_on}','Supervised hours: {f:supervised_hours}']),
 SEND('send_resin_waste_disposal','resin, foam and solvent waste disposal',['Waste: {f:waste}','Licensed carrier: {f:carrier}','Consignment note reference: {f:consignment_note}','Collected on: {f:collected_on}','Quantity kg: {f:kg}'])],
 tw=TW('A product that looks right and can actually be made', WB('For manufacturers and founders taking a physical product to market. We take you from concept to CAD files your toolmaker can quote.', ['Design for manufacture from the start: We consider tooling, materials and assembly while shaping the form.','Prototypes you can hold: Models and test parts to check size, feel and function.','Production-ready CAD: Files and drawings your supplier can quote and tool from.','Confidential by default: We sign an NDA before you share your idea.'])))
T['product_design'] = dict(faq=FAQ(["Is it confidential? Yes, we sign an NDA on request.","Do you do engineering? We do [your engineering scope], or work with your engineers.","Can I stop after one stage? Yes. Each stage is priced and agreed separately.","Who owns the work? Set in the contract, normally [your IP terms]."]), send=[
 SEND('send_design_services_agreements','design services and ip agreements',['Client: {f:client}','Phase: {f:phase}','IP assigned to client on payment: {f:ip_assignment}','Signed on: {f:signed_on}','Fee: {f:fee}']),
 SEND('send_user_trial_consent','user trial participant consent',['Participant: {f:participant}','Consent for: {f:consent_for}','Under 18 with guardian consent: {f:minor}','Consented on: {f:consented_on}','Sessions: {f:sessions}'])],
 tw=TW('Find out if people want your product before you build it', WB('For founders and companies with a product idea that needs shaping. We research, prototype and test with real users, then refine the design.', ['Real users early: We test rough prototypes with target users before detail design.','Clear decisions: Each stage ends with findings and a recommendation.','Prototypes to show investors: Working or looks-like models you can demo.','Hand-off to engineering: Specs and files ready for your engineers or manufacturer.'])))
T['graphic_design'] = dict(faq=FAQ(["How much does a logo cost? Prices depend on scope. Our packages start from [your price].","How long does it take? Most projects take [your typical timeline].","Do I own the final files? Yes, once paid, under [your licence terms].","Can you also print? We can arrange printing through [your print partners]."]), pack=FEEDBACK, subs=True, send=[
 SEND('send_artwork_proofs','artwork proofs',['Artwork: {f:artwork}','Approved: {f:approved}','Sent on: {f:sent_on}','Proof round: {f:proof_round}','Changes: {f:changes}']),
 SEND('send_asset_library','asset library',['Asset name: {f:asset_name}','Format: {f:format}','Licence expiry: {f:licence_expiry}','Versions: {f:versions}']),
 SEND('send_brand_guideline_checks','brand guideline checks',['Artwork: {f:artwork}','Passed: {f:passed}','Checked on: {f:checked_on}','Issues: {f:issues}']),
 SEND('send_design_agreements','design agreements and copyright transfer',['Client: {f:client}','Usage rights: {f:usage}','Revision rounds included: {f:revisions_included}','Signed on: {f:signed_on}','Fee: {f:fee}']),
 SEND('send_design_briefs','design briefs',['Project: {f:project}','Brand guidelines provided: {f:brand_guidelines_provided}','Deadline: {f:deadline}','Deliverables: {f:deliverables}','Budget: {f:budget}']),
 SEND('send_fsc_claims','fsc paper chain of custody claims',['Print job: {f:job}','Printer: {f:printer}','Claim: {f:claim}','Printer certificate code: {f:certificate_code}','Logo use approved: {f:logo_approved}','Sheets: {f:sheets}']),
 SEND('send_model_releases','model and property releases',['Person or property: {f:subject}','Release: {f:release_type}','Usage allowed: {f:usage}','Signed on: {f:signed_on}','Expires on: {f:expires_on}','Images covered: {f:images}']),
 SEND('send_print_specs','print specs',['Item: {f:item}','Size: {f:size}','Finish: {f:finish}','Stock gsm: {f:stock_gsm}','Quantity: {f:quantity}']),
 SEND('send_revision_rounds','revision rounds',['Requested by: {f:requested_by}','Decision: {f:decision}','Fee impact: {f:fee_impact}','Days impact: {f:days_impact}','Change requested: {f:request}'])],
 tw=TW('A brand that looks as good as the work you do', WB('For small businesses that need a logo, brand look or print materials that customers remember. Fixed quote up front and rounds of changes agreed before we start.', ['A look that is yours: Designs built around your trade and your customers, not a template.','Files for every use: Print, web and social versions in the right formats.','Changes agreed up front: A set number of revision rounds, written into the quote.','Brand guide: A simple sheet with colours, fonts and logo rules for anyone who uses it.'])))
T['ux_ui_design'] = dict(faq=FAQ(["Do you build the product too? We design. We can work with [your development partners] or your team.","How long does a project take? It depends on scope. We set a timeline in the proposal.","Can you work with our existing brand? Yes. We extend your brand into the interface.","Do you test with real users? Yes, with users you recruit or [your recruitment method]."]), pack=FEEDBACK, subs=True, send=[
 SEND('send_design_handoff','design handoff',['Feature: {f:feature}','Specs done: {f:specs_done}','Dev ticket: {f:dev_ticket}','Screens: {f:screens}']),
 SEND('send_design_system_components','design system components',['Component: {f:component}','Documented: {f:documented}','Status: {f:status}','Variants: {f:variants}']),
 SEND('send_research_consent','research consent',['Participant: {f:participant}','Recording allowed: {f:recorded}','Consented on: {f:consent_on}','Incentive paid: {f:incentive}']),
 SEND('send_research_data_retention','research recording retention',['Study: {f:study}','Data held: {f:data}','Stored in: {f:stored_in}','Delete by: {f:delete_by}','Deleted: {f:deleted}','Files: {f:files}']),
 SEND('send_research_sessions','research session bookings',['Participant: {f:participant}','Session on: {f:session_on}','Method: {f:method}','Remote: {f:remote}','Incentive paid: {f:incentive}']),
 SEND('send_sprint_retainers','design sprint and retainer agreements',['Client: {f:client}','Model: {f:model}','Designer days each month: {f:days_per_month}','Signed on: {f:signed_on}','Fee: {f:fee}']),
 SEND('send_usability_findings','usability findings',['Finding: {f:finding}','Severity: {f:severity}','Fixed: {f:fixed}','Users affected: {f:users_affected}']),
 SEND('send_user_research','user research',['Method: {f:method}','Date: {f:date}','Participants: {f:participants}','Insights: {f:insights}']),
 SEND('send_wireframes','wireframes',['Screen name: {f:screen_name}','Fidelity: {f:fidelity}','Approved: {f:approved}','Iterations: {f:iterations}'])],
 tw=TW('An app your users understand without a manual', WB('For product teams and founders whose app or site loses users at sign-up or checkout. We research, redesign and test the screens that matter most.', ['Find where users get stuck: Usability sessions and analytics review on your key flows.','Clear flows and wireframes: Agreed before visual design, so changes are cheap.','Design system: Reusable components so developers build faster and consistently.','Handover developers like: Specs and files in [your design tools] with states and spacing.'])))
T['packaging_design'] = dict(faq=FAQ(["Do you check legal label content? We lay it out. The legal content and claims stay your responsibility, or your [regulatory adviser's].","Can you work with my printer? Yes. Send us their specs.","How many design routes do I see? We include [your number of routes] in the quote.","How long does it take? Typically [your timeline], depending on range size."]), pack=FEEDBACK, subs=True, send=[
 SEND('send_brand_owner_agreements','brand owner agreements and approval slas',['Brand owner: {f:brand_owner}','Scope: {f:scope}','Artwork approval days: {f:approval_days}','Signed on: {f:signed_on}','Fee: {f:fee}']),
 SEND('send_epr_packaging_data','epr packaging data returns',['SKU: {f:sku}','Material: {f:material}','RAM recyclability rating: {f:recyclability_rating}','Units placed on market: {f:units_placed}','Packaging kg: {f:packaging_kg}','Reporting period: {f:period}'])],
 tw=TW('Packaging that gets picked up and put in the basket', WB('For product brands launching or refreshing a range. We design the pack, the graphics and the print-ready files your printer needs.', ['Standing out in your category: We review the shelf you compete on before designing.','Structure that fits and ships: Dielines and formats checked for product, cost and transport.',"Label content in the right place: Space planned for [your required label information]; you confirm the content.","Print-ready files: Artwork set up to your printer's specs to avoid proof errors."])))
T['fashion_design'] = dict(fashion=True, faq=FAQ(["Do you also manufacture? We design and spec. We can introduce [your production partners] if you need one.","How long does a collection take? It depends on the number of styles. We set a timeline in the quote.","Who owns the designs? Ownership terms are set in our agreement, normally [your terms].","Can you work from my sketches? Yes. We can turn rough sketches into production files."]), send=[
 SEND('send_fibre_traceability','fibre and fabric traceability',['Style number: {f:style}','Fibre claim: {f:fibre}','Certificate: {f:certificate}','Transaction certificate number: {f:transaction_certificate}','Fibre origin country: {f:origin_country}','Metres covered: {f:metres}']),
 SEND('send_fit_model_releases','fit model consent and image releases',['Model: {f:model}','Use: {f:use}','Agency: {f:agency}','Signed on: {f:signed_on}','Images released: {f:images}']),
 SEND('send_manufacturer_agreements','manufacturer and licensing agreements',['Factory or licensee: {f:party}','Agreement: {f:agreement}','Code of conduct signed: {f:code_of_conduct_signed}','Expires on: {f:expires_on}','Minimum order units: {f:minimum_order_units}']),
 SEND('send_rsl_wastewater_tests','rsl and wastewater tests',['Mill or dyehouse: {f:mill}','Test: {f:test}','Test lab: {f:lab}','Passed: {f:passed}','Tested on: {f:tested_on}','Failing parameters: {f:failures}'])],
 tw=TW('Your collection designed and ready for the factory', WB('For new labels and growing brands that need sketches, samples and tech packs a manufacturer can work from. Tell us your idea and get a quote by stage.', ['Sketches that match your brand: Flats and illustrations built around your customer and price point.','Tech packs factories can follow: Measurements, materials, trims and construction notes in one file.','Fewer sample rounds: Clear specs cut down on back-and-forth with your maker.','Range planning: We help balance styles, colours and sizes across the collection.'])))

def sale(r):
    r = json.loads(json.dumps(r))
    def f(s): return s.replace('your order', 'your sale').replace('your last order', 'your last sale').replace('Thank you after Order', 'Thank you after Sale').replace('lapsed Client', 'lapsed Customer').replace('new Client', 'new Customer').replace('order number', 'sale number').replace('Your order', 'Your sale')
    if r['key'] in ('common', 'thank_you', 'welcome', 'win_back', 'thank_you_sms', 'confirmed', 'reminder_24h'):
        r['title'] = f(r['title'])
        for k, v in r['body'].items(): r['body'][k] = [f(x) for x in v] if isinstance(v, list) else f(v)
    return r

def build(t):
    d = T[t]; out = []
    for r in B:
        if r == '__SEND__': out += d['send']; continue
        if r == '__TW__': out.append(d['tw']); continue
        if r['key'] == 'trade_faq' and d.get('faq'): r = d['faq']
        if d.get('fashion'):
            r = sale(r)
            if r['key'] == 'follow_up':
                out.append(r)
                out += [E('ecommerce','abandoned','Left in basket','You left something in your basket',"Hello {name},\n\nYour basket is saved. Complete your sale here: {basket_link}"),
                        E('ecommerce','order_confirm','Online Sale confirmed','Your sale {order_no} is confirmed',"Hello {name},\n\nThank you for your sale. We will tell you when it ships."),
                        E('ecommerce','shipped','Sale shipped','Your sale is on the way',"Hello {name},\n\nYour sale {order_no} has shipped. Track it here: {tracking_link}")]
                continue
            if r['key'] == 'offer_sms':
                out.append(r); out.append(S('marketing','pack_message','New collection',"{company}: the new {season} collection is in store and online now.")); continue
            if r['key'] == 'pack_message': continue
        if r['key'] == 'pack_message' and d.get('pack'): r = d['pack']
        out.append(r)
    if d.get('subs'): out += SUBS
    return out

def jb(v):
    if isinstance(v, dict):
        ks = sorted(v, key=lambda k: (len(k.encode()), k.encode()))
        return '{' + ', '.join(json.dumps(k, ensure_ascii=False) + ': ' + jb(v[k]) for k in ks) + '}'
    if isinstance(v, list): return '[' + ', '.join(jb(x) for x in v) + ']'
    return json.dumps(v, ensure_ascii=False)

if __name__ == '__main__':
    for t in T:
        rows = build(t)
        txt = jb(rows)
        open(os.path.join(ROOT, 'in', P + t + '.json'), 'w', encoding='utf-8').write(txt)
        print(t, len(rows), hashlib.md5(txt.encode()).hexdigest())
