#!/usr/bin/env python3
"""Write templates for entertainment_recreation and compliance_technology trades."""
import json
import os

HERE = os.path.dirname(os.path.abspath(__file__))

# Template customizations per trade
CUSTOMIZATIONS = {
    'hospitality_18.entertainment_recreation.gaming_centers': {
        'context': 'gaming center',
        'templates': {
            'invoice_sent': {
                'body': 'Hello {name},\n\nPlease find invoice {invoice_no} for {total}, due on {due_date}.\nPayment secures your account. Pay online via our portal.\n\nThank you for playing at {company}.',
                'subject': 'Gaming account invoice {invoice_no}'
            },
            'receipt': {
                'body': 'Hello {name},\n\nWe received {amount} on {date} against invoice {invoice_no}. Your account balance is {balance}.',
                'subject': 'Payment confirmed'
            },
            'reminder_1': {
                'body': 'Hello {name},\n\nReminder: Invoice {invoice_no} for {total} is due on {due_date}. Keep your gaming account current.',
                'subject': 'Account balance due'
            },
            'late_notice': {
                'body': 'Dear {name},\n\nInvoice {invoice_no} for {total} is {days_overdue} days overdue. Your gaming privileges are on hold. Please settle by {due_date_new}.',
                'subject': 'Account suspended - payment required'
            },
            'booking_confirmation': {
                'body': 'Hi {name},\n\nYour gaming session is confirmed for {check_in} to {check_out}. Arena: {room_type}. Rate: {room_rate}.',
                'subject': 'Gaming session confirmed'
            },
            'booking_reminder': {
                'body': 'Hello {name},\n\nYour gaming session at {company} begins on {check_in}. Arrive by {earliest_time}.',
                'subject': 'Session reminder'
            },
            'cancellation': {
                'body': 'Your gaming session {booking_ref} has been cancelled. Refund of {refund_amount} will be issued.',
                'subject': 'Session cancelled'
            },
            'feedback': {
                'body': 'Hi {name},\n\nHow was your gaming experience? Help us improve by rating your time at {company}.',
                'subject': 'Rate your gaming experience'
            }
        }
    },
    'hospitality_18.entertainment_recreation.bowling_centers': {
        'context': 'bowling center',
        'templates': {
            'invoice_sent': {
                'body': 'Hello {name},\n\nInvoice {invoice_no} for {total} is ready. Due date: {due_date}. Online payment available.\n\nThank you for bowling at {company}.',
                'subject': 'Bowling invoice {invoice_no}'
            },
            'receipt': {
                'body': 'Thank you, {name}! We received {amount} on {date} for invoice {invoice_no}. Balance: {balance}.',
                'subject': 'Payment received'
            },
            'reminder_1': {
                'body': 'Hi {name},\n\nQuick reminder: Invoice {invoice_no} for {total} is due on {due_date}. Keep bowling with {company}.',
                'subject': 'Invoice due soon'
            },
            'late_notice': {
                'body': 'Dear {name},\n\nYour invoice {invoice_no} for {total} is {days_overdue} days overdue. Please pay by {due_date_new} to restore your account.',
                'subject': 'Payment overdue'
            },
            'booking_confirmation': {
                'body': 'Hi {name},\n\nYour bowling session is booked!\nDate & Time: {check_in} to {check_out}\nLanes: {room_type}\nRate: {room_rate}\n\nSee you at {company}!',
                'subject': 'Bowling reservation confirmed'
            },
            'booking_reminder': {
                'body': 'Hello {name},\n\nReminder: Your lanes at {company} are reserved for {check_in}. Arrive early to warm up.',
                'subject': 'Your bowling session starts soon'
            },
            'cancellation': {
                'body': 'Your bowling reservation {booking_ref} has been cancelled. Refund of {refund_amount} will be processed.',
                'subject': 'Bowling session cancelled'
            },
            'feedback': {
                'body': 'Hi {name},\n\nThanks for bowling with us! Rate your experience to help us spare no effort on improvements.',
                'subject': 'Tell us about your bowling night'
            }
        }
    },
    'hospitality_18.entertainment_recreation.cinemas': {
        'context': 'cinema',
        'templates': {
            'invoice_sent': {
                'body': 'Hello {name},\n\nInvoice {invoice_no} for {total} is due on {due_date}. Payment secures your corporate account.\n\nThank you,\n{company}',
                'subject': 'Cinema account invoice {invoice_no}'
            },
            'receipt': {
                'body': 'Hello {name},\n\nPayment confirmed! Amount: {amount} on {date}. Invoice: {invoice_no}. Balance: {balance}.',
                'subject': 'Thank you, payment received'
            },
            'reminder_1': {
                'body': 'Hello {name},\n\nReminder: Invoice {invoice_no} for {total} is due on {due_date}. Keep enjoying premium screenings.',
                'subject': 'Account balance reminder'
            },
            'late_notice': {
                'body': 'Dear {name},\n\nInvoice {invoice_no} for {total} is {days_overdue} days overdue. Please settle by {due_date_new}.',
                'subject': 'Invoice overdue'
            },
            'booking_confirmation': {
                'body': 'Hi {name},\n\nYour screening is booked!\nShowtime: {check_in} to {check_out}\nScreen: {room_type}\nRate per ticket: {room_rate}\n\nEnjoy the movie at {company}!',
                'subject': 'Ticket reservation confirmed'
            },
            'booking_reminder': {
                'body': 'Hello {name},\n\nReminder: Your screening begins at {check_in}. Arrive early for best seating.',
                'subject': 'Your movie starts soon'
            },
            'cancellation': {
                'body': 'Your booking {booking_ref} has been cancelled. Refund of {refund_amount} will be refunded.',
                'subject': 'Ticket booking cancelled'
            },
            'feedback': {
                'body': 'Hi {name},\n\nHow was your cinema experience? Rate your screening to help us curate better shows.',
                'subject': 'Tell us about your movie'
            }
        }
    },
    'hospitality_18.entertainment_recreation.sports_facilities': {
        'context': 'sports facility',
        'templates': {
            'invoice_sent': {
                'body': 'Hello {name},\n\nInvoice {invoice_no} for {total} is due on {due_date}. Keep your membership current with online payment.\n\nThank you,\n{company}',
                'subject': 'Membership invoice {invoice_no}'
            },
            'receipt': {
                'body': 'Hello {name},\n\nPayment received! Amount: {amount}, Date: {date}, Invoice: {invoice_no}. Balance: {balance}.',
                'subject': 'Payment confirmed'
            },
            'reminder_1': {
                'body': 'Hi {name},\n\nReminder: Invoice {invoice_no} for {total} is due on {due_date}. Stay active with {company}.',
                'subject': 'Membership payment due'
            },
            'late_notice': {
                'body': 'Dear {name},\n\nYour membership invoice {invoice_no} for {total} is {days_overdue} days overdue. Access restricted. Pay by {due_date_new}.',
                'subject': 'Membership suspended'
            },
            'booking_confirmation': {
                'body': 'Hi {name},\n\nYour court is reserved!\nTime: {check_in} to {check_out}\nFacility: {room_type}\nRate: {room_rate} per hour\n\nLet\'s play!',
                'subject': 'Court booking confirmed'
            },
            'booking_reminder': {
                'body': 'Hello {name},\n\nYour facility booking begins at {check_in} at {company}. Check in {earliest_time} minutes early.',
                'subject': 'Your facility time approaching'
            },
            'cancellation': {
                'body': 'Your facility reservation {booking_ref} has been cancelled. Refund of {refund_amount} will be issued.',
                'subject': 'Booking cancelled'
            },
            'feedback': {
                'body': 'Hi {name},\n\nThank you for using {company}. Rate your sports experience to help us serve you better.',
                'subject': 'How was your time at our facility?'
            }
        }
    },
    'hospitality_18.entertainment_recreation.recreation_centers': {
        'context': 'recreation center',
        'templates': {
            'invoice_sent': {
                'body': 'Hello {name},\n\nInvoice {invoice_no} for {total} is ready. Due date: {due_date}. Online payment available.\n\nThank you for choosing {company}.',
                'subject': 'Recreation center invoice {invoice_no}'
            },
            'receipt': {
                'body': 'Thank you, {name}! We received {amount} on {date} against invoice {invoice_no}. Balance: {balance}.',
                'subject': 'Payment confirmed'
            },
            'reminder_1': {
                'body': 'Hi {name},\n\nFriendly reminder: Invoice {invoice_no} for {total} is due on {due_date}. Enjoy more activities at {company}.',
                'subject': 'Account reminder'
            },
            'late_notice': {
                'body': 'Dear {name},\n\nInvoice {invoice_no} for {total} is {days_overdue} days overdue. Please pay by {due_date_new} to continue access.',
                'subject': 'Payment overdue'
            },
            'booking_confirmation': {
                'body': 'Hi {name},\n\nYour activity is booked!\nDate: {check_in} to {check_out}\nActivity: {room_type}\nRate: {room_rate}\n\nHave fun at {company}!',
                'subject': 'Activity reservation confirmed'
            },
            'booking_reminder': {
                'body': 'Hello {name},\n\nReminder: Your activity starts on {check_in} at {company}. Arrive by {earliest_time}.',
                'subject': 'Your activity starts soon'
            },
            'cancellation': {
                'body': 'Your activity booking {booking_ref} has been cancelled. Refund of {refund_amount} will be processed.',
                'subject': 'Booking cancelled'
            },
            'feedback': {
                'body': 'Hi {name},\n\nHow was your activity? Share your feedback to help us create better experiences.',
                'subject': 'Tell us about your activity'
            }
        }
    },
    'hospitality_18.entertainment_recreation.outdoor_activities': {
        'context': 'outdoor activities operator',
        'templates': {
            'invoice_sent': {
                'body': 'Hello {name},\n\nInvoice {invoice_no} for {total} attached. Payment due: {due_date}. Online payment available.\n\nThank you,\n{company}',
                'subject': 'Adventure invoice {invoice_no}'
            },
            'receipt': {
                'body': 'Thank you, {name}! Payment of {amount} received on {date}. Invoice: {invoice_no}. Balance: {balance}.',
                'subject': 'Payment confirmed'
            },
            'reminder_1': {
                'body': 'Hello {name},\n\nReminder: Invoice {invoice_no} for {total} is due on {due_date}. Keep your adventure plans on track.',
                'subject': 'Invoice reminder'
            },
            'late_notice': {
                'body': 'Dear {name},\n\nInvoice {invoice_no} for {total} is {days_overdue} days overdue. Please settle by {due_date_new}.',
                'subject': 'Payment overdue'
            },
            'booking_confirmation': {
                'body': 'Hi {name},\n\nYour adventure is booked!\nDate: {check_in} to {check_out}\nActivity: {room_type}\nRate: {room_rate} per person\n\nGet ready for adventure at {company}!',
                'subject': 'Adventure booking confirmed'
            },
            'booking_reminder': {
                'body': 'Hello {name},\n\nYour adventure begins on {check_in}. Meet us at {earliest_time}. Bring your gear!',
                'subject': 'Your adventure awaits'
            },
            'cancellation': {
                'body': 'Your adventure {booking_ref} has been cancelled. Refund of {refund_amount} will be issued.',
                'subject': 'Booking cancelled'
            },
            'feedback': {
                'body': 'Hi {name},\n\nThank you for your adventure with {company}. Share your experience to inspire future adventurers.',
                'subject': 'Tell us about your adventure'
            }
        }
    },
    'hospitality_18.entertainment_recreation.event_venues': {
        'context': 'event venue',
        'templates': {
            'invoice_sent': {
                'body': 'Hello {name},\n\nInvoice {invoice_no} for {total} is due on {due_date}. Payment secures your venue booking.\n\nThank you,\n{company}',
                'subject': 'Event venue invoice {invoice_no}'
            },
            'receipt': {
                'body': 'Hello {name},\n\nPayment confirmed! Amount: {amount}, Date: {date}, Invoice: {invoice_no}. Balance: {balance}.',
                'subject': 'Payment received'
            },
            'reminder_1': {
                'body': 'Hello {name},\n\nReminder: Invoice {invoice_no} for {total} is due on {due_date}. Confirm your event details.',
                'subject': 'Invoice reminder'
            },
            'late_notice': {
                'body': 'Dear {name},\n\nInvoice {invoice_no} for {total} is {days_overdue} days overdue. Please settle by {due_date_new}.',
                'subject': 'Payment overdue'
            },
            'booking_confirmation': {
                'body': 'Hi {name},\n\nYour event is confirmed!\nDate: {check_in} to {check_out}\nVenue: {room_type}\nRate: {room_rate}\n\nWe cannot wait to host your event at {company}!',
                'subject': 'Event booking confirmed'
            },
            'booking_reminder': {
                'body': 'Hello {name},\n\nYour event at {company} begins on {check_in}. Setup starts at {earliest_time}.',
                'subject': 'Your event is coming up'
            },
            'cancellation': {
                'body': 'Your event booking {booking_ref} has been cancelled. Refund of {refund_amount} will be processed.',
                'subject': 'Event booking cancelled'
            },
            'feedback': {
                'body': 'Hi {name},\n\nThank you for hosting your event at {company}. Please share feedback about your experience.',
                'subject': 'Tell us about your event'
            }
        }
    },
    'hospitality_18.entertainment_recreation.parking_facilities': {
        'context': 'parking facility',
        'templates': {
            'invoice_sent': {
                'body': 'Hello {name},\n\nInvoice {invoice_no} for {total} is due on {due_date}. Payment keeps your account active.\n\nThank you,\n{company}',
                'subject': 'Parking invoice {invoice_no}'
            },
            'receipt': {
                'body': 'Hello {name},\n\nPayment received! Amount: {amount}, Date: {date}, Invoice: {invoice_no}. Balance: {balance}.',
                'subject': 'Payment confirmed'
            },
            'reminder_1': {
                'body': 'Hi {name},\n\nReminder: Invoice {invoice_no} for {total} is due on {due_date}. Keep your parking account current.',
                'subject': 'Parking invoice due'
            },
            'late_notice': {
                'body': 'Dear {name},\n\nInvoice {invoice_no} for {total} is {days_overdue} days overdue. Access restricted. Pay by {due_date_new}.',
                'subject': 'Account suspended'
            },
            'booking_confirmation': {
                'body': 'Hi {name},\n\nYour parking space is reserved!\nDate: {check_in} to {check_out}\nLocation: {room_type}\nRate: {room_rate}\n\nSecure parking at {company}.',
                'subject': 'Parking space confirmed'
            },
            'booking_reminder': {
                'body': 'Hello {name},\n\nYour parking reservation begins on {check_in} at {company}. Access code sent separately.',
                'subject': 'Parking space reminder'
            },
            'cancellation': {
                'body': 'Your parking reservation {booking_ref} has been cancelled. Refund of {refund_amount} will be issued.',
                'subject': 'Parking cancelled'
            },
            'feedback': {
                'body': 'Hi {name},\n\nHow was your parking experience? Help us maintain the highest standards of service.',
                'subject': 'Rate your parking experience'
            }
        }
    },
    'legal_25.compliance_technology.governance_risk_and_compliance_software': {
        'context': 'governance, risk, and compliance software',
        'templates': {
            'invoice_sent': {
                'body': 'Hello {name},\n\nInvoice {invoice_no} for {total} attached. Due date: {due_date}. Payment secures continued compliance monitoring.\n\nThank you,\n{company}',
                'subject': 'GRC software license invoice {invoice_no}'
            },
            'receipt': {
                'body': 'Hello {name},\n\nPayment confirmed. Amount: {amount}, Date: {date}, Invoice: {invoice_no}. Balance: {balance}.',
                'subject': 'License payment received'
            },
            'reminder_1': {
                'body': 'Hello {name},\n\nReminder: Invoice {invoice_no} for {total} is due on {due_date}. Maintain your compliance framework.',
                'subject': 'License fee due'
            },
            'late_notice': {
                'body': 'Dear {name},\n\nInvoice {invoice_no} for {total} is {days_overdue} days overdue. Access will be restricted. Pay by {due_date_new}.',
                'subject': 'License fee overdue'
            },
            'booking_confirmation': {
                'body': 'Hi {name},\n\nYour compliance audit is scheduled!\nDate: {check_in} to {check_out}\nScope: {room_type}\nRate: {room_rate}\n\n{company} will ensure your systems meet all regulations.',
                'subject': 'Compliance audit confirmed'
            },
            'booking_reminder': {
                'body': 'Hello {name},\n\nYour audit begins on {check_in}. Ensure all documentation is ready.',
                'subject': 'Audit preparation reminder'
            },
            'cancellation': {
                'body': 'Your audit {booking_ref} has been rescheduled. Refund of {refund_amount} will be processed.',
                'subject': 'Audit rescheduled'
            },
            'feedback': {
                'body': 'Hi {name},\n\nThank you for using {company} for compliance. Please rate our GRC services and framework guidance.',
                'subject': 'Tell us about your GRC experience'
            }
        }
    },
    'legal_25.compliance_technology.legal_technology': {
        'context': 'legal technology provider',
        'templates': {
            'invoice_sent': {
                'body': 'Hello {name},\n\nInvoice {invoice_no} for {total} is ready. Due date: {due_date}. Payment via our secure portal.\n\nThank you,\n{company}',
                'subject': 'Legal tech subscription invoice {invoice_no}'
            },
            'receipt': {
                'body': 'Hello {name},\n\nPayment received! Amount: {amount}, Date: {date}, Invoice: {invoice_no}. Balance: {balance}.',
                'subject': 'License payment confirmed'
            },
            'reminder_1': {
                'body': 'Hello {name},\n\nReminder: Invoice {invoice_no} for {total} is due on {due_date}. Continue streamlining your legal operations.',
                'subject': 'Subscription payment due'
            },
            'late_notice': {
                'body': 'Dear {name},\n\nInvoice {invoice_no} for {total} is {days_overdue} days overdue. Your legal tech access will suspend. Pay by {due_date_new}.',
                'subject': 'Subscription payment overdue'
            },
            'booking_confirmation': {
                'body': 'Hi {name},\n\nYour legal consultation is confirmed!\nDate: {check_in} to {check_out}\nSpecialty: {room_type}\nRate: {room_rate}\n\n{company} ensures your legal matters are handled expertly.',
                'subject': 'Legal consultation booked'
            },
            'booking_reminder': {
                'body': 'Hello {name},\n\nYour consultation begins on {check_in}. Prepare your documents and questions.',
                'subject': 'Consultation reminder'
            },
            'cancellation': {
                'body': 'Your legal consultation {booking_ref} has been cancelled. Refund of {refund_amount} will be issued.',
                'subject': 'Consultation cancelled'
            },
            'feedback': {
                'body': 'Hi {name},\n\nThank you for using {company} for your legal tech needs. Please share your feedback on our platform.',
                'subject': 'Tell us about your legal tech experience'
            }
        }
    },
    'legal_25.compliance_technology.electronic_discovery': {
        'context': 'e-discovery service',
        'templates': {
            'invoice_sent': {
                'body': 'Hello {name},\n\nInvoice {invoice_no} for {total} attached. Due date: {due_date}. Payment secures your e-discovery case.\n\nThank you,\n{company}',
                'subject': 'E-discovery case invoice {invoice_no}'
            },
            'receipt': {
                'body': 'Hello {name},\n\nPayment received. Amount: {amount}, Date: {date}, Invoice: {invoice_no}. Balance: {balance}.',
                'subject': 'Case payment received'
            },
            'reminder_1': {
                'body': 'Hello {name},\n\nReminder: Invoice {invoice_no} for {total} is due on {due_date}. Maintain your discovery case progress.',
                'subject': 'Case fee reminder'
            },
            'late_notice': {
                'body': 'Dear {name},\n\nInvoice {invoice_no} for {total} is {days_overdue} days overdue. Case access restricted. Pay by {due_date_new}.',
                'subject': 'Case fee overdue'
            },
            'booking_confirmation': {
                'body': 'Hi {name},\n\nYour e-discovery project is confirmed!\nStart date: {check_in}\nCompletion date: {check_out}\nScope: {room_type}\nRate: {room_rate}\n\n{company} will handle all discovery needs.',
                'subject': 'Discovery project confirmed'
            },
            'booking_reminder': {
                'body': 'Hello {name},\n\nYour e-discovery project begins on {check_in}. Submit all materials and custodian lists.',
                'subject': 'Project start preparation'
            },
            'cancellation': {
                'body': 'Your discovery project {booking_ref} has been cancelled. Refund of {refund_amount} will be processed.',
                'subject': 'Project cancelled'
            },
            'feedback': {
                'body': 'Hi {name},\n\nThank you for choosing {company} for your e-discovery needs. Please rate our discovery and case management services.',
                'subject': 'Tell us about your discovery experience'
            }
        }
    }
}

