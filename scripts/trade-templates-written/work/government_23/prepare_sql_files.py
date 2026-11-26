import json
import os
import sys

base_dir = r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written"
os.chdir(base_dir)

# Get a specific trade to load
trades_in_order = [
    "government_23.defense_security.military_logistics",
    "government_23.defense_security.defense_technology", 
    "government_23.defense_security.defense_manufacturing",
    "government_23.defense_security.defense_procurement",
    "government_23.defense_security.military_administration",
    "government_23.defense_security.border_security",
    "government_23.defense_security.national_security",
    "government_23.defense_security.intelligence_services",
    "government_23.defense_security.aerospace_defense",
    "government_23.government.central_government",
    "government_23.government.regional_government",
    "government_23.government.municipal_government",
    "government_23.government.local_administration",
    "government_23.government.government_agencies",
    "government_23.government.public_authorities",
    "government_23.government.regulatory_authorities",
    "government_23.government.tax_authorities",
    "government_23.government.customs_authorities",
    "government_23.international_organizations.multilateral_institutions",
    "government_23.international_organizations.international_aid_agencies",
    "government_23.international_organizations.regional_development_organizations",
    "government_23.public_services.public_transportation",
    "government_23.public_services.public_utilities",
    "government_23.public_services.public_healthcare",
    "government_23.public_services.public_education",
    "government_23.public_services.social_welfare",
    "government_23.public_services.civil_services",
    "government_23.public_services.emergency_services",
]

# Create individual SQL files for each trade
for i, code in enumerate(trades_in_order, 1):
    out_path = f"out/{code}.json"
    
    with open(out_path, "r", encoding="utf-8") as f:
        json_content = f.read()
    
    # Build the SQL query - using $$ for dollar quoting
    sql_query = f"""select core.load_written_templates('{code}', $${ json_content }$$::jsonb)"""
    
    # Save to individual file for execution
    sql_file = f"work/government_23/sql_load_{i:02d}_{code.split('.')[-1]}.sql"
    with open(sql_file, "w", encoding="utf-8") as f:
        f.write(sql_query)
    
    if i <= 3:
        print(f"{i}. {code}: SQL query prepared ({len(json_content)} bytes)")
    elif i == 4:
        print(f"... and {len(trades_in_order) - 3} more trades")

print(f"\nTotal: {len(trades_in_order)} SQL queries prepared")
print("Ready for batch loading")
