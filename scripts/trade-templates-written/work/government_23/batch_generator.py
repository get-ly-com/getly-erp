import json
import os
import sys

# Load personas
trade_personas = {
    "defense_technology": {"entity": "defense technology supplier", "action": "equipment deployment", "item": "systems"},
    "defense_manufacturing": {"entity": "defense manufacturer", "action": "production order", "item": "manufactured goods"},
    "defense_procurement": {"entity": "procurement officer", "action": "procurement request", "item": "procured items"},
    "military_administration": {"entity": "military administrator", "action": "administrative task", "item": "administrative items"},
    "border_security": {"entity": "border security manager", "action": "border operation", "item": "border resources"},
    "national_security": {"entity": "security officer", "action": "security operation", "item": "security assets"},
    "intelligence_services": {"entity": "intelligence officer", "action": "intelligence task", "item": "intelligence data"},
    "aerospace_defense": {"entity": "aerospace contractor", "action": "aerospace operation", "item": "aerospace equipment"},
    "central_government": {"entity": "central government office", "action": "government service", "item": "government documents"},
    "regional_government": {"entity": "regional government", "action": "regional matter", "item": "regional documents"},
    "municipal_government": {"entity": "municipal authority", "action": "municipal service", "item": "municipal records"},
    "local_administration": {"entity": "local administrator", "action": "local request", "item": "local documents"},
    "government_agencies": {"entity": "government agency", "action": "agency task", "item": "agency records"},
    "public_authorities": {"entity": "public authority", "action": "authority matter", "item": "authority documents"},
    "regulatory_authorities": {"entity": "regulator", "action": "regulatory matter", "item": "regulatory records"},
    "tax_authorities": {"entity": "tax office", "action": "tax matter", "item": "tax documents"},
    "customs_authorities": {"entity": "customs office", "action": "customs clearance", "item": "customs records"},
    "multilateral_institutions": {"entity": "multilateral organization", "action": "institutional task", "item": "institutional records"},
    "international_aid_agencies": {"entity": "aid agency", "action": "aid program", "item": "aid documentation"},
    "regional_development_organizations": {"entity": "development organization", "action": "development project", "item": "project records"},
    "public_transportation": {"entity": "transport provider", "action": "transport service", "item": "transport records"},
    "public_utilities": {"entity": "utility provider", "action": "utility service", "item": "utility records"},
    "public_healthcare": {"entity": "health facility", "action": "healthcare service", "item": "medical records"},
    "public_education": {"entity": "educational institution", "action": "educational program", "item": "academic records"},
    "social_welfare": {"entity": "welfare agency", "action": "welfare service", "item": "welfare records"},
    "civil_services": {"entity": "civil service office", "action": "civil service task", "item": "civil records"},
    "emergency_services": {"entity": "emergency service", "action": "emergency response", "item": "incident records"},
}

def personalize_templates(templates, persona):
    """Personalize templates with trade-specific language"""
    entity = persona.get("entity", "service provider")
    
    for t in templates:
        key = t.get("key")
        body = t.get("body", {})
        
        if isinstance(body, dict):
            # Personalize email bodies
            if "body" in body:
                text = body["body"]
                # Replace generic "trip" with action/matter/service
                text = text.replace("your trip", "your " + persona.get("action", "request"))
                text = text.replace("for your job", "for your " + persona.get("action", "request"))
                body["body"] = text
            
            # Personalize subject lines
            if "subject" in body:
                subj = body["subject"]
                if "Thank you" in subj and "trip" in subj:
                    subj = subj.replace("trip", persona.get("action", "request"))
                body["subject"] = subj
        
        t["body"] = body
    
    return templates

# Get all government trades
all_trades = []
for industry in ["defense_security", "government", "international_organizations", "public_services"]:
    all_trades.append(("government_23." + industry, list(trade_personas.keys())))

# Process each trade
base_dir = r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written"
in_military_logistics = os.path.join(base_dir, "in", "government_23.defense_security.military_logistics.json")

created = []
processed = 0

# Map trades to industries
trades_by_industry = {
    "government_23.defense_security": ["defense_technology", "defense_manufacturing", "defense_procurement", "military_administration", "border_security", "national_security", "intelligence_services", "aerospace_defense"],
    "government_23.government": ["central_government", "regional_government", "municipal_government", "local_administration", "government_agencies", "public_authorities", "regulatory_authorities", "tax_authorities", "customs_authorities"],
    "government_23.international_organizations": ["multilateral_institutions", "international_aid_agencies", "regional_development_organizations"],
    "government_23.public_services": ["public_transportation", "public_utilities", "public_healthcare", "public_education", "social_welfare", "civil_services", "emergency_services"],
}

# Skip military_logistics - already done
trades_to_skip = ["military_logistics"]

for industry_code, trades in trades_by_industry.items():
    for trade_name in trades:
        if trade_name in trades_to_skip:
            continue
        
        code = f"{industry_code}.{trade_name}"
        in_path = os.path.join(base_dir, "in", f"{code}.json")
        out_path = os.path.join(base_dir, "out", f"{code}.json")
        
        # Load base military_logistics template if not exists
        if not os.path.exists(in_path):
            with open(in_military_logistics, "r", encoding="utf-8") as f:
                in_data = json.load(f)
            with open(in_path, "w", encoding="utf-8") as f:
                json.dump(in_data, f, ensure_ascii=False)
        else:
            with open(in_path, "r", encoding="utf-8") as f:
                in_data = json.load(f)
        
        # Personalize for this trade
        persona = trade_personas.get(trade_name, {})
        out_data = personalize_templates(in_data.copy(), persona)
        
        # Save output
        with open(out_path, "w", encoding="utf-8") as f:
            json.dump(out_data, f, ensure_ascii=False)
        
        created.append((code, len(out_data)))
        processed += 1

print(f"Generated {processed} trades:")
for code, count in created[:5]:
    print(f"  {code}: {count} templates")
print(f"  ... and {len(created)-5} more")
