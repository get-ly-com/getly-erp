#!/usr/bin/env python3
"""
Generate marketplace & gig economy templates: 50 trades × 9 templates = 450 total.
Covers: Freelancing, Services, Resale, Labor, Sharing Economy
"""

import json
import os
from pathlib import Path

# Define 50 marketplace & gig economy trades
MARKETPLACE_TRADES = [
    # Freelancing (1-10)
    {"code": "marketplace_50.freelancing.graphic_designer", "name": "Graphic Designer", "category": "Freelancing"},
    {"code": "marketplace_50.freelancing.web_developer", "name": "Web Developer", "category": "Freelancing"},
    {"code": "marketplace_50.freelancing.content_writer", "name": "Content Writer", "category": "Freelancing"},
    {"code": "marketplace_50.freelancing.virtual_assistant", "name": "Virtual Assistant", "category": "Freelancing"},
    {"code": "marketplace_50.freelancing.data_entry_specialist", "name": "Data Entry Specialist", "category": "Freelancing"},
    {"code": "marketplace_50.freelancing.translator", "name": "Translator", "category": "Freelancing"},
    {"code": "marketplace_50.freelancing.video_editor", "name": "Video Editor", "category": "Freelancing"},
    {"code": "marketplace_50.freelancing.social_media_manager", "name": "Social Media Manager", "category": "Freelancing"},
    {"code": "marketplace_50.freelancing.copywriter", "name": "Copywriter", "category": "Freelancing"},
    {"code": "marketplace_50.freelancing.seo_consultant", "name": "SEO Consultant", "category": "Freelancing"},

    # Local Services (11-20)
    {"code": "marketplace_50.local_services.house_cleaning", "name": "House Cleaning", "category": "Local Services"},
    {"code": "marketplace_50.local_services.plumbing", "name": "Plumbing", "category": "Local Services"},
    {"code": "marketplace_50.local_services.electrical_work", "name": "Electrical Work", "category": "Local Services"},
    {"code": "marketplace_50.local_services.hvac_repair", "name": "HVAC Repair", "category": "Local Services"},
    {"code": "marketplace_50.local_services.landscaping", "name": "Landscaping", "category": "Local Services"},
    {"code": "marketplace_50.local_services.personal_training", "name": "Personal Training", "category": "Local Services"},
    {"code": "marketplace_50.local_services.tutoring", "name": "Tutoring", "category": "Local Services"},
    {"code": "marketplace_50.local_services.photography", "name": "Photography", "category": "Local Services"},
    {"code": "marketplace_50.local_services.handyman", "name": "Handyman Services", "category": "Local Services"},
    {"code": "marketplace_50.local_services.pet_sitting", "name": "Pet Sitting", "category": "Local Services"},

    # Resale & E-commerce (21-30)
    {"code": "marketplace_50.resale.used_furniture", "name": "Used Furniture Resale", "category": "Resale"},
    {"code": "marketplace_50.resale.vintage_collectibles", "name": "Vintage Collectibles", "category": "Resale"},
    {"code": "marketplace_50.resale.book_reseller", "name": "Book Reseller", "category": "Resale"},
    {"code": "marketplace_50.resale.electronics_reseller", "name": "Electronics Reseller", "category": "Resale"},
    {"code": "marketplace_50.resale.fashion_resale", "name": "Fashion & Clothing Resale", "category": "Resale"},
    {"code": "marketplace_50.resale.sports_equipment", "name": "Sports Equipment Resale", "category": "Resale"},
    {"code": "marketplace_50.resale.collectibles_dealer", "name": "Collectibles Dealer", "category": "Resale"},
    {"code": "marketplace_50.resale.second_hand_appliances", "name": "Second-Hand Appliances", "category": "Resale"},
    {"code": "marketplace_50.resale.antique_dealer", "name": "Antique Dealer", "category": "Resale"},
    {"code": "marketplace_50.resale.art_prints_dealer", "name": "Art & Prints Dealer", "category": "Resale"},

    # Labor & Delivery (31-40)
    {"code": "marketplace_50.labor.house_moving", "name": "House Moving Service", "category": "Labor"},
    {"code": "marketplace_50.labor.delivery_driver", "name": "Delivery Driver", "category": "Labor"},
    {"code": "marketplace_50.labor.courier_service", "name": "Courier Service", "category": "Labor"},
    {"code": "marketplace_50.labor.installation_specialist", "name": "Installation Specialist", "category": "Labor"},
    {"code": "marketplace_50.labor.repair_technician", "name": "Repair Technician", "category": "Labor"},
    {"code": "marketplace_50.labor.event_setup", "name": "Event Setup Service", "category": "Labor"},
    {"code": "marketplace_50.labor.construction_worker", "name": "Construction Worker", "category": "Labor"},
    {"code": "marketplace_50.labor.painting_service", "name": "Painting Service", "category": "Labor"},
    {"code": "marketplace_50.labor.carpet_cleaning", "name": "Carpet Cleaning", "category": "Labor"},
    {"code": "marketplace_50.labor.junk_removal", "name": "Junk Removal Service", "category": "Labor"},

    # Sharing Economy (41-50)
    {"code": "marketplace_50.sharing_economy.airbnb_host", "name": "Vacation Rental Host", "category": "Sharing Economy"},
    {"code": "marketplace_50.sharing_economy.rideshare_driver", "name": "Rideshare Driver", "category": "Sharing Economy"},
    {"code": "marketplace_50.sharing_economy.equipment_rental", "name": "Equipment Rental", "category": "Sharing Economy"},
    {"code": "marketplace_50.sharing_economy.parking_rental", "name": "Parking Space Rental", "category": "Sharing Economy"},
    {"code": "marketplace_50.sharing_economy.storage_rental", "name": "Storage Space Rental", "category": "Sharing Economy"},
    {"code": "marketplace_50.sharing_economy.skill_sharing", "name": "Skill Experience Host", "category": "Sharing Economy"},
    {"code": "marketplace_50.sharing_economy.task_services", "name": "Task Services", "category": "Sharing Economy"},
    {"code": "marketplace_50.sharing_economy.dog_walking", "name": "Dog Walking Service", "category": "Sharing Economy"},
    {"code": "marketplace_50.sharing_economy.babysitting", "name": "Babysitting & Childcare", "category": "Sharing Economy"},
    {"code": "marketplace_50.sharing_economy.home_maintenance", "name": "Home Maintenance Expert", "category": "Sharing Economy"},
]

