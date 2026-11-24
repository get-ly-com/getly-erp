import json, os
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
G = 'professional_15.engineering_technical_consulting.'

def E(m, k, t, s, b): return {"key": k, "body": {"body": b, "subject": s}, "kind": "email", "title": t, "module_key": m}
def S(m, k, t, b): return {"key": k, "body": {"body": b}, "kind": "sms", "title": t, "module_key": m}
def C(m, k, t, r): return {"key": k, "body": {"replies": r}, "kind": "canned", "title": t, "module_key": m}
def SEND(k, label, fields):
    lines = "\n".join(f"{a}: {{f:{b}}}" for a, b in fields)
    return E("crm", k, "Send: " + label, f"Your {label} details from {{company}}",
             f"Hello {{name}},\n\nHere are the details of your {label} with us:\n\n{lines}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{{company}}")
def FAQ(r): return C("chat", "trade_faq", "Answers to common questions", r)
def WEL(s, b): return E("crm", "trade_welcome", "Welcome, in your words", s, b)

SHARED = [
 E("accounting","invoice_sent","Invoice sent","Invoice {invoice_no} from {company}","Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}."),
 E("accounting","receipt","Payment receipt","Thank you, payment received","Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}."),
 E("accounting","reminder_1","Payment reminder (friendly)","Reminder: invoice {invoice_no} is due","Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this."),
 E("accounting","reminder_2","Payment reminder (overdue)","Invoice {invoice_no} is now overdue","Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice."),
 E("accounting","reminder_final","Final notice","Final notice: invoice {invoice_no}","Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection."),
 C("chat","common","Saved replies",["Thanks, I am looking into this now.","Could you send your order number so I can check?","Sorry for the trouble. Here is what we will do: ...","Glad that is sorted. Anything else?"]),
 S("chat","auto_reply","Out-of-hours reply","Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."),
 E("contracts","renewal_due","Renewal coming up","Your agreement renews on {renewal_date}","Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then."),
 E("crm","birthday","Birthday greeting","Happy birthday from {company}","Hello {name},\n\nEveryone at {company} wishes you a happy birthday."),
 E("crm","review_ask","Ask for a review","How did we do?","Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot."),
 E("crm","thank_you","Thank you after Order","Thank you from {company}","Hello {name},\n\nThank you for your order. We hope everything was as you expected. Reply any time if not."),
 E("crm","welcome","Welcome new Client","Welcome to {company}","Dear {name},\n\nThank you for instructing {company}. Our engagement letter, fees and the team working for you are attached."),
 E("crm","win_back","Win back a lapsed Client","We miss you at {company}","Hello {name},\n\nIt has been a while since your last order. Here is what is new, and we would love to see you again."),
 S("crm","thank_you_sms","Thank-you text","Thanks for your order with {company}, {name}. Reply here if you need anything."),
 E("discovery","first_touch","First touch to a lead","A quick idea for {lead_company}","Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?"),
 E("discovery","follow_up","Lead follow-up","Following up","Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later."),
 E("marketing","newsletter","Monthly newsletter","News from {company} this month","Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon."),
 E("marketing","offer","Seasonal offer","{offer_title} at {company}","Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}."),
 S("marketing","offer_sms","Offer text","{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."),
 S("projects","deadline","Deadline reminder","{company}: we need {document} from you by {date} to meet your deadline."),
 S("projects","pack_message","Drawing issue","{company}: revision {rev} of {drawing} is issued for {purpose}."),
 E("revenue","quote_follow","Quote follow-up","Any questions about your quote?","Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need."),
 E("revenue","quote_sent","Quote sent","Your quote from {company}","Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead."),
 E("scheduler","confirmed","Booking confirmed","Your order is booked for {date}","Hello {name},\n\nYour order is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link."),
 E("scheduler","no_show","Missed booking","We missed you today","Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?"),
 E("scheduler","recall","Time to book again","Time to book your next {service}","Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}"),
 E("scheduler","reminder","Appointment reminder email","Reminder: {service} on {date}","Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}"),
 S("scheduler","reminder_24h","Reminder 24 hours before","Reminder: your order with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."),
 S("scheduler","reminder_2h","Reminder 2 hours before","See you at {time} today at {company}."),
]

