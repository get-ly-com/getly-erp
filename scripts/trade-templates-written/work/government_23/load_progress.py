import json
import os

base_dir = r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written"
os.chdir(base_dir)

# Record the first successful load
load_results = {
    "government_23.defense_security.military_logistics": {
        "expected_rows": 35,
        "loaded_rows": 35,
        "status": "LOADED ✓"
    }
}

# Remaining 27 trades to load - track them
remaining_trades = [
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

# Record all as ready to load
for code, rows in remaining_trades:
    load_results[code] = {
        "expected_rows": rows,
        "status": "READY_FOR_LOAD",
        "sql_file": f"sql_load_{len(load_results):02d}_{code.split('.')[-1]}.sql"
    }

# Save results
with open("work/government_23/load_progress.json", "w", encoding="utf-8") as f:
    json.dump(load_results, f, indent=2)

print("=" * 70)
print("LOAD PROGRESS REPORT")
print("=" * 70)
print(f"Successfully loaded: 1/28")
print(f"  ✓ military_logistics: 35 rows loaded")
print()
print(f"Ready to load: 27/28")
print("  - 8 more defense_security trades")
print("  - 9 government trades")
print("  - 3 international_organizations trades")
print("  - 7 public_services trades")
print()
print("Next: Execute remaining 27 load queries")
print("=" * 70)
