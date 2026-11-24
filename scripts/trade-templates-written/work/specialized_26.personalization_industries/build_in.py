"""Rebuild in/<code>.json for personalization_industries trades; prints md5 of jsonb text form."""
import json, hashlib, os
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
G = 'specialized_26.personalization_industries.'
def E(mk,key,title,subject,body): return {"key":key,"body":{"body":body,"subject":subject},"kind":"email","title":title,"module_key":mk}
def S(mk,key,title,body): return {"key":key,"body":{"body":body},"kind":"sms","title":title,"module_key":mk}
def C(mk,key,title,replies): return {"key":key,"body":{"replies":replies},"kind":"canned","title":title,"module_key":mk}
SEND_TAIL = "\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}"
def SEND(key, thing, fields):
    body = "Hello {name},\n\nHere are the details of your %s with us:\n\n" % thing + "\n".join(fields) + SEND_TAIL
    return E('crm', key, 'Send: ' + thing, 'Your %s details from {company}' % thing, body)
def FAQ(a, b, cost):
    return C('chat','trade_faq','Answers to common questions',[a, b, "What does %s cost? It depends on scope, volumes and timeline. After a short call we send a written quote for your case. Typical starting points: [your pricing guide]." % cost, "How quickly will we hear back? We reply [within 1 working day]. We serve [your area or regions served] and can meet in person or online."])