W = "Hello {name},\n\n%s\n\nWhat you get with us:\n%s\n\nReply any time if you have a question.\n\n{company}"
def welcome(s, intro, items): return WEL(s, W % (intro, "\n".join("- " + i for i in items)))

SPEC = {
 'technical_engineering': [
  FAQ(["Which disciplines do you cover? [Your disciplines].","Do you sign off designs? Designs are checked and signed by [your qualified engineers].","How fast can you start? It depends on current work. We confirm in the proposal.","What does it cost? Fixed or time-based, agreed in writing."]),
  SEND("send_cdm_designer_duties","cdm designer duties",[("Residual hazard","hazard"),("Information passed on","info_passed"),("Design stage","stage"),("Risk score","risk_score")]),
  SEND("send_chartered_registrations","chartered registrations",[("Engineer","engineer"),("Body","body"),("Renewal due","renewal_due"),("Chartered","chartered"),("CPD hours logged","cpd_hours")]),
  SEND("send_design_checks","design checks",[("Calculation reference","calc_ref"),("Checker","checker"),("Check category","category"),("Accepted","accepted"),("Comments raised","comments")]),
  SEND("send_engineering_appointments","appointments and fee agreements",[("Client","client"),("Form","form"),("PI level required","pi_level"),("Novation to contractor","novation"),("Signed on","signed_on"),("Fee","fee")]),
  SEND("send_professional_indemnity","professional indemnity",[("Policy type","policy"),("Insurer","insurer"),("Shared with client","shared_with_client"),("Expires on","expires_on"),("Cover limit","cover")]),
  SEND("send_site_cards_and_cpd","engineer site cards and cpd",[("Engineer","engineer"),("Card or course","card"),("Expires on","expires_on"),("Card checked","card_checked"),("Hours","hours")]),
  welcome("Engineering answers you can build from","For project managers and plant owners who need design, calculations or a second opinion on an engineering problem. Send the brief and get a proposal.",["Design and calculations: Engineering design by [your disciplines] with checked calculations.","Problem solving: Failure investigation and fixes for recurring issues.","Drawings and specs: Packages ready for contractors to price and build.","Site support: Engineers on site during installation and commissioning."]),
 ],
 'surveying': [
  FAQ(["How long until I get drawings? Usually [your turnaround] after the visit.","Do you settle boundary disputes? We measure and report. Legal disputes need a solicitor.","What area do you cover? [Your area].","What does a survey cost? It depends on size and detail. We quote after you send the address."]),
  SEND("send_access_and_drone_permissions","landowner access and drone permissions",[("Site","site"),("Landowner","landowner"),("Permission","permission"),("CAA operator ID","flyer_id"),("Granted on","granted_on"),("Days permitted","days_permitted")]),
  SEND("send_field_competence","field tickets and drone pilot certs",[("Surveyor","surveyor"),("Ticket","ticket"),("Expires on","expires_on"),("Card seen","card_seen"),("Hours","hours")]),
  SEND("send_survey_deliverables","survey deliverables",[("Deliverable","deliverable"),("Format","format"),("Issued on","issued_on"),("Files","files")]),
  SEND("send_survey_instructions","survey instructions and terms",[("Client","client"),("Survey","survey_type"),("Specification","specification"),("Signed on","signed_on"),("Fee","fee")]),
  SEND("send_surveyor_licences","surveyor licences",[("Surveyor","surveyor"),("Licence","licence"),("Expires on","expires"),("PI insured","insured"),("CPD hours logged","cpd_hours")]),
  welcome("Accurate drawings of your land or building, ready for design","For architects, developers and owners who need exact levels, boundaries or floor plans. Send the address and we quote and book a survey date.",["Measured on site: Levels, features and buildings captured with [your equipment].","Drawings in your format: Delivered in [your formats] for your designer.","Clear survey date: Booked when you confirm, with turnaround stated.","Questions answered: We explain what the survey shows and its tolerances."]),
 ],
 'geology': [
  FAQ(["How soon can you start? It depends on access and permits. We give a date in the quote.","Do you need site access? Yes, for fieldwork. We plan it with the owner.","What does it cost? It depends on site size and methods. We quote after scoping.","Do you work with our engineers? Yes, we can agree scope with them directly."]),
  SEND("send_assay_qaqc","assay qaqc",[("Batch","batch"),("Failed","failed"),("Blanks","blanks"),("Standards","standards"),("Duplicates","duplicates")]),
  SEND("send_drill_fluids_disposal","drill cuttings and fluids disposal",[("Site","site"),("Waste","waste"),("Carrier","carrier"),("Transfer note","transfer_note"),("Collected on","collected_on"),("Tonnes","tonnes")]),
  SEND("send_drilling_subcontracts","drilling and lab subcontracts",[("Subcontractor","subcontractor"),("Scope","scope"),("Rates agreed","rates_agreed"),("Signed on","signed_on"),("Value","value")]),
  SEND("send_exploration_permits","exploration permits",[("Permit","permit"),("Authority","authority"),("Expires on","expires"),("Landholder access agreed","land_access"),("Area hectares","area_ha")]),
  SEND("send_field_geologist_competence","field geologist competence",[("Geologist","geologist"),("Course","course"),("Expires on","expires_on"),("Passed","passed"),("Hours","hours")]),
  SEND("send_geologist_registrations","professional registrations",[("Geologist","geologist"),("Body","body"),("Renewal due","renewal_due"),("Competent person status","competent_person"),("CPD hours logged","cpd_hours")]),
  SEND("send_sample_chain_of_custody","sample chain of custody",[("Sample ID","sample_id"),("Lab","lab"),("Dispatched on","dispatched_on"),("Samples","samples")]),
  welcome("Know what is under your site before you design the foundations","For developers, engineers and landowners planning to build, dig or extract. We investigate the ground and report in plain terms your designers can use.",["Desk study first: Geological maps, records and history reviewed before fieldwork.","Targeted fieldwork: Boreholes, trial pits or sampling placed where they answer your questions.","Clear logs and report: Findings and their design implications set out clearly.","Advice for next steps: What further testing, if any, your designers need."]),
 ],
 'geophysics': [
  FAQ(["Can you find everything underground? No method finds everything. We explain detection limits for your site.","How long does a survey take? Often [your typical duration], depending on area.","Do you work on live sites? Yes, planned around your works and safety rules.","What does it cost? Priced by area and method after scoping."]),
  SEND("send_survey_contracts","survey contracts and client slas",[("Client","client"),("Method","method"),("Standby rate agreed","standby_rate"),("Deliverable turnaround days","deliverable_days"),("Signed on","signed_on"),("Value","value")]),
  SEND("send_survey_permits","survey permits",[("Survey","survey"),("Permit","permit"),("Expires on","expires"),("Granted","granted"),("Permit fee","fee")]),
  SEND("send_wildlife_clearance","environmental and wildlife clearance",[("Survey","survey"),("Measure","measure"),("Shutdown or delay triggered","shutdown"),("Logged on","logged_on"),("Watch hours","watch_hours")]),
  welcome("See below the surface before you dig","For contractors, engineers and site owners who need to locate services, voids or ground layers without intrusive works. We survey and map what is there.",["Non-intrusive: No digging needed to map buried features.","Method matched to the question: We choose [your methods] based on depth and target.","Maps your team can use: Results delivered as drawings and data in [your formats].","Limits stated honestly: We tell you what a method can and cannot detect."]),
 ],
 'inspection': [
  FAQ(["Which equipment do you inspect? [Your equipment types].","How quickly can you come? Usually [your lead time]; tell us if urgent.","Do you also repair? We inspect. Repairs can be quoted separately or done by your contractor.","What does it cost? Priced per item or per visit, agreed first."]),
  SEND("send_inspector_qualifications","inspector qualifications",[("Inspector","inspector"),("Method","method"),("Level","level"),("Expires on","expires_on"),("Experience hours","hours")]),
  SEND("send_radiography_source_custody","radiography source custody",[("Source serial","source"),("Isotope","isotope"),("Signed out to radiographer","signed_out_to"),("Site","site"),("Signed out on","out_on"),("Returned on","returned_on"),("Exposures made","exposures")]),
  welcome("Inspections on time, equipment in use, insurers satisfied","For maintenance and facilities managers with equipment and plant that must be inspected. We schedule, inspect and report, and remind you before the next one is due.",["Schedule kept for you: We track due dates and book visits ahead.","Defects reported same day: Dangerous defects are flagged before we leave site.","Clear reports: Each item listed with condition, defects and next due date.","Inspectors with [your qualifications]: Competent inspectors for your equipment types."]),
 ],
 'certification': [
  FAQ(["Which standards do you certify? [Your standards and accreditation].","Can you also help us prepare? Certification bodies must stay independent, so we do not consult. We can explain the audit process.","How long does it take? It depends on your readiness. We give a timetable in the quote.","What if we fail an audit? Findings must be closed before certification. We explain what is needed."]),
  SEND("send_accreditation_status","accreditation status",[("Accreditation body","body"),("Standard accredited","standard"),("Expires on","expires"),("Witness audit done","witness_done"),("Clients certified","clients_certified")]),
  SEND("send_certificate_suspensions","certificate suspensions",[("Certificate","certificate"),("Reason","reason"),("Withdrawn","withdrawn"),("Days suspended","suspended_days")]),
  SEND("send_certificates_issued","certificates issued",[("Certificate number","certificate_number"),("Expiry date","expiry_date"),("Sites covered","sites_covered"),("Scope","scope")]),
  SEND("send_certification_agreements","certification agreements",[("Client","client"),("Standard","standard"),("Certification cycle years","cycle_years"),("Transferred from another body","transfer_in"),("Signed on","signed_on"),("Three year cycle fee","cycle_fee")]),
  SEND("send_client_confidential_info","client confidential information handling",[("Client","client"),("Information","information"),("Returned or destroyed","returned_or_destroyed"),("Retain until","retention_until"),("Records held","records")]),
  SEND("send_nonconformities","nonconformities",[("Clause","clause"),("Grade","grade"),("Closed","closed"),("Closure date","closure_date"),("Count","count")]),
  welcome("Get certified and bid for contracts that require it","For companies whose customers or tenders now require certification. Tell us your sites and scope and we quote the audit days and fee.",["Clear quote of audit days: Days and fee based on your size and scope, shown up front.","Audit dates planned with you: Stage audits scheduled around your busy periods.","Findings explained clearly: Nonconformities set out with what evidence closes them.","Surveillance planned ahead: Ongoing audit dates agreed for the full cycle."]),
 ],
 'quality_assurance': [
  FAQ(["Do you write our quality manual? We can, but we focus on a system people use.","Can you prepare us for certification? Yes, for [your standards].","What does quality support cost? [Your fee basis: per audit day or fixed project fee], agreed in writing before we visit.","Do you work on-site? Yes, across [your area]."]),
  SEND("send_batch_trace_quarantine","batch trace and quarantine",[("Batch or lot","batch"),("Supplier lot","supplier_lot"),("Reason","reason"),("Quarantined on","quarantined_on"),("Released or scrapped","released"),("Units quarantined","units")]),
  SEND("send_iso_certificates","iso certificates",[("Standard","standard"),("Certification body","certifier"),("Expires on","expires"),("Next surveillance","surveillance_due"),("Open nonconformities","nonconformities")]),
  SEND("send_supplier_quality_agreements","supplier quality agreements",[("Supplier","supplier"),("Requirements","requirements"),("PPM target","ppm_target"),("Signed on","signed_on"),("Expires on","expires_on"),("Part numbers covered","parts_covered")]),
  welcome("Fewer rejects, fewer customer complaints","For manufacturers and suppliers facing customer complaints, rejects or audits. We set up quality checks that catch problems before they ship.",["Root causes found: Defects traced back to the process step that causes them.","Checks on the line: Simple in-process checks operators can follow.","Supplier quality: Incoming checks and supplier audits for key parts.","Audit readiness: System documents kept practical and current."]),
 ],
 'technical_documentation': [
  FAQ(["Do you need access to the product? Ideally yes, or detailed CAD and engineer time.","Can you translate? We can arrange [your translation services].","Who checks technical accuracy? Your engineers approve each draft.","What formats do you deliver? [Your formats]."]),
  SEND("send_manual_chapters","manual chapters",[("Manual","manual"),("Chapter","chapter"),("Reviewed","reviewed"),("Word count","word_count"),("Illustrations","illustrations")]),
  SEND("send_style_guide_checks","style guide checks",[("Document","document"),("Passed","passed"),("Checked on","checked_on"),("Issues","issues")]),
  SEND("send_translation_jobs","translation jobs",[("Document","document"),("Target language","target_language"),("Translator","translator"),("Delivered on","delivered_on"),("Words","words")]),
  SEND("send_translator_ndas","translator ndas and data handling",[("Translator or agency","translator"),("NDA signed","nda_signed"),("CAT tool or portal","tool"),("Machine translation allowed by client","machine_translation_allowed"),("Signed on","signed_on"),("Documents shared","documents")]),
  welcome("Manuals your customers and technicians actually follow","For manufacturers and engineering companies with products or processes that need clear manuals, instructions or technical files. Send us the scope and get a quote.",["Plain-language manuals: Instructions written for the reader, with clear steps and visuals.","Work instructions: Shop-floor steps with photos and checks.","Technical files: Documentation structured for [your markets' requirements].","Translation ready: Text written to translate cleanly."]),
 ],
 'calibration_services': [
  FAQ(["Are you accredited? Our accreditation is [your accreditation and scope].","How long does it take? On-site visits are scheduled with you; lab turnaround is [your turnaround].","What types of instruments do you cover? [Your instrument types].","What if an instrument fails? We report it with results and can quote for adjustment or repair."]),
  SEND("send_accreditation_scope","accreditation scope",[("Accreditation body","body"),("Expires on","expires"),("Last assessment","last_assessment"),("CMC changes approved","cmc_changes"),("Parameters in scope","parameters")]),
  SEND("send_calibration_contracts","calibration contracts and slas",[("Client","client"),("Service","service"),("Turnaround days","turnaround_days"),("UKAS accredited certificates","ukas"),("Renewal date","renewal_on"),("Annual value","annual_value")]),
  SEND("send_customer_instrument_custody","customer instrument custody",[("Customer asset tag","asset_tag"),("Client","client"),("Received on","received_on"),("Condition on receipt","condition"),("Despatched on","despatched_on"),("Instruments","instruments")]),
  SEND("send_instrument_bookings","calibration bookings",[("Client","client"),("Booked for","booked_for"),("Service","service"),("Instruments","instruments"),("Fee quoted","fee")]),
  SEND("send_technician_authorisation","technician authorisation",[("Technician","technician"),("Discipline","discipline"),("Authorised","authorised"),("Supervised calibrations","supervised_cals")]),
  welcome("Instruments calibrated on time, with certificates your auditor accepts","For quality and maintenance managers with gauges, scales and test equipment due for calibration. Send your list and we quote, with on-site visits to cut downtime.",["On-site where possible: We calibrate at your site for [your on-site instrument types] to limit downtime.","Traceable certificates: Each certificate shows results, uncertainty and traceability under [your accreditation].","Due dates tracked for you: We remind you before each instrument falls due.","Out-of-tolerance flagged at once: You hear the same day if an instrument fails, so you can assess affected work."]),
 ],
}

if __name__ == '__main__':
    for t, rows in SPEC.items():
        json.dump(SHARED + rows, open(os.path.join(ROOT, 'in', G + t + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
        print(t, len(SHARED + rows))