def write_templates(code, customization):
    """Read input, customize templates, and write output."""
    in_file = os.path.join(HERE, 'in', code + '.json')
    out_file = os.path.join(HERE, 'out', code + '.json')

    # Read input templates
    with open(in_file, 'r', encoding='utf-8') as f:
        templates = json.load(f)

    # Map template keys to customization keys
    key_map = {
        'invoice_sent': 'invoice_sent',
        'receipt': 'receipt',
        'reminder_1': 'reminder_1',
        'late_notice': 'late_notice',
        'booking_confirmation': 'booking_confirmation',
        'booking_reminder': 'booking_reminder',
        'cancellation': 'cancellation',
        'feedback_request': 'feedback'
    }

    # Apply customizations
    custom_texts = customization.get('templates', {})
    for template in templates:
        key = template.get('key')
        if key in key_map and key_map[key] in custom_texts:
            custom = custom_texts[key_map[key]]
            if 'body' in custom:
                template['body']['body'] = custom['body']
            if 'subject' in custom:
                template['body']['subject'] = custom['subject']

    # Write output
    with open(out_file, 'w', encoding='utf-8') as f:
        json.dump(templates, f, indent=1, ensure_ascii=False)

    print(f'{code}: {len(templates)} templates written')

if __name__ == '__main__':
    for code, customization in sorted(CUSTOMIZATIONS.items()):
        try:
            write_templates(code, customization)
        except Exception as e:
            print(f'{code}: ERROR - {e}')
