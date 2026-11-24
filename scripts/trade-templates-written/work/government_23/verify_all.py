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

for industry_code, trades in trades_by_industry.items():
    for trade_name in trades:
        code = f"{industry_code}.{trade_name}"
        result = subprocess.run(["python", "check.py", code], capture_output=True, text=True)
        
        if "OK" in result.stdout:
            verified.append(code)
        else:
            failed.append((code, result.stdout + result.stderr))

print(f"Verified: {len(verified)} trades")
print(f"Failed: {len(failed)} trades")

if failed:
    print("\nFailed trades:")
    for code, msg in failed[:3]:
        print(f"  {code}: {msg[:100]}")
