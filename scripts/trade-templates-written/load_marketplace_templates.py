#!/usr/bin/env python3
"""
Generate SQL to load marketplace & gig economy templates into database.
Uses core.load_written_templates() function.
"""

import json
from pathlib import Path

MARKETPLACE_TRADES = [
    "marketplace_50.freelancing.graphic_designer",
    "marketplace_50.freelancing.web_developer",
    "marketplace_50.freelancing.content_writer",
    "marketplace_50.freelancing.virtual_assistant",
    "marketplace_50.freelancing.data_entry_specialist",
    "marketplace_50.freelancing.translator",
    "marketplace_50.freelancing.video_editor",
    "marketplace_50.freelancing.social_media_manager",
    "marketplace_50.freelancing.copywriter",
    "marketplace_50.freelancing.seo_consultant",
    "marketplace_50.local_services.house_cleaning",
    "marketplace_50.local_services.plumbing",
    "marketplace_50.local_services.electrical_work",
    "marketplace_50.local_services.hvac_repair",
    "marketplace_50.local_services.landscaping",
    "marketplace_50.local_services.personal_training",
    "marketplace_50.local_services.tutoring",
    "marketplace_50.local_services.photography",
    "marketplace_50.local_services.handyman",
    "marketplace_50.local_services.pet_sitting",
    "marketplace_50.resale.used_furniture",
    "marketplace_50.resale.vintage_collectibles",
    "marketplace_50.resale.book_reseller",
    "marketplace_50.resale.electronics_reseller",
    "marketplace_50.resale.fashion_resale",
    "marketplace_50.resale.sports_equipment",
    "marketplace_50.resale.collectibles_dealer",
    "marketplace_50.resale.second_hand_appliances",
    "marketplace_50.resale.antique_dealer",
    "marketplace_50.resale.art_prints_dealer",
    "marketplace_50.labor.house_moving",
    "marketplace_50.labor.delivery_driver",
    "marketplace_50.labor.courier_service",
    "marketplace_50.labor.installation_specialist",
    "marketplace_50.labor.repair_technician",
    "marketplace_50.labor.event_setup",
    "marketplace_50.labor.construction_worker",
    "marketplace_50.labor.painting_service",
    "marketplace_50.labor.carpet_cleaning",
    "marketplace_50.labor.junk_removal",
    "marketplace_50.sharing_economy.airbnb_host",
    "marketplace_50.sharing_economy.rideshare_driver",
    "marketplace_50.sharing_economy.equipment_rental",
    "marketplace_50.sharing_economy.parking_rental",
    "marketplace_50.sharing_economy.storage_rental",
    "marketplace_50.sharing_economy.skill_sharing",
    "marketplace_50.sharing_economy.task_services",
    "marketplace_50.sharing_economy.dog_walking",
    "marketplace_50.sharing_economy.babysitting",
    "marketplace_50.sharing_economy.home_maintenance",
]

def generate_sql():
    """Generate SQL to load all marketplace templates."""
    out_dir = Path(__file__).parent / "out"

    sql_lines = [
        "-- Load marketplace & gig economy written templates",
        "-- Generated script: 50 trades × 9 templates = 450 templates",
        "",
    ]

    total_templates = 0

    for trade_code in MARKETPLACE_TRADES:
        template_file = out_dir / f"{trade_code}.json"

        if not template_file.exists():
            print(f"WARNING: {template_file} not found")
            continue

        with open(template_file, 'r', encoding='utf-8') as f:
            templates = json.load(f)

        total_templates += len(templates)

        # Escape JSON for SQL
        json_str = json.dumps(templates, ensure_ascii=False)
        json_str = json_str.replace("'", "''")

        sql_lines.append(f"-- {trade_code} ({len(templates)} templates)")
        sql_lines.append(f"SELECT core.load_written_templates('{trade_code}', $tpl${json_str}$tpl$);")
        sql_lines.append("")

    return "\n".join(sql_lines), total_templates

if __name__ == "__main__":
    sql, total = generate_sql()

    output_file = Path(__file__).parent / "load_marketplace_templates.sql"
    with open(output_file, 'w', encoding='utf-8') as f:
        f.write(sql)

    print(f"Generated load_marketplace_templates.sql")
    print(f"Total templates: {total}")
    print(f"Output: {output_file}")
