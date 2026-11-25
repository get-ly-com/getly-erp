"""Rebuild in/<code>.json for hospitality_18.accommodation trades from the luxury_hotels input
plus the trade-specific rows returned by core.trade_written_input (diffed in SQL)."""
import json, os
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
P = 'hospitality_18.accommodation.'
lux = json.load(open(os.path.join(ROOT, 'in', P + 'luxury_hotels.json'), encoding='utf-8'))
LX = {(r['module_key'], r['kind'], r['key']): r for r in lux}


def send(key, label, fields):
    lines = '\n'.join(f'{a}: {{f:{b}}}' for a, b in fields)
    return {'key': key, 'body': {'body': f'Hello {{name}},\n\nHere are the details of your {label} with us:\n\n{lines}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{{company}}',
                                 'subject': f'Your {label} details from {{company}}'}, 'kind': 'email', 'title': f'Send: {label}', 'module_key': 'crm'}


def faq(replies):
    return {'key': 'trade_faq', 'body': {'replies': replies}, 'kind': 'canned', 'title': 'Answers to common questions', 'module_key': 'chat'}


def welcome(subject, intro, bullets):
    b = '\n'.join(f'- {x}' for x in bullets)
    return {'key': 'trade_welcome', 'body': {'body': f'Hello {{name}},\n\n{intro}\n\nWhat you get with us:\n{b}\n\nReply any time if you have a question.\n\n{{company}}', 'subject': subject},
            'kind': 'email', 'title': 'Welcome, in your words', 'module_key': 'crm'}


ECOM = [
    {'key': 'abandoned', 'body': {'body': 'Hello {name},\n\nYour basket is saved. Complete your stay here: {basket_link}', 'subject': 'You left something in your basket'}, 'kind': 'email', 'title': 'Left in basket', 'module_key': 'ecommerce'},
    {'key': 'order_confirm', 'body': {'body': 'Hello {name},\n\nThank you for your stay. We will tell you when it ships.', 'subject': 'Your stay {order_no} is confirmed'}, 'kind': 'email', 'title': 'Online Stay confirmed', 'module_key': 'ecommerce'},
    {'key': 'shipped', 'body': {'body': 'Hello {name},\n\nYour stay {order_no} has shipped. Track it here: {tracking_link}', 'subject': 'Your stay is on the way'}, 'kind': 'email', 'title': 'Stay shipped', 'module_key': 'ecommerce'},
]
PACK2 = {'key': 'pack_message', 'body': {'body': '{company}: we look forward to welcoming you on {date}. Check-in from {time}. Reply with your arrival time.'}, 'kind': 'sms', 'title': 'Pre-arrival', 'module_key': 'scheduler'}

T = {}
T['luxury_hotels'] = None
T['business_hotels'] = dict(ecom=False, faq=faq([
    "Is there a minimum number of nights? [Your minimum terms]. Many companies start with a trial rate before committing.",
    "Can we pay by invoice? Yes, subject to [your credit terms]. We set up a company account after approval.",
    "Can travellers change bookings late? [Your corporate cancellation terms], stated in the rate offer.",
    "Do you have meeting rooms? Yes, [your meeting room sizes]. Ask and we include them in the offer.",
    "How far are you from [your business district or airport]? [Your travel time and transport options]."]),
    sends=[send('send_corporate_guest_data_consent', 'corporate guest data consent', [('Guest or booker', 'person'), ('Consent for', 'purpose'), ('Captured via', 'captured_via'), ('Company account', 'company'), ('Consent date', 'consent_date'), ('Consent withdrawn', 'withdrawn'), ('Guests covered', 'guests_covered')]),
           send('send_corporate_rate_agreements', 'corporate rate agreements', [('Company name', 'company_name'), ('Valid until', 'valid_until'), ('Negotiated rate', 'negotiated_rate'), ('Room nights committed', 'room_nights_committed'), ('Room nights used', 'room_nights_used')]),
           send('send_executive_lounge_access', 'executive lounge access', [('Room number', 'room_number'), ('Access date', 'access_date'), ('Guests admitted', 'guests_admitted'), ('Breakfast served', 'breakfast_served')]),
           send('send_late_checkout_requests', 'late checkout requests', [('Room number', 'room_number'), ('Requested hour', 'requested_hour'), ('Fee charged', 'fee_charged'), ('Approved', 'approved')]),
           send('send_meeting_room_bookings', 'meeting room bookings', [('Room name', 'room_name'), ('Layout', 'layout'), ('Booking date', 'booking_date'), ('Attendees', 'attendees'), ('Av required', 'av_required')]),
           send('send_room_reservations', 'room reservations', [('Guest', 'guest'), ('Company', 'company'), ('Arrival', 'arrival'), ('Nights', 'nights'), ('Rate code', 'rate_code')])],
    welcome=welcome('Work trips that run on time, billed on one invoice', 'For companies sending staff to [your area] on a regular basis. Tell us your travel pattern and get a corporate rate, with no minimum commitment to start.', [
        'A room set up for work: Proper desk, good chair, strong Wi-Fi and quiet floors kept for business guests.',
        'One invoice per month: Stays are billed to your company account with each traveller and cost centre shown.',
        'Early breakfast, late check-in: Breakfast from [your time] and a desk that is staffed for late arrivals.',
        'Meeting rooms by the hour: Book a room for a client meeting or interviews right in the hotel.']))