def base(n, W, proj):
    N = n[0].upper()+n[1:]
    d = {}
    d['accounting.invoice_sent']=E('accounting','invoice_sent','Invoice sent','Invoice {invoice_no} from {company}',"Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.")
    d['accounting.receipt']=E('accounting','receipt','Payment receipt','Thank you, payment received',"Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.")
    d['accounting.reminder_1']=E('accounting','reminder_1','Payment reminder (friendly)','Reminder: invoice {invoice_no} is due',"Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.")
    d['accounting.reminder_2']=E('accounting','reminder_2','Payment reminder (overdue)','Invoice {invoice_no} is now overdue',"Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.")
    d['accounting.reminder_final']=E('accounting','reminder_final','Final notice','Final notice: invoice {invoice_no}',"Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.")
    d['chat.common']=C('chat','common','Saved replies',["Thanks, I am looking into this now.","Could you send your %s number so I can check?"%n,"Sorry for the trouble. Here is what we will do: ...","Glad that is sorted. Anything else?"])
    d['chat.auto_reply']=S('chat','auto_reply','Out-of-hours reply',"Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}.")
    d['contracts.renewal_due']=E('contracts','renewal_due','Renewal coming up','Your agreement renews on {renewal_date}',"Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.")
    d['crm.birthday']=E('crm','birthday','Birthday greeting','Happy birthday from {company}',"Hello {name},\n\nEveryone at {company} wishes you a happy birthday.")
    d['crm.review_ask']=E('crm','review_ask','Ask for a review','How did we do?',"Hello {name},\n\nWould you take a minute to tell others about your experience with {company}? It helps a small business a lot.")
    d['crm.thank_you']=E('crm','thank_you','Thank you after '+N,'Thank you from {company}',"Hello {name},\n\nThank you for your %s. We hope everything was as you expected. Reply any time if not."%n)
    d['crm.welcome']=E('crm','welcome','Welcome new '+W,'Welcome to {company}',"Hello {name},\n\nWelcome to {company}. Your onboarding plan and who to contact are attached.")
    d['crm.win_back']=E('crm','win_back','Win back a lapsed '+W,'We miss you at {company}',"Hello {name},\n\nIt has been a while since your last %s. Here is what is new, and we would love to see you again."%n)
    d['crm.thank_you_sms']=S('crm','thank_you_sms','Thank-you text',"Thanks for your %s with {company}, {name}. Reply here if you need anything."%n)
    d['discovery.first_touch']=E('discovery','first_touch','First touch to a lead','A quick idea for {lead_company}',"Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?")
    d['discovery.follow_up']=E('discovery','follow_up','Lead follow-up','Following up',"Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.")
    d['marketing.newsletter']=E('marketing','newsletter','Monthly newsletter','News from {company} this month',"Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon.")
    d['marketing.offer']=E('marketing','offer','Seasonal offer','{offer_title} at {company}',"Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}.")
    d['marketing.offer_sms']=S('marketing','offer_sms','Offer text',"{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out.")
    d['projects.update']=S('projects','update','Weekly update',"{company}: this week on %s: {summary}."%proj)
    d['revenue.quote_follow']=E('revenue','quote_follow','Quote follow-up','Any questions about your quote?',"Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need.")
    d['revenue.quote_sent']=E('revenue','quote_sent','Quote sent','Your quote from {company}',"Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead.")
    d['scheduler.confirmed']=E('scheduler','confirmed','Booking confirmed','Your %s is booked for {date}'%n,"Hello {name},\n\nYour %s is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link."%n)
    d['scheduler.no_show']=E('scheduler','no_show','Missed booking','We missed you today',"Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?")
    d['scheduler.recall']=E('scheduler','recall','Time to book again','Time to book your next {service}',"Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}")
    d['scheduler.reminder']=E('scheduler','reminder','Appointment reminder email','Reminder: {service} on {date}',"Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}")
    d['scheduler.reminder_24h']=S('scheduler','reminder_24h','Reminder 24 hours before',"Reminder: your %s with {company} is tomorrow at {time}. Reply C to confirm or R to rearrange."%n)
    d['scheduler.reminder_2h']=S('scheduler','reminder_2h','Reminder 2 hours before',"See you at {time} today at {company}.")
    d['subscriptions.cancel']=E('subscriptions','cancel','Cancellation confirmed','Your plan has been cancelled',"Hello {name},\n\nYour {plan} plan ends on {end_date}. We are sorry to see you go; reply to tell us why if you have a moment.")
    d['subscriptions.failed']=E('subscriptions','failed','Payment failed','We could not take your payment',"Hello {name},\n\nYour payment for {plan} did not go through. Please update your card here: {link}")
    d['subscriptions.plan_change']=E('subscriptions','plan_change','Plan changed','Your {company} plan has changed',"Hi {name},\n\nYour plan with {company} is now {plan} at {amount}.\n\nThank you for staying with us.")
    d['subscriptions.renewal']=E('subscriptions','renewal','Renewal notice','Your plan renews on {renewal_date}',"Hello {name},\n\nYour {plan} plan renews on {renewal_date} for {amount}. No action needed.")
    d['subscriptions.trial_ending']=E('subscriptions','trial_ending','Trial ending','Your trial ends on {end_date}',"Hi {name},\n\nYour trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep it.\n\nIf you would rather not continue, you can cancel before then.")
    return d
def WEL(subject, intro, bullets):
    return E('crm','trade_welcome','Welcome, in your words',subject,"Hello {name},\n\n"+intro+"\n\nWhat you get with us:\n"+"\n".join("- "+b for b in bullets)+"\n\nReply any time if you have a question.\n\n{company}")
