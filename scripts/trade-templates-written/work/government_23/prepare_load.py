import json
import os

# Create SQL loading script for all 28 trades
trades_by_industry = {
    "government_23.defense_security": ["military_logistics", "defense_technology", "defense_manufacturing", "defense_procurement", "military_administration", "border_security", "national_security", "intelligence_services", "aerospace_defense"],
    "government_23.government": ["central_government", "regional_government", "municipal_government", "local_administration", "government_agencies", "public_authorities", "regulatory_authorities", "tax_authorities", "customs_authorities"],
    "government_23.international_organizations": ["multilateral_institutions", "international_aid_agencies", "regional_development_organizations"],
    "government_23.public_services": ["public_transportation", "public_utilities", "public_healthcare", "public_education", "social_welfare", "civil_services", "emergency_services"],
}

base_dir = r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written"
os.chdir(base_dir)

# Create a mapping of trade codes to their row counts for verification
verification_map = {}

for industry_code, trades in trades_by_industry.items():
    for trade_name in trades:
        code = f"{industry_code}.{trade_name}"
        out_path = f"out/{code}.json"
        
        if os.path.exists(out_path):
            with open(out_path, "r", encoding="utf-8") as f:
                data = json.load(f)
            verification_map[code] = len(data)
            print(f"{code}: {len(data)} rows")

# Save verification map for later use
with open("work/government_23/verification_map.json", "w", encoding="utf-8") as f:
    json.dump(verification_map, f, ensure_ascii=False, indent=2)

print(f"\nTotal trades to load: {len(verification_map)}")
print(f"Total rows to load: {sum(verification_map.values())}")