T['boutique_hotels'] = dict(ecom=True, faq=faq([
    "Is the rate better than on booking sites? We offer a direct rate of [your direct-booking terms]. Ask with your dates and compare.",
    "What is your cancellation policy? [Your cancellation terms]. We state them clearly in the reply before you confirm.",
    "Is breakfast included? [Your breakfast terms]. We tell you in the quote what each rate includes.",
    "Do you have parking? [Your parking details]. Tell us if you are driving and we will include directions.",
    "Can I request a specific room? Yes. Name the room from the photos and we will hold it if it is free."]),
    sends=[send('send_guest_newsletter_consent', 'guest data and newsletter consent', [('Guest', 'person'), ('Consent for', 'purpose'), ('Captured via', 'captured_via'), ('Stay or booking reference', 'stay_reference'), ('Consent date', 'consent_date'), ('Consent withdrawn', 'withdrawn'), ('Guests covered', 'guests_covered')]),
           send('send_local_artisan_supplier_agreements', 'local artisan and supplier agreements', [('Supplier or maker', 'supplier'), ('Supplies', 'supplies'), ('Start date', 'start_date'), ('Review date', 'review_date'), ('Exclusive to the hotel', 'exclusive'), ('Annual spend', 'annual_value')]),
           send('send_local_experience_bookings', 'local experience bookings', [('Experience name', 'experience_name'), ('Experience date', 'experience_date'), ('Guests', 'guests'), ('Commission', 'commission'), ('Partner vendor', 'partner_vendor')]),
           send('send_lost_and_found', 'lost and found', [('Item', 'item_description'), ('Status', 'status'), ('Date found', 'found_date'), ('Estimated value', 'estimated_value'), ('Room', 'room')]),
           send('send_room_bookings', 'room bookings', [('Guest', 'guest'), ('Room', 'room_theme'), ('Arrival', 'arrival'), ('Nights', 'nights'), ('Channel', 'channel'), ('Occasion', 'occasion')])],
    welcome=welcome('A room you will remember, not one you forget by checkout', 'For travellers who want a stay with personality in [your area]. Send your dates and we reply with the rooms free and our direct rate, with no booking fee.', [
        'Pick the actual room: We tell you which room is free, its view, bed and bathroom, so you choose the one you like.',
        'A welcome that knows you: Tell us the occasion or your arrival time and we prepare the room and the welcome around it.',
        'Local tips from people who live here: We send our own short list of places to eat and walk near the hotel before you arrive.',
        'Direct rate, direct answers: You deal with the hotel itself, so changes and requests go to the people who make them happen.']))
