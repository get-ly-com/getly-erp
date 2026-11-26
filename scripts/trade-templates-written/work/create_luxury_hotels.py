import json
import sys
import os

def create_template_writer():
    """Helper to write luxury hotel templates"""
    
    base_path = r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written"
    
    # Read input file - use utf-8-sig to handle BOM
    code = "hospitality_18.accommodation.luxury_hotels"
    in_path = os.path.join(base_path, "in", f"{code}.json")
    
    with open(in_path, 'r', encoding='utf-8-sig') as f:
        templates = json.load(f)
    
    # Customize for luxury hotels
    for template in templates:
        key = template['key']
        
        # Accounting - professional, high-touch
        if key == 'invoice_sent':
            template['title'] = 'Invoice sent'
            template['body']['subject'] = 'Invoice {invoice_no} from {company}'
            template['body']['body'] = 'Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.'
        
        elif key == 'receipt':
            template['body']['body'] = 'Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.'
            template['body']['subject'] = 'Thank you, payment received'
        
        elif key == 'reminder_1':
            template['body']['body'] = 'Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.'
            template['body']['subject'] = 'Reminder: invoice {invoice_no} is due'
        
        elif key == 'reminder_2':
            template['body']['body'] = 'Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.'
            template['body']['subject'] = 'Invoice {invoice_no} is now overdue'
        
        elif key == 'reminder_final':
            template['body']['body'] = 'Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.'
            template['body']['subject'] = 'Final notice: invoice {invoice_no}'
        
        # Chat - concierge-focused
        elif key == 'common':
            template['body']['replies'] = [
                'I am looking into this for you now.',
                'May I have your suite number to check your details?',
                'I am sorry for that. Here is what we will do right away: ...',
                'Perfect, glad we have sorted it. Anything else I can help with?'
            ]
        
        elif key == 'trade_faq':
            template['body']['replies'] = [
                'What does your rate include? Our rate covers [your inclusions], which we detail in your proposal.',
                'Can you arrange transfers? Yes, we arrange limousine transfers from [your airport] - book in advance so your car is ready.',
                'What is your cancellation policy? [Your terms], which you will see before confirming your dates.',
                'Can we keep our stay completely private? Absolutely. Tell us your needs and we handle everything with full discretion.',
                'Can you host our anniversary celebration? Yes, we have private dining, spa services and celebration options - let us know what you envision.'
            ]
        
        elif key == 'auto_reply':
            template['body']['body'] = 'Thank you for reaching out to {company}. We are currently closed and will respond when we reopen at {open_time}.'
        
        # Contracts
        elif key == 'renewal_due':
            template['body']['body'] = 'Hello {name},\n\nYour membership with {company} renews on {renewal_date}. Reply if you would like to adjust anything before then.'
            template['body']['subject'] = 'Your membership renews on {renewal_date}'
        
        # CRM - guest-centric
        elif key == 'birthday':
            template['body']['body'] = 'Hello {name},\n\nEveryone at {company} wishes you a wonderful birthday.'
            template['body']['subject'] = 'Happy birthday from {company}'
        
        elif key == 'review_ask':
            template['body']['body'] = 'Hello {name},\n\nThank you for staying with us. We would be grateful if you felt moved to share a few words about your experience.'
            template['body']['subject'] = 'Thank you for choosing {company}'
        
        elif key == 'thank_you':
            template['body']['body'] = 'Hello {name},\n\nThank you for choosing {company} for your stay. We hope every detail was exactly as you wanted. Please do not hesitate to reply if there is anything we could have done better.'
            template['body']['subject'] = 'Thank you for staying with us'
        
        elif key == 'thank_you_sms':
            template['body']['body'] = 'Thank you for your stay at {company}, {name}. We are always here if you need anything.'
        
        elif key == 'welcome':
            template['body']['body'] = 'Hello {name},\n\nThank you for booking your stay at {company}. Please reply with any allergies, special occasions, accessibility needs or preferences so we can prepare everything for your arrival.'
            template['body']['subject'] = 'Welcome to {company}'
        
        elif key == 'win_back':
            template['body']['body'] = 'Hello {name},\n\nIt has been some time since your last stay. We have made several updates to our suites and services, and we would very much like to welcome you back.'
            template['body']['subject'] = 'We would love to welcome you back to {company}'
        
        elif key == 'trade_welcome':
            template['body']['body'] = 'Hello {name},\n\nWelcome to {company}, where everything is arranged around your preferences.\n\nWhat we do for guests like you:\n- One person handles your stay from booking to checkout, so your requests always go to someone who knows you.\n- Your suite is prepared to your exact preferences: pillow type, minibar, lighting and temperature set before you arrive.\n- Transfers and dining are booked ahead: car from [your airport or station], spa appointments and restaurant reservations waiting for you.\n- Private occasions are planned with you: anniversaries and celebrations arranged with complete discretion.\n- Your preferences are remembered: same welcome, same details, every time you return.\n\nReply any time to tell us what you need.\n\n{company}'
            template['body']['subject'] = 'Your stay arranged before you arrive'
        
        # Send templates - detailed service summaries
        elif key == 'send_butler_requests':
            template['body']['body'] = 'Hello {name},\n\nHere are the details of the services we arranged for you during your stay:\n\nSuite: {f:suite_number}\nService request: {f:request_type}\nCompleted at: {f:completed_at}\nGuest level: {f:vip_level}\nItems arranged: {f:items_count}\n\nIf there is anything you would like to adjust, please reply and we will attend to it immediately.\n\n{company}'
            template['body']['subject'] = 'Summary of your concierge services from {company}'
        
        elif key == 'send_guest_data_marketing_consent':
            template['body']['body'] = 'Hello {name},\n\nHere is the information we hold about your preferences and communications consent:\n\nGuest name: {f:person}\nCommunications preference: {f:purpose}\nCaptured through: {f:captured_via}\nData access or deletion requested: {f:access_request}\nConsent date: {f:consent_date}\nConsent withdrawn: {f:withdrawn}\nGuests covered on your profile: {f:guests_covered}\n\nIf you would like to change anything, please reply and we will update this immediately.\n\n{company}'
            template['body']['subject'] = 'Your guest profile and communication preferences from {company}'
        
        elif key == 'send_guest_preference_profile':
            template['body']['body'] = 'Hello {name},\n\nHere are your preferences that we have recorded for your next visit:\n\nPreferred newspaper: {f:preferred_newspaper}\nPillow preference: {f:pillow_type}\nPrevious stays: {f:stays_count}\nRoom temperature preference: {f:room_temperature}\nDietary requirements: {f:dietary_needs}\n\nIf you would like to add or change anything, please reply and we will update your profile.\n\n{company}'
            template['body']['subject'] = 'Your guest preferences at {company}'
        
        elif key == 'send_limousine_transfers':
            template['body']['body'] = 'Hello {name},\n\nHere are the details of your transfers that we have arranged:\n\nPickup location: {f:pickup_point}\nVehicle: {f:vehicle}\nTransfer date: {f:transfer_date}\nPassengers: {f:passengers}\nFlight: {f:flight_number}\n\nIf you would like to change anything about your arrangements, please reply and we will adjust them.\n\n{company}'
            template['body']['subject'] = 'Your limousine transfer arrangements from {company}'
        
        elif key == 'send_lost_and_found':
            template['body']['body'] = 'Hello {name},\n\nWe have located an item you may have left with us:\n\nItem: {f:item_description}\nStatus: {f:status}\nDate found: {f:found_date}\nEstimated value: {f:estimated_value}\nFound in: {f:found_location}\n\nPlease reply to arrange collection or return shipping.\n\n{company}'
            template['body']['subject'] = 'We have found your item - {f:item_description}'
        
        elif key == 'send_spa_treatment_bookings':
            template['body']['body'] = 'Hello {name},\n\nHere are the details of your spa treatments that we have scheduled:\n\nGuest: {f:guest}\nTreatment: {f:treatment}\nTherapist: {f:therapist}\nDate and time: {f:slot}\nDuration: {f:minutes} minutes\nHealth questionnaire completed: {f:health_form}\n\nPlease let us know if you need to reschedule or if you have any questions about your treatments.\n\n{company}'
            template['body']['subject'] = 'Your spa treatment schedule at {company}'
        
        elif key == 'send_suite_reservations':
            template['body']['body'] = 'Hello {name},\n\nHere are the details of your stay with us:\n\nGuest: {f:guest}\nSuite: {f:suite}\nArrival: {f:arrival}\nNumber of nights: {f:nights}\nRate: {f:rate_plan}\nGuest level: {f:vip_level}\n\nOur concierge team is standing by to arrange any services you need. Reply here to confirm preferences or special requests.\n\n{company}'
            template['body']['subject'] = 'Your suite reservation at {company}'
        
        elif key == 'send_supplier_and_concession_contracts':
            template['body']['body'] = 'Hello {name},\n\nHere are the details of the service agreements we maintain with partner suppliers:\n\nSupplier or partner: {f:supplier}\nService: {f:service}\nStart date: {f:start_date}\nRenewal date: {f:renewal_date}\nService levels and terms: {f:sla_terms}\nAnnual value: {f:annual_value}\n\nIf you have any questions about these arrangements, please reply and we will discuss them.\n\n{company}'
            template['body']['subject'] = 'Summary of our partner agreements'
        
        # Discovery
        elif key == 'first_touch':
            template['body']['body'] = 'Hello {name},\n\nI noticed {reason}. {company} works with businesses like {lead_company} on this. Would a brief conversation this week be helpful?'
            template['body']['subject'] = 'An idea for {lead_company}'
        
        elif key == 'follow_up':
            template['body']['body'] = 'Hello {name},\n\nI wanted to follow up on my previous note. If the timing is not right now, do let me know and I will check back when things are quieter.'
            template['body']['subject'] = 'Following up'
        
        # Marketing
        elif key == 'newsletter':
            template['body']['body'] = 'Hello {name},\n\nHere is what is happening at {company} this month:\n\n{news}\n\nWe look forward to welcoming you again soon.'
            template['body']['subject'] = 'News from {company} this month'
        
        elif key == 'offer':
            template['body']['body'] = 'Hello {name},\n\n{offer_text}\n\nThis offer is valid until {end_date}.'
            template['body']['subject'] = '{offer_title} at {company}'
        
        elif key == 'offer_sms':
            template['body']['body'] = '{company}: {offer_title}. Valid until {end_date}. Reply STOP to unsubscribe.'
        
        # Revenue
        elif key == 'quote_follow':
            template['body']['body'] = 'Hello {name},\n\nI wanted to check whether you have any questions about quote {quote_no}. I am happy to adjust it to meet your specific needs.'
            template['body']['subject'] = 'Any questions about your quote?'
        
        elif key == 'quote_sent':
            template['body']['body'] = 'Hello {name},\n\nThank you for your inquiry. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or use the accept link to proceed.'
            template['body']['subject'] = 'Your quote from {company}'
        
        # Scheduler
        elif key == 'confirmed':
            template['body']['body'] = 'Hello {name},\n\nYour stay is confirmed for {date} at {time}. Add this to your calendar using the link below. You can also use this link to make any changes to your booking.'
            template['body']['subject'] = 'Your stay is confirmed at {company}'
        
        elif key == 'no_show':
            template['body']['body'] = 'Hello {name},\n\nWe were expecting you today at {time}. We hope everything is well. Would you like to reschedule your stay?'
            template['body']['subject'] = 'We missed your arrival today'
        
        elif key == 'recall':
            template['body']['body'] = 'Dear {name},\n\nIt is time to book your next visit to {company}. Use the link below to choose dates that work for you:\n\n{link}\n\nWe look forward to seeing you again.'
            template['body']['subject'] = 'Time to plan your next stay at {company}'
        
        elif key == 'reminder':
            template['body']['body'] = 'Dear {name},\n\nThis is a reminder of your stay at {company} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email or call our reservations team.\n\n{company}'
            template['body']['subject'] = 'Reminder: Your stay on {date}'
        
        elif key == 'pack_message':
            template['body']['body'] = '{company}: Your stay at {property} begins {date}. Online check-in: {link}'
        
        elif key == 'reminder_24h':
            template['body']['body'] = 'Your stay at {company} is confirmed for tomorrow at {time}. Reply C to confirm or R to modify your booking.'
        
        elif key == 'reminder_2h':
            template['body']['body'] = 'See you shortly at {company}. Looking forward to welcoming you at {time}.'
    
    # Write output
    out_path = os.path.join(base_path, "out", f"{code}.json")
    with open(out_path, 'w', encoding='utf-8') as f:
        json.dump(templates, f, ensure_ascii=False, indent=0)
    
    return f"Created: {out_path}"

print(create_template_writer())
