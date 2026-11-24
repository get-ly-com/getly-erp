import json
import os
import subprocess

# Map each trade to personalized template text
trade_personas = {
    # Defense security
    "defense_technology": {
        "entity": "defense technology supplier",
        "action": "equipment deployment",
        "confirm": "equipment ready",
        "item": "systems",
        "service": "technical support"
    },
    "defense_manufacturing": {
        "entity": "defense manufacturer",
        "action": "production order",
        "confirm": "units manufactured",
        "item": "manufactured goods",
        "service": "production"
    },
    "defense_procurement": {
        "entity": "procurement officer",
        "action": "procurement request",
        "confirm": "goods sourced",
        "item": "procured items",
        "service": "procurement"
    },
    "military_administration": {
        "entity": "military administrator",
        "action": "administrative task",
        "confirm": "task completed",
        "item": "administrative items",
        "service": "administration"
    },
    "border_security": {
        "entity": "border security manager",
        "action": "border operation",
        "confirm": "operation complete",
        "item": "border resources",
        "service": "border management"
    },
    "national_security": {
        "entity": "security officer",
        "action": "security operation",
        "confirm": "operation secured",
        "item": "security assets",
        "service": "security"
    },
    "intelligence_services": {
        "entity": "intelligence officer",
        "action": "intelligence task",
        "confirm": "intelligence gathered",
        "item": "intelligence data",
        "service": "intelligence"
    },
    "aerospace_defense": {
        "entity": "aerospace contractor",
        "action": "aerospace operation",
        "confirm": "operation complete",
        "item": "aerospace equipment",
        "service": "aerospace support"
    },
    # Government administration
    "central_government": {
        "entity": "central government office",
        "action": "government service",
        "confirm": "service delivered",
        "item": "government documents",
        "service": "government administration"
    },
    "regional_government": {
        "entity": "regional government",
        "action": "regional matter",
        "confirm": "matter resolved",
        "item": "regional documents",
        "service": "regional administration"
    },
    "municipal_government": {
        "entity": "municipal authority",
        "action": "municipal service",
        "confirm": "service completed",
        "item": "municipal records",
        "service": "municipal administration"
    },
    "local_administration": {
        "entity": "local administrator",
        "action": "local request",
        "confirm": "request processed",
        "item": "local documents",
        "service": "local administration"
    },
    "government_agencies": {
        "entity": "government agency",
        "action": "agency task",
        "confirm": "task completed",
        "item": "agency records",
        "service": "agency support"
    },
    "public_authorities": {
        "entity": "public authority",
        "action": "authority matter",
        "confirm": "authority task done",
        "item": "authority documents",
        "service": "authority services"
    },
    "regulatory_authorities": {
        "entity": "regulator",
        "action": "regulatory matter",
        "confirm": "regulatory check complete",
        "item": "regulatory records",
        "service": "regulatory compliance"
    },
    "tax_authorities": {
        "entity": "tax office",
        "action": "tax matter",
        "confirm": "tax matter resolved",
        "item": "tax documents",
        "service": "tax administration"
    },
    "customs_authorities": {
        "entity": "customs office",
        "action": "customs clearance",
        "confirm": "customs cleared",
        "item": "customs records",
        "service": "customs administration"
    },
    # International organizations
    "multilateral_institutions": {
        "entity": "multilateral organization",
        "action": "institutional task",
        "confirm": "task accomplished",
        "item": "institutional records",
        "service": "institutional support"
    },
    "international_aid_agencies": {
        "entity": "aid agency",
        "action": "aid program",
        "confirm": "aid delivered",
        "item": "aid documentation",
        "service": "aid administration"
    },
    "regional_development_organizations": {
        "entity": "development organization",
        "action": "development project",
        "confirm": "project completed",
        "item": "project records",
        "service": "development support"
    },
    # Public services
    "public_transportation": {
        "entity": "transport provider",
        "action": "transport service",
        "confirm": "passenger transported",
        "item": "transport records",
        "service": "transportation"
    },
    "public_utilities": {
        "entity": "utility provider",
        "action": "utility service",
        "confirm": "service provided",
        "item": "utility records",
        "service": "utility management"
    },
    "public_healthcare": {
        "entity": "health facility",
        "action": "healthcare service",
        "confirm": "care provided",
        "item": "medical records",
        "service": "healthcare"
    },
    "public_education": {
        "entity": "educational institution",
        "action": "educational program",
        "confirm": "instruction completed",
        "item": "academic records",
        "service": "education"
    },
    "social_welfare": {
        "entity": "welfare agency",
        "action": "welfare service",
        "confirm": "support provided",
        "item": "welfare records",
        "service": "social support"
    },
    "civil_services": {
        "entity": "civil service office",
        "action": "civil service task",
        "confirm": "task completed",
        "item": "civil records",
        "service": "civil administration"
    },
    "emergency_services": {
        "entity": "emergency service",
        "action": "emergency response",
        "confirm": "emergency handled",
        "item": "incident records",
        "service": "emergency response"
    }
}

print(f"Loaded {len(trade_personas)} trade personas")
print("Ready to generate templates for all remaining trades")
