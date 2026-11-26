V = dict(
    job='customs entry', jobs='customs entries', client='importer', clients='importers and exporters',
    ref='entry number or bill of lading', inv_cover='our clearance fee and any duties and VAT we paid on your behalf',
    pause_what='lodging new declarations for you', check_what='the entry status with customs',
    team='customs team', agreement='brokerage agreement', change_what='shipping volumes, ports or commodity codes',
    thanks_line='We hope the goods cleared and released as you needed.',
    welcome_line='Send us your commercial invoice, packing list and transport document for each shipment, and we will tell you if anything else is needed before the goods arrive.',
    win_what='a customs entry', win_line='Rules and tariff codes change often, so it is worth a quick check before your next shipment lands.',
    pitch_line='prepares and lodges customs declarations for importers and exporters, and checks commodity codes before goods ship.',
    follow_what='your customs clearance', delivery='cleared consignment', news_subject='Customs news',
    quote_vars='goods, volumes or ports', quote_line='It shows our clearance fee separately from the duties and taxes set by the authorities.',
    booking='clearance appointment', remind_line='Please have the shipping documents ready.',
    two_h_line='Please have your shipping documents to hand.',
    pack_line='We will start the entry before it arrives.',
)

FOOT = '\n\nIf anything here is wrong, reply to this email and we will correct it.\n\n{company}'
O = {
    'trade_faq': ('Answers to common questions', {'replies': [
        'How much does clearance cost? Our fee depends on the entry type and the goods. Duties and VAT are set by the authorities. Your quote shows both separately.',
        'Can you tell me the duty rate? We can share general guidance on the likely code and rate. A binding ruling can only come from the customs authority.',
        'What happens if customs hold my goods? We find out why they were held and tell you exactly what is needed to release them.',
        'Do I need an importer number? In most cases yes. We will tell you what applies in [your country] and how to get one.',
        'Which ports and borders do you cover? We clear goods at [your ports and borders].']}),
    'send_brokerage_service_agreements': ('Send: brokerage service agreement', {
        'subject': 'Your brokerage agreement with {company}',
        'body': 'Hello {name},\n\nHere is a summary of your customs brokerage agreement with us:\n\nClient: {f:counterparty}\nContract: {f:contract}\nAnnual value: {f:annual_value}\nStart date: {f:starts_on}\nExpiry date: {f:expires_on}\nTermination notice: {f:termination_notice}\nAuto renews: {f:auto_renews}\nService levels: {f:service_levels}' + FOOT}),
    'send_client_data_and_authority_consents': ('Send: data and authority consent', {
        'subject': 'Your consent to act with customs, from {company}',
        'body': 'Hello {name},\n\nThis is the consent we hold that lets us act for you with customs and handle your data:\n\nClient: {f:subject_name}\nRecord type: {f:record_type}\nDate received: {f:received_on}\nOutcome: {f:outcome}\nPeople covered: {f:people_covered}\nCaptured by: {f:captured_by}\nRenew by: {f:renew_by}' + FOOT}),
    'send_client_powers_of_attorney': ('Send: power of attorney', {
        'subject': 'Your customs power of attorney on file at {company}',
        'body': 'Hello {name},\n\nThis is the power of attorney we hold so we can lodge declarations in your name:\n\nImporter: {f:holder_name}\nDocument type: {f:document_type}\nIssued on: {f:issued_on}\nExpires on: {f:expires_on}\nCopies held: {f:copies_held}\nVerified: {f:verified}\n\nPlease send a new one before the expiry date so your entries are not delayed.' + FOOT}),
    'send_customs_declarations': ('Send: customs declaration', {
        'subject': 'Customs entry {f:entry_number} from {company}',
        'body': 'Hello {name},\n\nHere are the details of the customs declaration we lodged for you:\n\nEntry number: {f:entry_number}\nHS code: {f:hs_code}\nLane: {f:lane}\nCustoms value: {f:customs_value}\nDuty paid: {f:duty_paid}\nVAT paid: {f:vat_paid}\n\nPlease keep this with your import records.' + FOOT}),
    'send_duty_drawback_claims': ('Send: duty drawback claim', {
        'subject': 'Duty drawback claim {f:claim_number} from {company}',
        'body': 'Hello {name},\n\nHere is where your duty drawback claim stands:\n\nClaim number: {f:claim_number}\nExport entry: {f:export_entry}\nSubmitted on: {f:submitted_on}\nDuty reclaimed: {f:duty_reclaimed}\nApproved: {f:approved}\n\nWe will tell you as soon as customs make a decision.' + FOOT}),
    'trade_welcome': ('Welcome, in your words', {
        'subject': 'Your goods cleared, without the paperwork headache',
        'body': 'Hello {name},\n\nWe work with importers and exporters who want declarations right the first time. Tell us what you are shipping and we will tell you what is needed.\n\nWhat you get with us:\n- Commodity codes checked before you ship.\n- A document list for each shipment, so you know what is needed before the goods arrive.\n- Duty and tax estimates up front, so your finance team is not surprised.\n- Declarations lodged by our customs team, [your qualifications].\n\nReply any time with a question.\n\n{company}'}),
}
