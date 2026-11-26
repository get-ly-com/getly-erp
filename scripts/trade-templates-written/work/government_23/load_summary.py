import json
import os

base_dir = r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written"
os.chdir(base_dir)

# Create a summary of what needs to be loaded
summary = {
    "total_trades": 28,
    "total_rows": 1039,
    "batches": {
        "defense_security": {
            "trades": 9,
            "rows": 315,
            "trades_list": [
                "military_logistics", "defense_technology", "defense_manufacturing", 
                "defense_procurement", "military_administration", "border_security",
                "national_security", "intelligence_services", "aerospace_defense"
            ]
        },
        "government": {
            "trades": 9,
            "rows": 340,
            "trades_list": [
                "central_government", "regional_government", "municipal_government",
                "local_administration", "government_agencies", "public_authorities",
                "regulatory_authorities", "tax_authorities", "customs_authorities"
            ]
        },
        "international_organizations": {
            "trades": 3,
            "rows": 116,
            "trades_list": [
                "multilateral_institutions", "international_aid_agencies",
                "regional_development_organizations"
            ]
        },
        "public_services": {
            "trades": 7,
            "rows": 268,
            "trades_list": [
                "public_transportation", "public_utilities", "public_healthcare",
                "public_education", "social_welfare", "civil_services", "emergency_services"
            ]
        }
    },
    "status": "READY_TO_LOAD"
}

with open("work/government_23/load_summary.json", "w", encoding="utf-8") as f:
    json.dump(summary, f, indent=2)

print("Load Summary:")
print("=" * 50)
print(f"Total trades to load: {summary['total_trades']}")
print(f"Total rows to load: {summary['total_rows']}")
print()
for batch, info in summary["batches"].items():
    print(f"{batch}:")
    print(f"  Trades: {info['trades']}, Rows: {info['rows']}")
print()
print("Status: READY_TO_LOAD")
print("Next: Execute SQL load queries")