T['resorts'] = dict(ecom=True, faq=faq([
    "Is it all-inclusive? [Your meal plan options]. The quote shows exactly what each includes.",
    "Is there a kids club? [Your kids club ages and hours].",
    "Do you need a deposit? [Your deposit and payment terms].",
    "What if we need to cancel? [Your cancellation policy], stated in the quote.",
    "Can you arrange airport transfers? Yes, [your transfer terms]."]),
    sends=[send('send_activity_bookings', 'activity bookings', [('Instructor', 'instructor'), ('Activity', 'activity'), ('Slot date', 'slot_date'), ('Participants', 'participants'), ('Paid', 'paid')]),
           send('send_all_inclusive_wristbands', 'all inclusive wristbands', [('Room number', 'room_number'), ('Band tier', 'band_tier'), ('Issued on', 'issued_on'), ('Bands issued', 'bands_issued')]),
           send('send_kids_club_parental_consent', 'kids club parental consent', [('Parent or guardian', 'person'), ('Consent for', 'purpose'), ('Captured via', 'captured_via'), ('Child name', 'child_name'), ('Allergies or medical notes', 'medical_notes'), ('Consent date', 'consent_date'), ('Consent withdrawn', 'withdrawn'), ('Children registered', 'children_registered')]),
           send('send_spa_bookings', 'spa bookings', [('Guest', 'guest'), ('Treatment', 'treatment'), ('Date', 'date'), ('Minutes', 'minutes'), ('Contraindications checked', 'contraindications')]),
           send('send_tour_operator_allotment_contracts', 'tour operator allotment contracts', [('Tour operator', 'tour_operator'), ('Season', 'season'), ('Rooms allocated', 'rooms_allocated'), ('Release period (days before arrival)', 'release_days'), ('Board basis', 'board_basis'), ('Contract value', 'contract_value'), ('Renewal date', 'renewal_date')]),
           send('send_villa_reservations', 'villa and room reservations', [('Guest', 'guest'), ('Villa or room', 'unit'), ('Arrival', 'arrival'), ('Nights', 'nights'), ('Board basis', 'board'), ('Transfer needed', 'transfer')])],
    welcome=welcome('A holiday where nobody has to plan anything', 'For families, couples and groups who want to arrive and relax at [your location]. Tell us who is coming and get a full quote, with meal plans explained upfront.', [
        'The right room for your group: We match room or villa layout to the exact ages and number of guests.',
        'Meal plan made clear: We show what each plan covers so there are no surprises at the bar.',
        'Something for every age: [Your kids club, pools, spa and activities], with times and any extra cost.',
        'Transfers sorted: Pick-up from [your airport] arranged with your booking.']))
T['motels'] = dict(ecom=True, faq=faq([
    "What if I arrive after midnight? [Your late arrival process]. Tell us your time in the form.",
    "Do you allow pets? [Your pet policy].",
    "Is there room for a truck or trailer? [Your large vehicle parking].",
    "How do I pay? [Your payment methods].",
    "Can I cancel if plans change? [Your cancellation terms]."]),
    sends=[send('send_damage_and_deposit_refunds', 'damage and deposit refunds', [('Guest', 'guest'), ('Unit', 'unit'), ('Date', 'date'), ('Damage found', 'damage'), ('Charge', 'charge'), ('Deposit refunded', 'refunded')]),
           send('send_guest_id_cctv_data_consent', 'guest id and cctv data retention', [('Guest', 'person'), ('Consent for', 'purpose'), ('Captured via', 'captured_via'), ('Retention period (days)', 'retention_days'), ('Consent date', 'consent_date'), ('Consent withdrawn', 'withdrawn'), ('Guests covered', 'guests_covered')]),
           send('send_room_reservations', 'room reservations', [('Guest', 'guest'), ('Arrival', 'arrival'), ('Nights', 'nights'), ('Vehicle plate', 'vehicle_plate'), ('Source', 'source')]),
           send('send_walk_in_check_ins', 'walk in check ins', [('Vehicle plate', 'vehicle_plate'), ('Unit number', 'unit_number'), ('Arrival date', 'arrival_date'), ('Nights', 'nights'), ('ID verified', 'id_verified')])],
    welcome=welcome('Pull in, park and sleep', 'For drivers on [your road or route] who need a clean room without detours. Send your night and arrival time and we hold a room, with late check-in available.', [
        'Park right outside: Your car stays in sight at your door. [Your space for trucks or trailers].',
        'Check in fast: Quick desk check-in, or [your after-hours key method] if you arrive late.',
        'A clean, simple room: Fresh linen, working shower, [your room basics such as fridge or microwave].',
        'Back on the road early: Coffee from [your time] and easy access back to [your road].']))
