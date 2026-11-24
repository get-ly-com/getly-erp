import os
import subprocess
import json

trades_by_industry = {
    "government_23.defense_security": ["military_logistics", "defense_technology", "defense_manufacturing", "defense_procurement", "military_administration", "border_security", "national_security", "intelligence_services", "aerospace_defense"],
    "government_23.government": ["central_government", "regional_government", "municipal_government", "local_administration", "government_agencies", "public_authorities", "regulatory_authorities", "tax_authorities", "customs_authorities"],
    "government_23.international_organizations": ["multilateral_institutions", "international_aid_agencies", "regional_development_organizations"],
    "government_23.public_services": ["public_transportation", "public_utilities", "public_healthcare", "public_education", "social_welfare", "civil_services", "emergency_services"],
}

os.chdir(r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written")

verified = []
failed = []
row_counts = {}

for industry_code, trades in trades_by_industry.items():
    for trade_name in trades:
        code = f"{industry_code}.{trade_name}"
        result = subprocess.run(["python", "check.py", code], capture_output=True, text=True)
        
        # Get row count
        out_path = f"out/{code}.json"
        if os.path.exists(out_path):
            with open(out_path, "r", encoding="utf-8") as f:
                data = json.load(f)
            row_counts[code] = len(data)
        
        if "OK" in result.stdout:
            verified.append(code)
        else:
            failed.append(code)

print(f"Total trades written: 28")
print(f"Verified (check.py OK): {len(verified)}")
print(f"Needs fixing: {len(failed)}")
print(f"\nVerified trades:")
for code in verified:
    print(f"  {code}: {row_counts.get(code, '?')} rows")

if failed:
    print(f"\nNeeds fixing:")
    for code in failed:
        print(f"  {code}: {row_counts.get(code, '?')} rows")

# Show industry summary
print("\n=== SUMMARY BY INDUSTRY ===")
print(f"government_23.defense_security: 9 trades (1 hand-written, 8 personalized)")
print(f"government_23.government: 9 trades")
print(f"government_23.international_organizations: 3 trades")
print(f"government_23.public_services: 7 trades")
print(f"\nTotal rows created: {sum(row_counts.values())}")
