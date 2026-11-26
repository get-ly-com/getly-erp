SELECT core.load_written_templates('hospitality_18.accommodation.business_hotels', '[
{
"key": "invoice_sent",
"body": {
"body": "Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.",
"subject": "Invoice {invoice_no} from {company}"
},
"kind": "email",
"title": "Invoice sent",
"module_key": "accounting"
},
{
"key": "receipt",
"body": {
"body": "Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.",
"subject": "Thank you, payment received"
},
"kind": "email",
"title": "Payment receipt",
"module_key": "accounting"
},
{
"key": "reminder_1",
"body": {
"body": "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.",
"subject": "Reminder: invoice {invoice_no} is due"
},
"kind": "email",
"title": "Payment reminder (friendly)",
"module_key": "accounting"
},
{
"key": "reminder_2",
"body": {
"body": "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.",
"subject": "Invoice {invoice_no} is now overdue"
},
"kind": "email",
"title": "Payment reminder (overdue)",
"module_key": "accounting"
},
{
"key": "reminder_final",
"body": {
"body": "Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.",
"subject": "Final notice: invoice {invoice_no}"
},
"kind": "email",
"title": "Final notice",
"module_key": "accounting"
},
{
"key": "common",
"body": {
"replies": [
"Thanks, I am looking into this now.",
"Could you send your stay number so I can check?",
"Sorry for the trouble. Here is what we will do: ...",
"Glad that is sorted. Anything else?"
]
},
"kind": "canned",
"title": "Saved replies",
"module_key": "chat"
},
{
"key": "trade_faq",
"body": {
"replies": [
"Is there a minimum number of nights? [Your minimum terms]. Many companies start with a trial rate before committing.",
"Can we pay by invoice? Yes, subject to [your credit terms]. We set up a company account after approval.",
"Can travellers change bookings late? [Your corporate cancellation terms], stated in the rate offer.",
"Do you have meeting rooms? Yes, [your meeting room sizes]. Ask and we include them in the offer.",
"How far are you from [your business district or airport]? [Your travel time and transport options]."
]
},
"kind": "canned",
"title": "Answers to common questions",
"module_key": "chat"
},
{
"key": "auto_reply",
"body": {
"body": "Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."
},
"kind": "sms",
"title": "Out-of-hours reply",
"module_key": "chat"
},
{
"key": "renewal_due",
"body": {
"body": "Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.",
"subject": "Your agreement renews on {renewal_date}"
},
"kind": "email",
"title": "Renewal coming up",
"module_key": "contracts"
},
{
"key": "birthday",
"body": {
"body": "Hello {name},\n\nEveryone at {company} wishes you a happy birthday.",
"subject": "Happy birthday from {company}"
},
"kind": "email",
"title": "Birthday greeting",
"module_key": "crm"
},
{
"key": "review_ask",
"body": {
"body": "Hello {name},\n\nThank you for joining us. If you enjoyed it, a short review would mean a lot to the team.",
"subject": "Thank you for visiting {company}"
},
"kind": "email",
"title": "Ask for a review",
"module_key": "crm"
},
{
"key": "send_corporate_guest_data_consent",
"body": {
"body": "Hello {name},\n\nHere are the details of your corporate guest data consent with us:\n\nGuest or booker: {f:person}\nConsent for: {f:purpose}\nCaptured via: {f:captured_via}\nCompany account: {f:company}\nConsent date: {f:consent_date}\nConsent withdrawn: {f:withdrawn}\nGuests covered: {f:guests_covered}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
"subject": "Your corporate guest data consent details from {company}"
},
"kind": "email",
"title": "Send: corporate guest data consent",
"module_key": "crm"
},
{
"key": "send_corporate_rate_agreements",
"body": {
"body": "Hello {name},\n\nHere are the details of your corporate rate agreements with us:\n\nCompany name: {f:company_name}\nValid until: {f:valid_until}\nNegotiated rate: {f:negotiated_rate}\nRoom nights committed: {f:room_nights_committed}\nRoom nights used: {f:room_nights_used}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
"subject": "Your corporate rate agreements details from {company}"
},
"kind": "email",
"title": "Send: corporate rate agreements",
"module_key": "crm"
},
{
"key": "send_executive_lounge_access",
"body": {
"body": "Hello {name},\n\nHere are the details of your executive lounge access with us:\n\nRoom number: {f:room_number}\nAccess date: {f:access_date}\nGuests admitted: {f:guests_admitted}\nBreakfast served: {f:breakfast_served}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
"subject": "Your executive lounge access details from {company}"
},
"kind": "email",
"title": "Send: executive lounge access",
"module_key": "crm"
},
{
"key": "send_late_checkout_requests",
"body": {
"body": "Hello {name},\n\nHere are the details of your late checkout requests with us:\n\nRoom number: {f:room_number}\nRequested hour: {f:requested_hour}\nFee charged: {f:fee_charged}\nApproved: {f:approved}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
"subject": "Your late checkout requests details from {company}"
},
"kind": "email",
"title": "Send: late checkout requests",
"module_key": "crm"
},
{
"key": "send_meeting_room_bookings",
"body": {
"body": "Hello {name},\n\nHere are the details of your meeting room bookings with us:\n\nRoom name: {f:room_name}\nLayout: {f:layout}\nBooking date: {f:booking_date}\nAttendees: {f:attendees}\nAv required: {f:av_required}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
"subject": "Your meeting room bookings details from {company}"
},
"kind": "email",
"title": "Send: meeting room bookings",
"module_key": "crm"
},
{
"key": "send_room_reservations",
"body": {
"body": "Hello {name},\n\nHere are the details of your room reservations with us:\n\nGuest: {f:guest}\nCompany: {f:company}\nArrival: {f:arrival}\nNights: {f:nights}\nRate code: {f:rate_code}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
"subject": "Your room reservations details from {company}"
},
"kind": "email",
"title": "Send: room reservations",
"module_key": "crm"
},
{
"key": "thank_you",
"body": {
"body": "Hello {name},\n\nThank you for your stay. We hope everything was as you expected. Reply any time if not.",
"subject": "Thank you from {company}"
},
"kind": "email",
"title": "Thank you after Stay",
"module_key": "crm"
},
{
"key": "trade_welcome",
"body": {
"body": "Hello {name},\n\nFor companies sending staff to [your area] on a regular basis. Tell us your travel pattern and get a corporate rate, with no minimum commitment to start.\n\nWhat you get with us:\n- A room set up for work: Proper desk, good chair, strong Wi-Fi and quiet floors kept for business guests.\n- One invoice per month: Stays are billed to your company account with each traveller and cost centre shown.\n- Early breakfast, late check-in: Breakfast from [your time] and a desk that is staffed for late arrivals.\n- Meeting rooms by the hour: Book a room for a client meeting or interviews right in the hotel.\n\nReply any time if you have a question.\n\n{company}",
"subject": "Work trips that run on time, billed on one invoice"
},
"kind": "email",
"title": "Welcome, in your words",
"module_key": "crm"
},
{
"key": "welcome",
"body": {
"body": "Hello {name},\n\nThank you for booking with {company}. Let us know about allergies, occasions or access needs and we will be ready for you.",
"subject": "Welcome to {company}"
},
"kind": "email",
"title": "Welcome new Guest",
"module_key": "crm"
},
{
"key": "win_back",
"body": {
"body": "Hello {name},\n\nIt has been a while since your last stay. Here is what is new, and we would love to see you again.",
"subject": "We miss you at {company}"
},
"kind": "email",
"title": "Win back a lapsed Guest",
"module_key": "crm"
},
{
"key": "thank_you_sms",
"body": {
"body": "Thanks for your stay with {company}, {name}. Reply here if you need anything."
},
"kind": "sms",
"title": "Thank-you text",
"module_key": "crm"
},
{
"key": "first_touch",
"body": {
"body": "Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?",
"subject": "A quick idea for {lead_company}"
},
"kind": "email",
"title": "First touch to a lead",
"module_key": "discovery"
},
{
"key": "follow_up",
"body": {
"body": "Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.",
"subject": "Following up"
},
"kind": "email",
"title": "Lead follow-up",
"module_key": "discovery"
},
{
"key": "newsletter",
"body": {
"body": "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon.",
"subject": "News from {company} this month"
},
"kind": "email",
"title": "Monthly newsletter",
"module_key": "marketing"
},
{
"key": "offer",
"body": {
"body": "Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}.",
"subject": "{offer_title} at {company}"
},
"kind": "email",
"title": "Seasonal offer",
"module_key": "marketing"
},
{
"key": "offer_sms",
"body": {
"body": "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."
},
"kind": "sms",
"title": "Offer text",
"module_key": "marketing"
},
{
"key": "quote_follow",
"body": {
"body": "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need.",
"subject": "Any questions about your quote?"
},
"kind": "email",
"title": "Quote follow-up",
"module_key": "revenue"
},
{
"key": "quote_sent",
"body": {
"body": "Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead.",
"subject": "Your quote from {company}"
},
"kind": "email",
"title": "Quote sent",
"module_key": "revenue"
},
{
"key": "confirmed",
"body": {
"body": "Hello {name},\n\nYour stay is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
"subject": "Your stay is booked for {date}"
},
"kind": "email",
"title": "Booking confirmed",
"module_key": "scheduler"
},
{
"key": "no_show",
"body": {
"body": "Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?",
"subject": "We missed you today"
},
"kind": "email",
"title": "Missed booking",
"module_key": "scheduler"
},
{
"key": "recall",
"body": {
"body": "Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}",
"subject": "Time to book your next {service}"
},
"kind": "email",
"title": "Time to book again",
"module_key": "scheduler"
},
{
"key": "reminder",
"body": {
"body": "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}",
"subject": "Reminder: {service} on {date}"
},
"kind": "email",
"title": "Appointment reminder email",
"module_key": "scheduler"
},
{
"key": "pack_message",
"body": {
"body": "{company}: your stay at {property} starts {date}. Check in online: {link}"
},
"kind": "sms",
"title": "Pre-arrival",
"module_key": "scheduler"
},
{
"key": "reminder_24h",
"body": {
"body": "Your table at {company} is booked for tomorrow at {time} for {party_size}. Reply C to confirm or R to change."
},
"kind": "sms",
"title": "Reservation reminder",
"module_key": "scheduler"
},
{
"key": "reminder_2h",
"body": {
"body": "See you at {time} today at {company}."
},
"kind": "sms",
"title": "Reminder 2 hours before",
"module_key": "scheduler"
}
]'::jsonb);
SELECT core.load_written_templates('hospitality_18.accommodation.boutique_hotels', '[
{
"key": "invoice_sent",
"body": {
"body": "Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.",
"subject": "Invoice {invoice_no} from {company}"
},
"kind": "email",
"title": "Invoice sent",
"module_key": "accounting"
},
{
"key": "receipt",
"body": {
"body": "Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.",
"subject": "Thank you, payment received"
},
"kind": "email",
"title": "Payment receipt",
"module_key": "accounting"
},
{
"key": "reminder_1",
"body": {
"body": "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.",
"subject": "Reminder: invoice {invoice_no} is due"
},
"kind": "email",
"title": "Payment reminder (friendly)",
"module_key": "accounting"
},
{
"key": "reminder_2",
"body": {
"body": "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.",
"subject": "Invoice {invoice_no} is now overdue"
},
"kind": "email",
"title": "Payment reminder (overdue)",
"module_key": "accounting"
},
{
"key": "reminder_final",
"body": {
"body": "Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.",
"subject": "Final notice: invoice {invoice_no}"
},
"kind": "email",
"title": "Final notice",
"module_key": "accounting"
},
{
"key": "common",
"body": {
"replies": [
"Thanks, I am looking into this now.",
"Could you send your stay number so I can check?",
"Sorry for the trouble. Here is what we will do: ...",
"Glad that is sorted. Anything else?"
]
},
"kind": "canned",
"title": "Saved replies",
"module_key": "chat"
},
{
"key": "trade_faq",
"body": {
"replies": [
"Is the rate better than on booking sites? We offer a direct rate of [your direct-booking terms]. Ask with your dates and compare.",
"What is your cancellation policy? [Your cancellation terms]. We state them clearly in the reply before you confirm.",
"Is breakfast included? [Your breakfast terms]. We tell you in the quote what each rate includes.",
"Do you have parking? [Your parking details]. Tell us if you are driving and we will include directions.",
"Can I request a specific room? Yes. Name the room from the photos and we will hold it if it is free."
]
},
"kind": "canned",
"title": "Answers to common questions",
"module_key": "chat"
},
{
"key": "auto_reply",
"body": {
"body": "Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."
},
"kind": "sms",
"title": "Out-of-hours reply",
"module_key": "chat"
},
{
"key": "renewal_due",
"body": {
"body": "Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.",
"subject": "Your agreement renews on {renewal_date}"
},
"kind": "email",
"title": "Renewal coming up",
"module_key": "contracts"
},
{
"key": "birthday",
"body": {
"body": "Hello {name},\n\nEveryone at {company} wishes you a happy birthday.",
"subject": "Happy birthday from {company}"
},
"kind": "email",
"title": "Birthday greeting",
"module_key": "crm"
},
{
"key": "review_ask",
"body": {
"body": "Hello {name},\n\nThank you for joining us. If you enjoyed it, a short review would mean a lot to the team.",
"subject": "Thank you for visiting {company}"
},
"kind": "email",
"title": "Ask for a review",
"module_key": "crm"
},
{
"key": "send_guest_newsletter_consent",
"body": {
"body": "Hello {name},\n\nHere are the details of your guest data and newsletter consent with us:\n\nGuest: {f:person}\nConsent for: {f:purpose}\nCaptured via: {f:captured_via}\nStay or booking reference: {f:stay_reference}\nConsent date: {f:consent_date}\nConsent withdrawn: {f:withdrawn}\nGuests covered: {f:guests_covered}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
"subject": "Your guest data and newsletter consent details from {company}"
},
"kind": "email",
"title": "Send: guest data and newsletter consent",
"module_key": "crm"
},
{
"key": "send_local_artisan_supplier_agreements",
"body": {
"body": "Hello {name},\n\nHere are the details of your local artisan and supplier agreements with us:\n\nSupplier or maker: {f:supplier}\nSupplies: {f:supplies}\nStart date: {f:start_date}\nReview date: {f:review_date}\nExclusive to the hotel: {f:exclusive}\nAnnual spend: {f:annual_value}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
"subject": "Your local artisan and supplier agreements details from {company}"
},
"kind": "email",
"title": "Send: local artisan and supplier agreements",
"module_key": "crm"
},
{
"key": "send_local_experience_bookings",
"body": {
"body": "Hello {name},\n\nHere are the details of your local experience bookings with us:\n\nExperience name: {f:experience_name}\nExperience date: {f:experience_date}\nGuests: {f:guests}\nCommission: {f:commission}\nPartner vendor: {f:partner_vendor}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
"subject": "Your local experience bookings details from {company}"
},
"kind": "email",
"title": "Send: local experience bookings",
"module_key": "crm"
},
{
"key": "send_lost_and_found",
"body": {
"body": "Hello {name},\n\nHere are the details of your lost and found with us:\n\nItem: {f:item_description}\nStatus: {f:status}\nDate found: {f:found_date}\nEstimated value: {f:estimated_value}\nRoom: {f:room}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
"subject": "Your lost and found details from {company}"
},
"kind": "email",
"title": "Send: lost and found",
"module_key": "crm"
},
{
"key": "send_room_bookings",
"body": {
"body": "Hello {name},\n\nHere are the details of your room bookings with us:\n\nGuest: {f:guest}\nRoom: {f:room_theme}\nArrival: {f:arrival}\nNights: {f:nights}\nChannel: {f:channel}\nOccasion: {f:occasion}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
"subject": "Your room bookings details from {company}"
},
"kind": "email",
"title": "Send: room bookings",
"module_key": "crm"
},
{
"key": "thank_you",
"body": {
"body": "Hello {name},\n\nThank you for your stay. We hope everything was as you expected. Reply any time if not.",
"subject": "Thank you from {company}"
},
"kind": "email",
"title": "Thank you after Stay",
"module_key": "crm"
},
{
"key": "trade_welcome",
"body": {
"body": "Hello {name},\n\nFor travellers who want a stay with personality in [your area]. Send your dates and we reply with the rooms free and our direct rate, with no booking fee.\n\nWhat you get with us:\n- Pick the actual room: We tell you which room is free, its view, bed and bathroom, so you choose the one you like.\n- A welcome that knows you: Tell us the occasion or your arrival time and we prepare the room and the welcome around it.\n- Local tips from people who live here: We send our own short list of places to eat and walk near the hotel before you arrive.\n- Direct rate, direct answers: You deal with the hotel itself, so changes and requests go to the people who make them happen.\n\nReply any time if you have a question.\n\n{company}",
"subject": "A room you will remember, not one you forget by checkout"
},
"kind": "email",
"title": "Welcome, in your words",
"module_key": "crm"
},
{
"key": "welcome",
"body": {
"body": "Hello {name},\n\nThank you for booking with {company}. Let us know about allergies, occasions or access needs and we will be ready for you.",
"subject": "Welcome to {company}"
},
"kind": "email",
"title": "Welcome new Guest",
"module_key": "crm"
},
{
"key": "win_back",
"body": {
"body": "Hello {name},\n\nIt has been a while since your last stay. Here is what is new, and we would love to see you again.",
"subject": "We miss you at {company}"
},
"kind": "email",
"title": "Win back a lapsed Guest",
"module_key": "crm"
},
{
"key": "thank_you_sms",
"body": {
"body": "Thanks for your stay with {company}, {name}. Reply here if you need anything."
},
"kind": "sms",
"title": "Thank-you text",
"module_key": "crm"
},
{
"key": "first_touch",
"body": {
"body": "Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?",
"subject": "A quick idea for {lead_company}"
},
"kind": "email",
"title": "First touch to a lead",
"module_key": "discovery"
},
{
"key": "follow_up",
"body": {
"body": "Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.",
"subject": "Following up"
},
"kind": "email",
"title": "Lead follow-up",
"module_key": "discovery"
},
{
"key": "abandoned",
"body": {
"body": "Hello {name},\n\nYour basket is saved. Complete your stay here: {basket_link}",
"subject": "You left something in your basket"
},
"kind": "email",
"title": "Left in basket",
"module_key": "ecommerce"
},
{
"key": "order_confirm",
"body": {
"body": "Hello {name},\n\nThank you for your stay. We will tell you when it ships.",
"subject": "Your stay {order_no} is confirmed"
},
"kind": "email",
"title": "Online Stay confirmed",
"module_key": "ecommerce"
},
{
"key": "shipped",
"body": {
"body": "Hello {name},\n\nYour stay {order_no} has shipped. Track it here: {tracking_link}",
"subject": "Your stay is on the way"
},
"kind": "email",
"title": "Stay shipped",
"module_key": "ecommerce"
},
{
"key": "newsletter",
"body": {
"body": "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon.",
"subject": "News from {company} this month"
},
"kind": "email",
"title": "Monthly newsletter",
"module_key": "marketing"
},
{
"key": "offer",
"body": {
"body": "Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}.",
"subject": "{offer_title} at {company}"
},
"kind": "email",
"title": "Seasonal offer",
"module_key": "marketing"
},
{
"key": "offer_sms",
"body": {
"body": "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."
},
"kind": "sms",
"title": "Offer text",
"module_key": "marketing"
},
{
"key": "quote_follow",
"body": {
"body": "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need.",
"subject": "Any questions about your quote?"
},
"kind": "email",
"title": "Quote follow-up",
"module_key": "revenue"
},
{
"key": "quote_sent",
"body": {
"body": "Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead.",
"subject": "Your quote from {company}"
},
"kind": "email",
"title": "Quote sent",
"module_key": "revenue"
},
{
"key": "confirmed",
"body": {
"body": "Hello {name},\n\nYour stay is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
"subject": "Your stay is booked for {date}"
},
"kind": "email",
"title": "Booking confirmed",
"module_key": "scheduler"
},
{
"key": "no_show",
"body": {
"body": "Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?",
"subject": "We missed you today"
},
"kind": "email",
"title": "Missed booking",
"module_key": "scheduler"
},
{
"key": "recall",
"body": {
"body": "Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}",
"subject": "Time to book your next {service}"
},
"kind": "email",
"title": "Time to book again",
"module_key": "scheduler"
},
{
"key": "reminder",
"body": {
"body": "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}",
"subject": "Reminder: {service} on {date}"
},
"kind": "email",
"title": "Appointment reminder email",
"module_key": "scheduler"
},
{
"key": "pack_message",
"body": {
"body": "{company}: we look forward to welcoming you on {date}. Check-in from {time}. Reply with your arrival time."
},
"kind": "sms",
"title": "Pre-arrival",
"module_key": "scheduler"
},
{
"key": "reminder_24h",
"body": {
"body": "Your table at {company} is booked for tomorrow at {time} for {party_size}. Reply C to confirm or R to change."
},
"kind": "sms",
"title": "Reservation reminder",
"module_key": "scheduler"
},
{
"key": "reminder_2h",
"body": {
"body": "See you at {time} today at {company}."
},
"kind": "sms",
"title": "Reminder 2 hours before",
"module_key": "scheduler"
}
]'::jsonb);
SELECT core.load_written_templates('hospitality_18.accommodation.resorts', '[
{
"key": "invoice_sent",
"body": {
"body": "Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nYou can pay online with the link below.\n\nThank you for choosing {company}.",
"subject": "Invoice {invoice_no} from {company}"
},
"kind": "email",
"title": "Invoice sent",
"module_key": "accounting"
},
{
"key": "receipt",
"body": {
"body": "Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your balance is now {balance}.",
"subject": "Thank you, payment received"
},
"kind": "email",
"title": "Payment receipt",
"module_key": "accounting"
},
{
"key": "reminder_1",
"body": {
"body": "Hello {name},\n\nA quick reminder that invoice {invoice_no} for {total} is due on {due_date}. If you have already paid, thank you and please ignore this.",
"subject": "Reminder: invoice {invoice_no} is due"
},
"kind": "email",
"title": "Payment reminder (friendly)",
"module_key": "accounting"
},
{
"key": "reminder_2",
"body": {
"body": "Hello {name},\n\nInvoice {invoice_no} for {total} was due on {due_date} and is now {days_overdue} days overdue. Please pay today or reply if there is a problem with the invoice.",
"subject": "Invoice {invoice_no} is now overdue"
},
"kind": "email",
"title": "Payment reminder (overdue)",
"module_key": "accounting"
},
{
"key": "reminder_final",
"body": {
"body": "Hello {name},\n\nWe have not received payment for invoice {invoice_no} ({total}). Unless it is paid within 7 days we will pause further work and may pass the debt to collection.",
"subject": "Final notice: invoice {invoice_no}"
},
"kind": "email",
"title": "Final notice",
"module_key": "accounting"
},
{
"key": "common",
"body": {
"replies": [
"Thanks, I am looking into this now.",
"Could you send your stay number so I can check?",
"Sorry for the trouble. Here is what we will do: ...",
"Glad that is sorted. Anything else?"
]
},
"kind": "canned",
"title": "Saved replies",
"module_key": "chat"
},
{
"key": "trade_faq",
"body": {
"replies": [
"Is it all-inclusive? [Your meal plan options]. The quote shows exactly what each includes.",
"Is there a kids club? [Your kids club ages and hours].",
"Do you need a deposit? [Your deposit and payment terms].",
"What if we need to cancel? [Your cancellation policy], stated in the quote.",
"Can you arrange airport transfers? Yes, [your transfer terms]."
]
},
"kind": "canned",
"title": "Answers to common questions",
"module_key": "chat"
},
{
"key": "auto_reply",
"body": {
"body": "Thanks for your message to {company}. We are closed now and will reply when we open at {open_time}."
},
"kind": "sms",
"title": "Out-of-hours reply",
"module_key": "chat"
},
{
"key": "renewal_due",
"body": {
"body": "Hello {name},\n\nYour agreement with {company} renews on {renewal_date}. Reply if you would like to change anything before then.",
"subject": "Your agreement renews on {renewal_date}"
},
"kind": "email",
"title": "Renewal coming up",
"module_key": "contracts"
},
{
"key": "birthday",
"body": {
"body": "Hello {name},\n\nEveryone at {company} wishes you a happy birthday.",
"subject": "Happy birthday from {company}"
},
"kind": "email",
"title": "Birthday greeting",
"module_key": "crm"
},
{
"key": "review_ask",
"body": {
"body": "Hello {name},\n\nThank you for joining us. If you enjoyed it, a short review would mean a lot to the team.",
"subject": "Thank you for visiting {company}"
},
"kind": "email",
"title": "Ask for a review",
"module_key": "crm"
},
{
"key": "send_activity_bookings",
"body": {
"body": "Hello {name},\n\nHere are the details of your activity bookings with us:\n\nInstructor: {f:instructor}\nActivity: {f:activity}\nSlot date: {f:slot_date}\nParticipants: {f:participants}\nPaid: {f:paid}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
"subject": "Your activity bookings details from {company}"
},
"kind": "email",
"title": "Send: activity bookings",
"module_key": "crm"
},
{
"key": "send_all_inclusive_wristbands",
"body": {
"body": "Hello {name},\n\nHere are the details of your all inclusive wristbands with us:\n\nRoom number: {f:room_number}\nBand tier: {f:band_tier}\nIssued on: {f:issued_on}\nBands issued: {f:bands_issued}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
"subject": "Your all inclusive wristbands details from {company}"
},
"kind": "email",
"title": "Send: all inclusive wristbands",
"module_key": "crm"
},
{
"key": "send_kids_club_parental_consent",
"body": {
"body": "Hello {name},\n\nHere are the details of your kids club parental consent with us:\n\nParent or guardian: {f:person}\nConsent for: {f:purpose}\nCaptured via: {f:captured_via}\nChild name: {f:child_name}\nAllergies or medical notes: {f:medical_notes}\nConsent date: {f:consent_date}\nConsent withdrawn: {f:withdrawn}\nChildren registered: {f:children_registered}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
"subject": "Your kids club parental consent details from {company}"
},
"kind": "email",
"title": "Send: kids club parental consent",
"module_key": "crm"
},
{
"key": "send_spa_bookings",
"body": {
"body": "Hello {name},\n\nHere are the details of your spa bookings with us:\n\nGuest: {f:guest}\nTreatment: {f:treatment}\nDate: {f:date}\nMinutes: {f:minutes}\nContraindications checked: {f:contraindications}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
"subject": "Your spa bookings details from {company}"
},
"kind": "email",
"title": "Send: spa bookings",
"module_key": "crm"
},
{
"key": "send_tour_operator_allotment_contracts",
"body": {
"body": "Hello {name},\n\nHere are the details of your tour operator allotment contracts with us:\n\nTour operator: {f:tour_operator}\nSeason: {f:season}\nRooms allocated: {f:rooms_allocated}\nRelease period (days before arrival): {f:release_days}\nBoard basis: {f:board_basis}\nContract value: {f:contract_value}\nRenewal date: {f:renewal_date}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
"subject": "Your tour operator allotment contracts details from {company}"
},
"kind": "email",
"title": "Send: tour operator allotment contracts",
"module_key": "crm"
},
{
"key": "send_villa_reservations",
"body": {
"body": "Hello {name},\n\nHere are the details of your villa and room reservations with us:\n\nGuest: {f:guest}\nVilla or room: {f:unit}\nArrival: {f:arrival}\nNights: {f:nights}\nBoard basis: {f:board}\nTransfer needed: {f:transfer}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}",
"subject": "Your villa and room reservations details from {company}"
},
"kind": "email",
"title": "Send: villa and room reservations",
"module_key": "crm"
},
{
"key": "thank_you",
"body": {
"body": "Hello {name},\n\nThank you for your stay. We hope everything was as you expected. Reply any time if not.",
"subject": "Thank you from {company}"
},
"kind": "email",
"title": "Thank you after Stay",
"module_key": "crm"
},
{
"key": "trade_welcome",
"body": {
"body": "Hello {name},\n\nFor families, couples and groups who want to arrive and relax at [your location]. Tell us who is coming and get a full quote, with meal plans explained upfront.\n\nWhat you get with us:\n- The right room for your group: We match room or villa layout to the exact ages and number of guests.\n- Meal plan made clear: We show what each plan covers so there are no surprises at the bar.\n- Something for every age: [Your kids club, pools, spa and activities], with times and any extra cost.\n- Transfers sorted: Pick-up from [your airport] arranged with your booking.\n\nReply any time if you have a question.\n\n{company}",
"subject": "A holiday where nobody has to plan anything"
},
"kind": "email",
"title": "Welcome, in your words",
"module_key": "crm"
},
{
"key": "welcome",
"body": {
"body": "Hello {name},\n\nThank you for booking with {company}. Let us know about allergies, occasions or access needs and we will be ready for you.",
"subject": "Welcome to {company}"
},
"kind": "email",
"title": "Welcome new Guest",
"module_key": "crm"
},
{
"key": "win_back",
"body": {
"body": "Hello {name},\n\nIt has been a while since your last stay. Here is what is new, and we would love to see you again.",
"subject": "We miss you at {company}"
},
"kind": "email",
"title": "Win back a lapsed Guest",
"module_key": "crm"
},
{
"key": "thank_you_sms",
"body": {
"body": "Thanks for your stay with {company}, {name}. Reply here if you need anything."
},
"kind": "sms",
"title": "Thank-you text",
"module_key": "crm"
},
{
"key": "first_touch",
"body": {
"body": "Hello {name},\n\nI noticed {reason}. {company} helps businesses like yours with this. Would a short call this week be useful?",
"subject": "A quick idea for {lead_company}"
},
"kind": "email",
"title": "First touch to a lead",
"module_key": "discovery"
},
{
"key": "follow_up",
"body": {
"body": "Hello {name},\n\nJust following up on my last note. If now is not the right time, reply and I will check back later.",
"subject": "Following up"
},
"kind": "email",
"title": "Lead follow-up",
"module_key": "discovery"
},
{
"key": "abandoned",
"body": {
"body": "Hello {name},\n\nYour basket is saved. Complete your stay here: {basket_link}",
"subject": "You left something in your basket"
},
"kind": "email",
"title": "Left in basket",
"module_key": "ecommerce"
},
{
"key": "order_confirm",
"body": {
"body": "Hello {name},\n\nThank you for your stay. We will tell you when it ships.",
"subject": "Your stay {order_no} is confirmed"
},
"kind": "email",
"title": "Online Stay confirmed",
"module_key": "ecommerce"
},
{
"key": "shipped",
"body": {
"body": "Hello {name},\n\nYour stay {order_no} has shipped. Track it here: {tracking_link}",
"subject": "Your stay is on the way"
},
"kind": "email",
"title": "Stay shipped",
"module_key": "ecommerce"
},
{
"key": "newsletter",
"body": {
"body": "Hello {name},\n\nHere is what is new at {company} this month: {news}.\n\nSee you soon.",
"subject": "News from {company} this month"
},
"kind": "email",
"title": "Monthly newsletter",
"module_key": "marketing"
},
{
"key": "offer",
"body": {
"body": "Hello {name},\n\n{offer_text}\n\nOffer ends {end_date}.",
"subject": "{offer_title} at {company}"
},
"kind": "email",
"title": "Seasonal offer",
"module_key": "marketing"
},
{
"key": "offer_sms",
"body": {
"body": "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."
},
"kind": "sms",
"title": "Offer text",
"module_key": "marketing"
},
{
"key": "quote_follow",
"body": {
"body": "Hello {name},\n\nI wanted to check whether you had any questions about quote {quote_no}. Happy to adjust it to fit what you need.",
"subject": "Any questions about your quote?"
},
"kind": "email",
"title": "Quote follow-up",
"module_key": "revenue"
},
{
"key": "quote_sent",
"body": {
"body": "Hello {name},\n\nThank you for asking. Your quote {quote_no} for {total} is attached and is valid until {valid_until}. Reply or click accept to go ahead.",
"subject": "Your quote from {company}"
},
"kind": "email",
"title": "Quote sent",
"module_key": "revenue"
},
{
"key": "confirmed",
"body": {
"body": "Hello {name},\n\nYour stay is booked for {date} at {time}. Add it to your calendar with the link below. To change it, use the same link.",
"subject": "Your stay is booked for {date}"
},
"kind": "email",
"title": "Booking confirmed",
"module_key": "scheduler"
},
{
"key": "no_show",
"body": {
"body": "Hello {name},\n\nWe had you booked for {time} today. Would you like to book another time?",
"subject": "We missed you today"
},
"kind": "email",
"title": "Missed booking",
"module_key": "scheduler"
},
{
"key": "recall",
"body": {
"body": "Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}",
"subject": "Time to book your next {service}"
},
"kind": "email",
"title": "Time to book again",
"module_key": "scheduler"
},
{
"key": "reminder",
"body": {
"body": "Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}",
"subject": "Reminder: {service} on {date}"
},
"kind": "email",
"title": "Appointment reminder email",
"module_key": "scheduler"
},
{
"key": "pack_message",
"body": {
"body": "{company}: we look forward to welcoming you on {date}. Check-in from {time}. Reply with your arrival time."
},
"kind": "sms",
"title": "Pre-arrival",
"module_key": "scheduler"
},
{
"key": "reminder_24h",
"body": {
"body": "Your table at {company} is booked for tomorrow at {time} for {party_size}. Reply C to confirm or R to change."
},
"kind": "sms",
"title": "Reservation reminder",
"module_key": "scheduler"
},
{
"key": "reminder_2h",
"body": {
"body": "See you at {time} today at {company}."
},
"kind": "sms",
"title": "Reminder 2 hours before",
"module_key": "scheduler"
}
]'::jsonb);