T['hostels'] = dict(ecom=True, faq=faq([
    "Are there female-only dorms? [Your dorm options]. Ask and we tell you what is free.",
    "Is linen included? [Your linen and towel terms].",
    "Do you take groups? Yes, [your group size limits and terms]. Add the group size in the form.",
    "Is there an age limit? [Your age policy].",
    "What time is check-in? [Your check-in and check-out times]. Late arrivals, tell us your time."]),
    sends=[send('send_bed_assignments', 'bed assignments', [('Dorm room', 'dorm_room'), ('Nights', 'nights'), ('Bed number', 'bed_number'), ('Locker assigned', 'locker_assigned'), ('Passport checked', 'passport_checked')]),
           send('send_bed_bookings', 'bed bookings', [('Guest', 'guest'), ('Arrival', 'arrival'), ('Nights', 'nights'), ('Dorm', 'dorm_type'), ('Channel', 'channel')]),
           send('send_guest_data_photo_consent', 'guest data and event photo consent', [('Guest', 'person'), ('Consent for', 'purpose'), ('Captured via', 'captured_via'), ('Nationality', 'nationality'), ('Consent date', 'consent_date'), ('Consent withdrawn', 'withdrawn'), ('Guests covered', 'guests_covered')]),
           send('send_locker_and_key_deposits', 'locker and key deposits', [('Locker number', 'locker_number'), ('Deposit amount', 'deposit_amount'), ('Deposit refunded', 'deposit_refunded'), ('Key returned', 'key_returned')]),
           send('send_pub_crawl_and_tour_sign_ups', 'pub crawl and tour sign ups', [('Event name', 'event_name'), ('Event date', 'event_date'), ('Participants', 'participants'), ('Fee collected', 'fee_collected')]),
           send('send_tour_and_crawl_partner_agreements', 'tour and pub crawl partner agreements', [('Partner', 'partner'), ('Activity', 'activity'), ('Commission terms', 'commission_terms'), ('Partner liability insurance seen', 'insurance_seen'), ('Start date', 'start_date'), ('Commission earned this year', 'annual_commission')])],
    welcome=welcome('A cheap bed you can actually sleep in', 'For backpackers and groups visiting [your area] on a budget. Send your dates and get dorm and private options, with the price per bed upfront.', [
        'Sleep properly: Bunks with [your bed features such as curtains, lights and sockets] and quiet hours at night.',
        'Your things stay safe: A locker for every bed and keycard access to the rooms.',
        'Meet people without trying: Common room, shared kitchen and [your social events] most nights.',
        'Price shown in full: We tell you what is included, linen and towels, before you book.']))
T['serviced_apartments'] = dict(ecom=True, faq=faq([
    "Is there a minimum stay? [Your minimum stay].",
    "Are utilities included? [Your utility and Wi-Fi terms].",
    "Is there a deposit? [Your deposit terms].",
    "Can my company pay? Yes, [your corporate billing options].",
    "Are pets allowed? [Your pet policy]."]),
    sends=[send('send_deposit_returns', 'deposit returns', [('Resident', 'resident'), ('Apartment', 'apartment'), ('Checkout', 'checkout'), ('Deductions', 'deductions'), ('Refund paid', 'refund'), ('Deduction reason', 'reason')]),
           send('send_long_stay_contracts', 'long stay contracts', [('Apartment number', 'apartment_number'), ('Start date', 'start_date'), ('Contract (months)', 'contract_months'), ('Monthly rate', 'monthly_rate'), ('Deposit held', 'deposit_held')]),
           send('send_resident_referencing_consent', 'resident data and referencing consent', [('Resident', 'person'), ('Consent for', 'purpose'), ('Captured via', 'captured_via'), ('Consent date', 'consent_date'), ('Consent withdrawn', 'withdrawn'), ('Residents covered', 'residents_covered')]),
           send('send_viewing_appointments', 'viewing appointments', [('Prospect', 'prospect'), ('Apartment', 'apartment'), ('Date', 'date'), ('Intended stay in months', 'stay_months'), ('Outcome', 'outcome')])],
    welcome=welcome('Live like a local for weeks, without signing a lease', 'For relocating staff, project teams and families between homes in [your area]. Tell us your dates and get a quote, with monthly rates and invoicing available.', [
        'A real home setup: Full kitchen, washer and separate living space in every apartment.',
        'Cleaning and linen handled: [Your cleaning frequency] cleaning and fresh linen included.',
        'Flexible length: Stay from [your minimum stay] and extend as plans change.',
        'Simple billing for companies: One invoice to your company with [your billing terms].']))