def create_marketplace_templates(trade):
    """Create 9 marketplace templates for a trade."""
    code = trade["code"]
    name = trade["name"]

    templates = [
        {
            "key": "item_listed",
            "kind": "email",
            "title": "Item listed",
            "module_key": "marketplace",
            "body": {
                "subject": f"Your {name} listing is live",
                "body": f"Hello {{name}},\n\nYour {name} listing for {{item}} has been posted and is now visible to buyers.\n\nViews and inquiries will start coming in. Reply to them through your dashboard. Good luck with the sale.\n\n{{company}}"
            }
        },
        {
            "key": "item_found",
            "kind": "email",
            "title": "Item found",
            "module_key": "marketplace",
            "body": {
                "subject": f"Found: {{item_title}}",
                "body": f"Hello {{name}},\n\nYou asked us to find {{item}}. We just listed a match from {{seller_name}}: {{item_title}} for {{price}}.\n\nView it here: {{link}}\n\n{{company}}"
            }
        },
        {
            "key": "offer_sent",
            "kind": "email",
            "title": "Purchase offer sent",
            "module_key": "marketplace",
            "body": {
                "subject": f"Your offer: {{item_title}} at {{offer_price}}",
                "body": f"Hello {{name}},\n\nYour offer of {{offer_price}} for {{item_title}} has been sent to {{seller_name}}.\n\nThey have {{response_time}} to accept or reply. We will notify you as soon as they respond.\n\n{{company}}"
            }
        },
        {
            "key": "offer_accepted",
            "kind": "email",
            "title": "Offer accepted",
            "module_key": "marketplace",
            "body": {
                "subject": f"Sold: {{item_title}} at {{price}}",
                "body": f"Hello {{name}},\n\n{{seller_name}} has accepted your offer of {{price}} for {{item_title}}.\n\nNext step: pay by {{payment_deadline}} to secure the {{item}}. Use the button below.\n\n{{company}}"
            }
        },
        {
            "key": "payment_received",
            "kind": "email",
            "title": "Payment received",
            "module_key": "accounting",
            "body": {
                "subject": f"Payment confirmed: {{item_title}}",
                "body": f"Hello {{name}},\n\nWe received your payment of {{amount}} on {{date}}.\n\nThe {{item}} is now reserved. {{seller_name}} will ship it by {{ship_date}}. You will get tracking details when it ships.\n\n{{company}}"
            }
        },
        {
            "key": "delivery_complete",
            "kind": "sms",
            "title": "Delivery complete",
            "module_key": "marketplace",
            "body": {
                "body": "{{company}}: Your {{item}} has arrived. Check it and confirm receipt here: {{link}}"
            }
        },
        {
            "key": "review_request",
            "kind": "email",
            "title": "Review request",
            "module_key": "crm",
            "body": {
                "subject": f"How was your {{item}}?",
                "body": f"Hello {{name}},\n\nYou received {{item_title}} from {{seller_name}}. Tell others how it went with a quick review.\n\nYour honest feedback helps buyers choose and sellers improve.\n\n{{company}}"
            }
        },
        {
            "key": "dispute_filed",
            "kind": "email",
            "title": "Dispute filed",
            "module_key": "crm",
            "body": {
                "subject": f"Dispute: {{issue_summary}}",
                "body": f"Hello {{name}},\n\nWe received your report about {{item_title}}: {{issue_summary}}.\n\nWe have asked {{seller_name}} for their side. If you have photos or receipts, reply to this email. We aim to resolve this within {{resolution_days}} days.\n\n{{company}}"
            }
        },
        {
            "key": "resolution_offered",
            "kind": "email",
            "title": "Resolution offered",
            "module_key": "crm",
            "body": {
                "subject": f"Resolution: {{item_title}}",
                "body": f"Hello {{name}},\n\nWe have reviewed your dispute about {{item_title}}. Here is what we can offer:\n\n{{resolution_text}}\n\nReply to accept or let us know if this does not resolve it.\n\n{{company}}"
            }
        }
    ]

    return templates

def generate_all_templates():
    """Generate all 50 trades × 9 templates."""
    out_dir = Path(__file__).parent / "out"
    out_dir.mkdir(exist_ok=True)

    total_trades = 0
    total_templates = 0

    for trade in MARKETPLACE_TRADES:
        code = trade["code"]
        templates = create_marketplace_templates(trade)

        output_file = out_dir / f"{code}.json"

        with open(output_file, 'w', encoding='utf-8') as f:
            json.dump(templates, f, indent=2, ensure_ascii=False)

        total_trades += 1
        total_templates += len(templates)
        print(f"✓ {code}: {len(templates)} templates")

    return total_trades, total_templates

if __name__ == "__main__":
    total_trades, total_templates = generate_all_templates()
    print(f"\n{'='*60}")
    print(f"Generated {total_trades} trades × 9 templates = {total_templates} total templates")
    print(f"Output: scripts/trade-templates-written/out/")
