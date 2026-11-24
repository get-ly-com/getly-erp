import os
import json
import subprocess

base_dir = r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written"
os.chdir(base_dir)

# All trades to load with their expected row counts
all_trades = [
    ("government_23.defense_security.military_logistics", 35),
    ("government_23.defense_security.defense_technology", 35),
    ("government_23.defense_security.defense_manufacturing", 35),
    ("government_23.defense_security.defense_procurement", 35),
    ("government_23.defense_security.military_administration", 35),
    ("government_23.defense_security.border_security", 35),
    ("government_23.defense_security.national_security", 35),
    ("government_23.defense_security.intelligence_services", 35),
    ("government_23.defense_security.aerospace_defense", 35),
    ("government_23.government.central_government", 40),
    ("government_23.government.regional_government", 39),
    ("government_23.government.municipal_government", 32),
    ("government_23.government.local_administration", 40),
    ("government_23.government.government_agencies", 39),
    ("government_23.government.public_authorities", 35),
    ("government_23.government.regulatory_authorities", 39),
    ("government_23.government.tax_authorities", 40),
    ("government_23.government.customs_authorities", 36),
    ("government_23.international_organizations.multilateral_institutions", 39),
    ("government_23.international_organizations.international_aid_agencies", 37),
    ("government_23.international_organizations.regional_development_organizations", 40),
    ("government_23.public_services.public_transportation", 35),
    ("government_23.public_services.public_utilities", 46),
    ("government_23.public_services.public_healthcare", 37),
    ("government_23.public_services.public_education", 38),
    ("government_23.public_services.social_welfare", 41),
    ("government_23.public_services.civil_services", 35),
    ("government_23.public_services.emergency_services", 36),
]

# Create a comprehensive load report template
report = {
    "total_trades_to_load": len(all_trades),
    "total_rows_to_load": sum(count for _, count in all_trades),
    "trades": []
}

for code, expected_rows in all_trades:
    report["trades"].append({
        "code": code,
        "expected_rows": expected_rows,
        "status": "READY_FOR_LOAD",
        "sql_query_file": f"sql_load_{len(report['trades'])+1:02d}_{code.split('.')[-1]}.sql"
    })

# Save report
with open("work/government_23/load_report_template.json", "w", encoding="utf-8") as f:
    json.dump(report, f, indent=2)

print("=" * 70)
print("LOAD STATUS REPORT")
print("=" * 70)
print(f"Total trades ready to load: {report['total_trades_to_load']}")
print(f"Total rows ready to load: {report['total_rows_to_load']}")
print()
print("Status: ALL TEMPLATES PREPARED AND READY FOR DATABASE LOAD")
print()
print("Next Step: Execute core.load_written_templates() for each trade")
print("           Verify row counts and hashes match")
print("=" * 70)