STD = 'accounting.invoice_sent,accounting.receipt,accounting.reminder_1,accounting.reminder_2,accounting.reminder_final,chat.common,chat.trade_faq,chat.auto_reply,contracts.renewal_due,crm.birthday,crm.review_ask'
SUBS = 'subscriptions.cancel,subscriptions.failed,subscriptions.plan_change,subscriptions.renewal,subscriptions.trial_ending'
T = {}
d = base('visit','Patient','treatment')
d['chat.trade_faq']=FAQ("Will the test tell me what treatment to take? No. Results inform your doctor's decisions; they are not medical advice on their own.","Is it covered by insurance? Depends on your insurer. Check [your billing information].","a genetic testing consultation")
d['crm.send_biomarker_tracking']=SEND('send_biomarker_tracking','biomarker tracking',["Patient ID: {f:patient_id}","Biomarker: {f:biomarker}","Sample date: {f:sample_date}","Biomarker level: {f:biomarker_level}"])
d['crm.send_clinical_service_agreements']=SEND('send_clinical_service_agreements','clinical service agreements',["Hospital or clinic: {f:client}","Tests covered: {f:tests}","Turnaround (days): {f:turnaround_days}","Value: {f:value}","End on: {f:end_on}"])
d['crm.send_genetic_counselling']=SEND('send_genetic_counselling','genetic counselling sessions',["Patient: {f:patient}","Counsellor: {f:counsellor}","Minutes: {f:minutes}","Family referred: {f:family_referred}"])
d['crm.send_genomic_test_orders']=SEND('send_genomic_test_orders','genomic test orders',["Patient ID: {f:patient_id}","Panel: {f:panel}","Ordered on: {f:ordered_on}","Genes tested: {f:genes_tested}"])
d['crm.send_patient_consent']=SEND('send_patient_consent','genomic consent',["Patient: {f:patient}","Scope: {f:scope}","Forms signed: {f:forms}","Withdrawn: {f:withdrawn}"])
d['crm.send_pharmacogenomic_dosing']=SEND('send_pharmacogenomic_dosing','pharmacogenomic dosing',["Patient ID: {f:patient_id}","Drug: {f:drug}","Metaboliser: {f:metaboliser}","Recommended dose (mg): {f:recommended_dose_mg}"])
d['crm.send_variant_reports']=SEND('send_variant_reports','variant reports',["Patient ID: {f:patient_id}","Classification: {f:classification}","Reported on: {f:reported_on}","Variants found: {f:variants_found}"])
d['crm.trade_welcome']=WEL("Understand what your genes may mean for your care","For patients and clinicians considering genetic or pharmacogenomic testing. Book a consultation to see if testing is right for you.",["Testing that fits the question: [your qualifications] staff help choose the right test.","Results explained: A session to go through results in plain words.","Shared with your doctor: Reports your doctor can use, with your consent.","Privacy first: Your genetic data stored and shared only as you agree."])
d['crm.pack_message']=S('crm','pack_message','Test results call',"{company}: please call us about your recent results. This is a routine follow-up.")
T['personalized_medicine']=(d, STD+',crm.send_biomarker_tracking,crm.send_clinical_service_agreements,crm.send_genetic_counselling,crm.send_genomic_test_orders,crm.send_patient_consent,crm.send_pharmacogenomic_dosing,crm.send_variant_reports,crm.thank_you,crm.trade_welcome,crm.welcome,crm.win_back,crm.pack_message,crm.thank_you_sms,discovery.first_touch,discovery.follow_up,marketing.newsletter,marketing.offer,marketing.offer_sms,projects.update,revenue.quote_follow,revenue.quote_sent,scheduler.confirmed,scheduler.no_show,scheduler.recall,scheduler.reminder,scheduler.reminder_24h,scheduler.reminder_2h')
d = base('engagement','Client','engagement')
d['chat.trade_faq']=FAQ("Will I lose weight? We cannot promise results. We help you build habits that fit your goals.","Do I need blood tests? Optional. We explain what each test adds.","a nutrition consultation")
d['crm.send_biomarker_tests']=SEND('send_biomarker_tests','biomarker tests',["Client: {f:client}","Test date: {f:test_date}","Glucose (mmol/l): {f:glucose_mmol_l}","HbA1c (%): {f:hba_c}"])
d['crm.send_check_ins']=SEND('send_check_ins','check-ins',["Client: {f:client}","Check-in date: {f:check_in_date}","Weight (kg): {f:weight_kg}","Adherence (%): {f:adherence}"])
d['crm.send_client_consent']=SEND('send_client_consent','data and test consent',["Client: {f:client}","Signed on: {f:signed_on}","Tests consented: {f:tests_consented}","Data sharing agreed: {f:data_sharing}"])
d['crm.send_client_intake']=SEND('send_client_intake','client intake',["Client: {f:client}","Goal: {f:goal}","Intake date: {f:intake_date}","BMI: {f:bmi}"])
d['crm.send_consultation_bookings']=SEND('send_consultation_bookings','consultation bookings',["Client: {f:client}","Booked for: {f:booked_for}","Type: {f:type}","Minutes: {f:minutes}","Attended: {f:attended}"])
d['crm.send_health_screening']=SEND('send_health_screening','health and allergy screening',["Client: {f:client}","Allergies: {f:allergies}","Conditions: {f:conditions}","GP referral needed: {f:gp_referral}"])
d['crm.send_meal_plans']=SEND('send_meal_plans','meal plans',["Client: {f:client}","Plan start: {f:plan_start}","Daily calories: {f:daily_calories}","Protein (g): {f:protein_g}"])
d['crm.send_practitioner_registrations']=SEND('send_practitioner_registrations','dietitian and nutritionist registrations',["Practitioner: {f:practitioner}","Register: {f:register}","Expires on: {f:expires}","CPD hours: {f:cpd_hours}","Insured: {f:insured}"])
d['crm.send_programme_lab_agreements']=SEND('send_programme_lab_agreements','programme terms and lab agreements',["Client or lab: {f:party}","Agreement: {f:agreement}","Value: {f:value}","End on: {f:end_on}","Signed: {f:signed}"])
d['crm.trade_welcome']=WEL("Eat for your body, not for a trend","For people tired of generic diets. Book a consultation and get a nutrition plan built around your tests, routine and goals.",["Built from your data: Your habits, tests and goals shape the plan.","Food you like: Meals planned around your tastes and culture.","Coaching check-ins: Regular sessions to adjust as you go.","Simple tools: Shopping lists and recipes in an easy app."])
d['projects.pack_message']=S('projects','pack_message','Status report',"{company}: weekly status on engagement: {summary}.")
T['personalized_nutrition']=(d, STD+',crm.send_biomarker_tests,crm.send_check_ins,crm.send_client_consent,crm.send_client_intake,crm.send_consultation_bookings,crm.send_health_screening,crm.send_meal_plans,crm.send_practitioner_registrations,crm.send_programme_lab_agreements,crm.thank_you,crm.trade_welcome,crm.welcome,crm.win_back,crm.thank_you_sms,discovery.first_touch,discovery.follow_up,marketing.newsletter,marketing.offer,marketing.offer_sms,projects.pack_message,projects.update,revenue.quote_follow,revenue.quote_sent,scheduler.confirmed,scheduler.no_show,scheduler.recall,scheduler.reminder,scheduler.reminder_24h,scheduler.reminder_2h')
d = base('booking','Student','programme')
d['chat.trade_faq']=FAQ("What ages do you teach? [your age range].","Can we pause or cancel? Yes, under [your cancellation terms].","a learning assessment")
d['crm.send_adaptive_pathways']=SEND('send_adaptive_pathways','adaptive pathways',["Learner: {f:learner}","Subject: {f:subject}","Start date: {f:start_date}","Modules assigned: {f:modules_assigned}"])
d['crm.send_learner_assessments']=SEND('send_learner_assessments','learner assessments',["Learner: {f:learner}","Subject: {f:subject}","Assessed on: {f:assessed}","Marks: {f:marks}","Out of: {f:max_marks}","Next step: {f:next_step}"])
d['crm.send_learner_profiles']=SEND('send_learner_profiles','learner profiles',["Learner: {f:learner}","Learning style: {f:learning_style}","Assessed on: {f:assessed_on}","Diagnostic score: {f:diagnostic_score}"])
d['crm.send_mastery_progress']=SEND('send_mastery_progress','mastery progress',["Learner: {f:learner}","Week of: {f:week_of}","Skills mastered: {f:skills_mastered}","Time on task (min): {f:time_on_task_min}"])
d['crm.send_parental_consent']=SEND('send_parental_consent','parental consent',["Learner: {f:learner}","Guardian: {f:guardian}","Signed on: {f:signed_on}","Data items consented: {f:data_items}"])
d['crm.send_safeguarding']=SEND('send_safeguarding','learner safeguarding',["Learner: {f:learner}","Referrals: {f:referrals}","Closed: {f:closed}","Concern: {f:concern}"])
d['crm.send_school_parent_agreements']=SEND('send_school_parent_agreements','school and parent agreements',["School or parent: {f:party}","Agreement: {f:agreement}","Learners: {f:learners}","Value: {f:value}","End on: {f:end_on}"])
d['crm.send_tutor_sessions']=SEND('send_tutor_sessions','tutor sessions',["Learner: {f:learner}","Tutor: {f:tutor}","Session date: {f:session_date}","Session minutes: {f:session_minutes}"])
d['crm.trade_welcome']=WEL("A learning plan built around how your child learns","For parents whose child is behind, bored or needs a different pace. Book an assessment and get a personal learning plan.",["Starts with what they know: An assessment finds gaps and strengths.","Practice that adapts: Exercises get easier or harder based on answers.","Tutor sessions: [your qualifications] tutors work on the areas that matter.","Progress you can see: Simple reports for parents after each block."])
d['school.pack_message']=S('school','pack_message','Progress note',"{company}: {student} worked on {topic} today. Next: {next}.")
T['personalized_education']=(d, STD+',crm.send_adaptive_pathways,crm.send_learner_assessments,crm.send_learner_profiles,crm.send_mastery_progress,crm.send_parental_consent,crm.send_safeguarding,crm.send_school_parent_agreements,crm.send_tutor_sessions,crm.thank_you,crm.trade_welcome,crm.welcome,crm.win_back,crm.thank_you_sms,discovery.first_touch,discovery.follow_up,marketing.newsletter,marketing.offer,marketing.offer_sms,projects.update,revenue.quote_follow,revenue.quote_sent,scheduler.confirmed,scheduler.no_show,scheduler.recall,scheduler.reminder,scheduler.reminder_24h,scheduler.reminder_2h,school.pack_message,'+SUBS)
d = base('order','Customer','job')
d['chat.trade_faq']=FAQ("Is there a minimum order? [your minimum order].","Who handles returns? Set in the agreement; we explain options.","a made-to-order quote")
d['crm.send_custom_orders']=SEND('send_custom_orders','custom orders',["Customer: {f:customer}","Configuration: {f:configuration}","Due date: {f:due_date}","Units: {f:units}"])
d['crm.send_customer_data_consent']=SEND('send_customer_data_consent','scan data consent',["Customer: {f:customer}","Delete by: {f:delete_by}","Scans held: {f:scans_held}","Consent signed: {f:consent_signed}"])
d['crm.send_d_scan_intake']=SEND('send_d_scan_intake','3d scan intake',["Customer: {f:customer}","Scanner: {f:scanner}","Scanned on: {f:scanned_on}","Scan points (k): {f:scan_points_k}"])
d['crm.send_returns_refunds']=SEND('send_returns_refunds','returns and refunds',["Customer: {f:customer}","Order: {f:order}","Reason: {f:reason}","Returned on: {f:returned}","Refund given: {f:refund}","Remade instead: {f:remade}"])
d['crm.send_scan_appointments']=SEND('send_scan_appointments','scan appointments',["Customer: {f:customer}","Booked for: {f:booked_for}","Scan: {f:scan}","Minutes: {f:minutes}","Attended: {f:attended}"])
d['crm.trade_welcome']=WEL("Sell personalised products without holding stock","For brands that want to offer custom sizes, names, designs or fits. Get a quote for made-to-order production and shipping.",["Batch of one: Each order made to the customer's choices.","Store connection: Orders flow from your shop to production through [your integrations].","Fast turnaround: Production and shipping times agreed up front.","Quality checks: Each item checked against the order before shipping."])
d['revenue.pack_message']=S('revenue','pack_message','Order confirmation',"{company}: we confirm order {order_no}. Planned completion {date}.")
T['personalized_manufacturing']=(d, STD+',crm.send_custom_orders,crm.send_customer_data_consent,crm.send_d_scan_intake,crm.send_returns_refunds,crm.send_scan_appointments,crm.thank_you,crm.trade_welcome,crm.welcome,crm.win_back,crm.thank_you_sms,discovery.first_touch,discovery.follow_up,marketing.newsletter,marketing.offer,marketing.offer_sms,projects.update,revenue.quote_follow,revenue.quote_sent,revenue.pack_message,scheduler.confirmed,scheduler.no_show,scheduler.recall,scheduler.reminder,scheduler.reminder_24h,scheduler.reminder_2h')
d = base('subscription','Customer','project')
d['chat.trade_faq']=FAQ("Is my data safe? We store only what is needed, in [your data locations], and you can delete it any time.","Can you pay bills for me? Only with your explicit approval for each payment.","an assistant trial")
d['crm.send_assistant_subscriptions']=SEND('send_assistant_subscriptions','assistant subscriptions',["Subscriber: {f:subscriber}","Plan: {f:plan}","Renewal date: {f:renewal_date}","Monthly fee: {f:monthly_fee}"])
d['crm.send_conversation_quality']=SEND('send_conversation_quality','conversation quality',["Subscriber: {f:subscriber}","Review date: {f:review_date}","Satisfaction score: {f:satisfaction_score}","Sessions rated: {f:sessions_rated}"])
d['crm.send_data_consent_records']=SEND('send_data_consent_records','data consent records',["Subscriber: {f:subscriber}","Consent date: {f:consent_date}","Data sources linked: {f:data_sources_linked}","Consent given: {f:consent_given}"])
d['crm.send_data_subject_requests']=SEND('send_data_subject_requests','data subject requests',["User: {f:user}","Request: {f:request}","Days to complete: {f:days}","Completed: {f:completed}"])
d['crm.send_task_completions']=SEND('send_task_completions','task completions',["Subscriber: {f:subscriber}","Week of: {f:week_of}","Tasks completed: {f:tasks_completed}","Escalated to human: {f:escalated_to_human}"])
d['crm.trade_welcome']=WEL("Get hours of life admin off your plate","For busy professionals and families. Book a trial of an assistant who handles bookings, bills, reminders and errands for you.",["Ask in plain words: Send a message or voice note; we handle the rest.","People check the work: AI drafts, a real assistant confirms anything important.","Remembers your preferences: Favourite places, dates and routines saved for next time.","You stay in control: Nothing is paid or booked without your approval."])
d['subscriptions.pack_message']=S('subscriptions','pack_message','Trial ending',"{company}: your trial ends in {days} days. Pick a plan to keep your data.")
T['ai_powered_personal_services']=(d, STD+',crm.send_assistant_subscriptions,crm.send_conversation_quality,crm.send_data_consent_records,crm.send_data_subject_requests,crm.send_task_completions,crm.thank_you,crm.trade_welcome,crm.welcome,crm.win_back,crm.thank_you_sms,discovery.first_touch,discovery.follow_up,marketing.newsletter,marketing.offer,marketing.offer_sms,projects.update,revenue.quote_follow,revenue.quote_sent,scheduler.confirmed,scheduler.no_show,scheduler.recall,scheduler.reminder,scheduler.reminder_24h,scheduler.reminder_2h,'+SUBS+',subscriptions.pack_message')
def jt(o):
    if isinstance(o, dict): return '{'+', '.join(json.dumps(k)+': '+jt(o[k]) for k in sorted(o, key=lambda k:(len(k.encode()),k.encode())))+'}'
    if isinstance(o, list): return '['+', '.join(jt(x) for x in o)+']'
    return json.dumps(o, ensure_ascii=False)
if __name__ == '__main__':
    for t,(d,order) in T.items():
        rows=[d[k] for k in order.split(',')]
        json.dump(rows, open(os.path.join(ROOT,'in',G+t+'.json'),'w',encoding='utf-8'), ensure_ascii=False, indent=1)
        print(t, len(rows), hashlib.md5(jt(rows).encode()).hexdigest())