T['vacation_rentals'] = dict(ecom=True, faq=faq([
    "Is cleaning included? [Your cleaning terms]. It is shown in the full price.",
    "Is there a security deposit? [Your deposit terms].",
    "Can we bring pets? [Your pet policy per home].",
    "What is the minimum stay? [Your minimum nights by season].",
    "What is the cancellation policy? [Your cancellation terms], stated before you book."]),
    sends=[send('send_damage_claims', 'damage claims', [('Booking reference', 'booking_ref'), ('Status', 'status'), ('Claim date', 'claim_date'), ('Repair cost', 'repair_cost'), ('Deducted from deposit', 'deducted_from_deposit'), ('Damage', 'damage_description')]),
           send('send_guest_bookings', 'guest bookings', [('Lead guest', 'guest'), ('Property', 'property'), ('Check in', 'checkin'), ('Nights', 'nights'), ('Guests', 'guests'), ('Channel', 'channel')]),
           send('send_guest_id_data_consent', 'guest id and data consent', [('Lead guest', 'person'), ('Consent for', 'purpose'), ('Captured via', 'captured_via'), ('Consent date', 'consent_date'), ('Consent withdrawn', 'withdrawn'), ('Guests covered', 'guests_covered')]),
           send('send_owner_management_agreements', 'owner management agreements', [('Property owner', 'owner'), ('Property', 'property'), ('Service level', 'service_level'), ('Commission terms', 'commission_terms'), ('Start date', 'start_date'), ('Notice period (weeks)', 'notice_period'), ('Annual guaranteed rent', 'guaranteed_rent')]),
           send('send_security_deposit_holds', 'security deposit holds', [('Booking reference', 'booking_reference'), ('Deposit amount', 'deposit_amount'), ('Amount released', 'amount_released'), ('Damage claim', 'damage_claim')])],
    welcome=welcome('A whole home for your group, without nasty surprises', 'For families and friends renting in [your area]. Send your dates and group size and we reply with homes that fit and the full price, fees included.', [
        'Homes we look after ourselves: We manage and inspect every home, so the photos and the house match.',
        'Full price upfront: Cleaning, linen and any taxes shown in one total before you book.',
        'A local contact during your stay: Call or message [your contact hours] if anything needs fixing.',
        'Easy arrival: Clear directions and [your key or code method] sent before you travel.']))
T['guesthouses'] = dict(ecom=True, faq=faq([
    "How much per night? [Your nightly rates]. We confirm the exact price for your dates in the reply.",
    "Is breakfast included? [Your breakfast terms].",
    "Is there parking? [Your parking details].",
    "Can I cancel? [Your cancellation terms], stated before you confirm.",
    "Are rooms en suite? [Your room bathroom details]. We say which room has what."]),
    sends=[send('send_breakfast_covers', 'breakfast covers', [('Room number', 'room_number'), ('Dietary', 'dietary'), ('Served on', 'served_on'), ('Covers', 'covers')]),
           send('send_guest_registration_card', 'guest registration card', [('Guest name', 'guest_name'), ('ID number', 'id_number'), ('Arrival date', 'arrival_date'), ('Nights', 'nights'), ('Nationality', 'nationality')]),
           send('send_guest_registration_data_consent', 'guest registration data consent', [('Guest', 'person'), ('Consent for', 'purpose'), ('Captured via', 'captured_via'), ('Registration card retained (months)', 'registration_card_kept'), ('Nationality', 'nationality'), ('Consent date', 'consent_date'), ('Consent withdrawn', 'withdrawn'), ('Guests covered', 'guests_covered')]),
           send('send_laundry_service', 'laundry service', [('Room number', 'room_number'), ('Service', 'service'), ('Pieces', 'pieces'), ('Charge amount', 'charge'), ('Returned', 'returned')]),
           send('send_room_bookings', 'room bookings', [('Guest', 'guest'), ('Room', 'room'), ('Arrival', 'arrival'), ('Nights', 'nights'), ('Breakfast included', 'breakfast')])],
    welcome=welcome('A clean room and a friendly host, at a fair price', 'For travellers who want a home feel in [your area] instead of a big hotel. Send your dates and we reply personally, with no booking fee.', [
        'A host you can reach: We live on site or nearby, so questions get an answer the same day.',
        'Breakfast made in the house: [Your breakfast style], served at a table where you can plan your day.',
        'Tips for the town: Where to eat, park and walk, from people who live here.',
        'Flexible arrival: Tell us your time and we arrange key handover around it.']))
T['eco_lodges'] = dict(ecom=True, faq=faq([
    "Is there electricity and Wi-Fi? [Your power and connectivity details]. We tell you honestly what to expect.",
    "How do we get there? [Your access route and transfer options]. We send directions with the reply.",
    "Are meals included? [Your meal terms]. Tell us any diet needs and we plan for them.",
    "Is it suitable for children? [Your age policy and family options].",
    "What if weather closes the road? [Your weather and rebooking policy], stated before you confirm."]),
    sends=[send('send_conservancy_lease_agreements', 'conservancy and community leases', [('Conservancy or community trust', 'counterparty'), ('Agreement', 'agreement_type'), ('Start date', 'start_date'), ('End date', 'end_date'), ('Obligations (jobs, levies, anti poaching support)', 'obligations'), ('Annual fee', 'annual_fee')]),
           send('send_conservation_fee_collection', 'conservation fee collection', [('Booking reference', 'booking_reference'), ('Guests', 'guests'), ('Fee amount', 'fee_amount'), ('Paid', 'paid')]),
           send('send_guest_community_visit_consent', 'guest data and community visit consent', [('Guest', 'person'), ('Consent for', 'purpose'), ('Captured via', 'captured_via'), ('Community or village visited', 'community_visited'), ('Consent date', 'consent_date'), ('Consent withdrawn', 'withdrawn'), ('Guests covered', 'guests_covered')]),
           send('send_guided_nature_walks', 'guided nature walks', [('Trail name', 'trail_name'), ('Guide', 'guide'), ('Walk date', 'walk_date'), ('Guests', 'guests'), ('Wildlife sighted', 'wildlife_sighted')]),
           send('send_lodge_bookings', 'lodge bookings', [('Guest', 'guest'), ('Cabin or tent', 'cabin'), ('Arrival', 'arrival'), ('Nights', 'nights'), ('Dietary needs', 'diet'), ('Transfer needed', 'transfer')])],
    welcome=welcome('Wake up in the wild without leaving a mess behind', 'For travellers who want quiet nature and a light footprint in [your setting]. Send your dates and get cabin options, with clear directions to reach us.', [
        'You see how it runs: We explain our power, water and waste set-up in plain words: [your approach].',
        'Food from nearby: Meals use produce from [your local suppliers or garden] where the season allows.',
        'Guided time outside: Walks and activities led by [your local guides], timed for wildlife and weather.',
        'No guessing on arrival: You get road conditions, transfer options and a packing list before you travel.']))

HEAD = ['invoice_sent', 'receipt', 'reminder_1', 'reminder_2', 'reminder_final', 'common']
MID = ['auto_reply', 'renewal_due', 'birthday', 'review_ask']
TAIL1 = ['thank_you']
TAIL2 = ['welcome', 'win_back', 'thank_you_sms', 'first_touch', 'follow_up']
TAIL3 = ['newsletter', 'offer', 'offer_sms', 'quote_follow', 'quote_sent', 'confirmed', 'no_show', 'recall', 'reminder']
BYKEY = {r['key']: r for r in lux}


def build(t):
    s = T[t]
    rows = [BYKEY[k] for k in HEAD] + [s['faq']] + [BYKEY[k] for k in MID] + s['sends'] + [BYKEY['thank_you'], s['welcome']] + [BYKEY[k] for k in TAIL2]
    if s['ecom']: rows += ECOM
    rows += [BYKEY[k] for k in TAIL3]
    rows += [PACK2 if s['ecom'] else BYKEY['pack_message'], BYKEY['reminder_24h'], BYKEY['reminder_2h']]
    return rows


if __name__ == '__main__':
    for t in T:
        if T[t] is None: continue
        rows = build(t)
        with open(os.path.join(ROOT, 'in', P + t + '.json'), 'w', encoding='utf-8') as f:
            json.dump(rows, f, ensure_ascii=False)
        print(t, len(rows))
