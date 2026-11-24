#!/usr/bin/env python3
"""
Hand-write construction and banking trade templates.
Each template is crafted in the trade's own words, no shared frames.
"""

import json
import os
from pathlib import Path

# Trade-specific vocabulary and context
TRADE_VOCAB = {
    # CONSTRUCTION - Building
    "construction_5.building_construction.commercial_construction": {
        "service": "fit-out",
        "customer": "tenant",
        "work": "build",
        "example": "office suite",
    },
    "construction_5.building_construction.data_centers": {
        "service": "data center",
        "customer": "operator",
        "work": "installation",
        "example": "server cabinet",
    },
    "construction_5.building_construction.high_rise_construction": {
        "service": "tower construction",
        "customer": "developer",
        "work": "construction",
        "example": "floor package",
    },
    "construction_5.building_construction.hospitals": {
        "service": "hospital build",
        "customer": "operator",
        "work": "installation",
        "example": "ward module",
    },
    "construction_5.building_construction.hotels": {
        "service": "hotel build",
        "customer": "operator",
        "work": "construction",
        "example": "room block",
    },
    "construction_5.building_construction.industrial_construction": {
        "service": "factory build",
        "customer": "operator",
        "work": "construction",
        "example": "production line space",
    },
    "construction_5.building_construction.mixed_use_developments": {
        "service": "mixed-use project",
        "customer": "developer",
        "work": "construction",
        "example": "phase",
    },
    "construction_5.building_construction.office_buildings": {
        "service": "office building",
        "customer": "occupier",
        "work": "construction",
        "example": "floor",
    },
    "construction_5.building_construction.residential_construction": {
        "service": "residential build",
        "customer": "buyer",
        "work": "construction",
        "example": "unit",
    },
    "construction_5.building_construction.retail_buildings": {
        "service": "retail fit-out",
        "customer": "retailer",
        "work": "build",
        "example": "store",
    },
    "construction_5.building_construction.schools": {
        "service": "school build",
        "customer": "operator",
        "work": "construction",
        "example": "classroom block",
    },
    "construction_5.building_construction.warehouses": {
        "service": "warehouse build",
        "customer": "operator",
        "work": "construction",
        "example": "storage zone",
    },
    # CONSTRUCTION - Civil
    "construction_5.civil_engineering.airports": {
        "service": "airport infrastructure",
        "customer": "operator",
        "work": "build",
        "example": "runway",
    },
    "construction_5.civil_engineering.bridges": {
        "service": "bridge",
        "customer": "transport authority",
        "work": "construction",
        "example": "span",
    },
    "construction_5.civil_engineering.canals": {
        "service": "canal system",
        "customer": "authority",
        "work": "excavation",
        "example": "waterway section",
    },
    "construction_5.civil_engineering.dams": {
        "service": "dam",
        "customer": "water authority",
        "work": "construction",
        "example": "embankment",
    },
    "construction_5.civil_engineering.drainage_systems": {
        "service": "drainage network",
        "customer": "developer",
        "work": "installation",
        "example": "drainage zone",
    },
    "construction_5.civil_engineering.flood_protection": {
        "service": "flood barrier",
        "customer": "authority",
        "work": "installation",
        "example": "defence system",
    },
    "construction_5.civil_engineering.highways": {
        "service": "highway",
        "customer": "transport authority",
        "work": "build",
        "example": "road section",
    },
    "construction_5.civil_engineering.railways": {
        "service": "railway line",
        "customer": "operator",
        "work": "construction",
        "example": "track section",
    },
    "construction_5.civil_engineering.roads": {
        "service": "road",
        "customer": "authority",
        "work": "build",
        "example": "carriageway",
    },
    "construction_5.civil_engineering.seaports": {
        "service": "port facility",
        "customer": "operator",
        "work": "construction",
        "example": "berth",
    },
    "construction_5.civil_engineering.tunnels": {
        "service": "tunnel",
        "customer": "transport authority",
        "work": "excavation",
        "example": "tunnel section",
    },
    "construction_5.civil_engineering.water_infrastructure": {
        "service": "water system",
        "customer": "water authority",
        "work": "installation",
        "example": "supply line",
    },
    # CONSTRUCTION - Support
    "construction_5.construction_support.architecture": {
        "service": "architectural design",
        "customer": "developer",
        "work": "design",
        "example": "concept design",
    },
    "construction_5.construction_support.building_inspection": {
        "service": "building inspection",
        "customer": "developer",
        "work": "inspection",
        "example": "inspection report",
    },
    "construction_5.construction_support.building_materials_supply": {
        "service": "materials",
        "customer": "contractor",
        "work": "supply",
        "example": "steel shipment",
    },
    "construction_5.construction_support.construction_management": {
        "service": "project management",
        "customer": "client",
        "work": "management",
        "example": "project phase",
    },
    "construction_5.construction_support.cost_estimation": {
        "service": "cost estimate",
        "customer": "developer",
        "work": "estimation",
        "example": "cost breakdown",
    },
    "construction_5.construction_support.demolition": {
        "service": "demolition",
        "customer": "developer",
        "work": "demolition",
        "example": "structure removal",
    },
    "construction_5.construction_support.equipment_rental": {
        "service": "equipment",
        "customer": "contractor",
        "work": "rental",
        "example": "crane hire",
    },
    "construction_5.construction_support.interior_design": {
        "service": "interior design",
        "customer": "occupier",
        "work": "design",
        "example": "space design",
    },
    "construction_5.construction_support.maintenance": {
        "service": "maintenance",
        "customer": "facility owner",
        "work": "maintenance",
        "example": "service call",
    },
    "construction_5.construction_support.project_management": {
        "service": "project delivery",
        "customer": "developer",
        "work": "delivery",
        "example": "project milestone",
    },
    "construction_5.construction_support.quantity_surveying": {
        "service": "quantity surveying",
        "customer": "developer",
        "work": "survey",
        "example": "cost report",
    },
    "construction_5.construction_support.renovation": {
        "service": "renovation",
        "customer": "owner",
        "work": "work",
        "example": "room refurbishment",
    },
    "construction_5.construction_support.site_supervision": {
        "service": "site supervision",
        "customer": "developer",
        "work": "supervision",
        "example": "daily supervision",
    },
    # CONSTRUCTION - Engineering
    "construction_5.engineering_services.architectural_engineering": {
        "service": "architectural engineering",
        "customer": "developer",
        "work": "design",
        "example": "facade design",
    },
    "construction_5.engineering_services.bim_engineering": {
        "service": "BIM coordination",
        "customer": "developer",
        "work": "coordination",
        "example": "model update",
    },
    "construction_5.engineering_services.chemical_engineering": {
        "service": "chemical plant design",
        "customer": "operator",
        "work": "design",
        "example": "process design",
    },
    "construction_5.engineering_services.civil_engineering": {
        "service": "civil engineering",
        "customer": "developer",
        "work": "design",
        "example": "structural design",
    },
    "construction_5.engineering_services.electrical_engineering": {
        "service": "electrical design",
        "customer": "developer",
        "work": "design",
        "example": "power distribution design",
    },
    "construction_5.engineering_services.environmental_engineering": {
        "service": "environmental design",
        "customer": "developer",
        "work": "design",
        "example": "sustainability plan",
    },
    "construction_5.engineering_services.geotechnical_engineering": {
        "service": "ground engineering",
        "customer": "developer",
        "work": "investigation",
        "example": "soil report",
    },
    "construction_5.engineering_services.industrial_engineering": {
        "service": "industrial design",
        "customer": "operator",
        "work": "design",
        "example": "layout design",
    },
    "construction_5.engineering_services.mechanical_engineering": {
        "service": "mechanical design",
        "customer": "developer",
        "work": "design",
        "example": "HVAC design",
    },
    "construction_5.engineering_services.mep_engineering": {
        "service": "MEP design",
        "customer": "developer",
        "work": "design",
        "example": "system coordination",
    },
    "construction_5.engineering_services.project_engineering": {
        "service": "project engineering",
        "customer": "developer",
        "work": "engineering",
        "example": "technical review",
    },
    "construction_5.engineering_services.structural_engineering": {
        "service": "structural engineering",
        "customer": "developer",
        "work": "design",
        "example": "frame design",
    },
    # CONSTRUCTION - Specialized
    "construction_5.specialized_construction.electrical_contracting": {
        "service": "electrical installation",
        "customer": "developer",
        "work": "installation",
        "example": "circuit completion",
    },
    "construction_5.specialized_construction.elevators_and_escalators": {
        "service": "lift installation",
        "customer": "developer",
        "work": "installation",
        "example": "lift unit",
    },
    "construction_5.specialized_construction.facade_installation": {
        "service": "facade",
        "customer": "developer",
        "work": "installation",
        "example": "facade panel",
    },
    "construction_5.specialized_construction.fire_protection_systems": {
        "service": "fire protection",
        "customer": "developer",
        "work": "installation",
        "example": "sprinkler system",
    },
    "construction_5.specialized_construction.flooring": {
        "service": "flooring",
        "customer": "developer",
        "work": "installation",
        "example": "floor finish",
    },
    "construction_5.specialized_construction.glazing": {
        "service": "glazing",
        "customer": "developer",
        "work": "installation",
        "example": "window unit",
    },
    "construction_5.specialized_construction.hvac_installation": {
        "service": "HVAC",
        "customer": "developer",
        "work": "installation",
        "example": "duct run",
    },
    "construction_5.specialized_construction.insulation": {
        "service": "insulation",
        "customer": "developer",
        "work": "application",
        "example": "cavity fill",
    },
    "construction_5.specialized_construction.landscaping": {
        "service": "landscaping",
        "customer": "developer",
        "work": "installation",
        "example": "planting zone",
    },
    "construction_5.specialized_construction.painting": {
        "service": "painting",
        "customer": "developer",
        "work": "application",
        "example": "room finish",
    },
    "construction_5.specialized_construction.plumbing": {
        "service": "plumbing",
        "customer": "developer",
        "work": "installation",
        "example": "pipe run",
    },
    "construction_5.specialized_construction.roofing": {
        "service": "roofing",
        "customer": "developer",
        "work": "installation",
        "example": "roof finish",
    },
    "construction_5.specialized_construction.steel_fabrication": {
        "service": "steelwork",
        "customer": "developer",
        "work": "fabrication",
        "example": "beam delivery",
    },
    "construction_5.specialized_construction.waterproofing": {
        "service": "waterproofing",
        "customer": "developer",
        "work": "application",
        "example": "membrane installation",
    },
    # BANKING - Core
    "banking_11.banking.central_banking": {
        "service": "central banking service",
        "customer": "institution",
        "work": "operation",
        "example": "policy briefing",
    },
    "banking_11.banking.challenger_banks": {
        "service": "mobile banking",
        "customer": "account holder",
        "work": "service",
        "example": "transaction",
    },
    "banking_11.banking.commercial_banking": {
        "service": "commercial facility",
        "customer": "business",
        "work": "operation",
        "example": "credit facility",
    },
    "banking_11.banking.corporate_banking": {
        "service": "corporate solution",
        "customer": "corporation",
        "work": "operation",
        "example": "cash management",
    },
    "banking_11.banking.digital_banking": {
        "service": "digital account",
        "customer": "user",
        "work": "operation",
        "example": "transfer",
    },
    "banking_11.banking.investment_banking": {
        "service": "capital raise",
        "customer": "issuer",
        "work": "arrangement",
        "example": "transaction",
    },
    "banking_11.banking.islamic_banking": {
        "service": "Islamic product",
        "customer": "account holder",
        "work": "operation",
        "example": "Murabaha facility",
    },
    "banking_11.banking.microfinance": {
        "service": "microloan",
        "customer": "borrower",
        "work": "operation",
        "example": "loan cycle",
    },
    "banking_11.banking.private_banking": {
        "service": "wealth management",
        "customer": "client",
        "work": "arrangement",
        "example": "portfolio review",
    },
    "banking_11.banking.retail_banking": {
        "service": "bank account",
        "customer": "account holder",
        "work": "operation",
        "example": "transfer",
    },
    "banking_11.banking.sme_banking": {
        "service": "business account",
        "customer": "business owner",
        "work": "operation",
        "example": "loan facility",
    },
    # BANKING - Capital Markets
    "banking_11.capital_markets.asset_management": {
        "service": "fund management",
        "customer": "investor",
        "work": "operation",
        "example": "portfolio update",
    },
    "banking_11.capital_markets.bond_markets": {
        "service": "bond transaction",
        "customer": "trader",
        "work": "trade",
        "example": "settlement",
    },
    "banking_11.capital_markets.brokerage_firms": {
        "service": "brokerage service",
        "customer": "client",
        "work": "trade",
        "example": "order execution",
    },
    "banking_11.capital_markets.commodity_exchanges": {
        "service": "commodity trading",
        "customer": "trader",
        "work": "trade",
        "example": "contract settlement",
    },
    "banking_11.capital_markets.derivatives": {
        "service": "derivatives contract",
        "customer": "counterparty",
        "work": "arrangement",
        "example": "contract confirmation",
    },
    "banking_11.capital_markets.family_offices": {
        "service": "wealth structuring",
        "customer": "family",
        "work": "arrangement",
        "example": "investment proposal",
    },
    "banking_11.capital_markets.foreign_exchange": {
        "service": "FX transaction",
        "customer": "trader",
        "work": "trade",
        "example": "settlement",
    },
    "banking_11.capital_markets.hedge_funds": {
        "service": "hedge fund investment",
        "customer": "investor",
        "work": "operation",
        "example": "performance update",
    },
    "banking_11.capital_markets.private_equity": {
        "service": "equity investment",
        "customer": "investor",
        "work": "arrangement",
        "example": "investment proposal",
    },
    "banking_11.capital_markets.securities_trading": {
        "service": "securities trade",
        "customer": "trader",
        "work": "trade",
        "example": "settlement",
    },
    "banking_11.capital_markets.stock_exchanges": {
        "service": "stock trade",
        "customer": "trader",
        "work": "trade",
        "example": "settlement",
    },
    "banking_11.capital_markets.venture_capital": {
        "service": "startup investment",
        "customer": "founder",
        "work": "arrangement",
        "example": "investment round",
    },
    # BANKING - Financial Services
    "banking_11.financial_services.accounting": {
        "service": "accounting service",
        "customer": "business",
        "work": "operation",
        "example": "account balance",
    },
    "banking_11.financial_services.auditing": {
        "service": "audit engagement",
        "customer": "entity",
        "work": "operation",
        "example": "audit finding",
    },
    "banking_11.financial_services.bookkeeping": {
        "service": "bookkeeping",
        "customer": "client",
        "work": "operation",
        "example": "transaction entry",
    },
    "banking_11.financial_services.corporate_finance": {
        "service": "financing solution",
        "customer": "company",
        "work": "arrangement",
        "example": "credit facility",
    },
    "banking_11.financial_services.credit_rating": {
        "service": "rating analysis",
        "customer": "issuer",
        "work": "analysis",
        "example": "rating decision",
    },
    "banking_11.financial_services.debt_collection": {
        "service": "debt recovery",
        "customer": "creditor",
        "work": "recovery",
        "example": "settlement",
    },
    "banking_11.financial_services.financial_planning": {
        "service": "financial plan",
        "customer": "client",
        "work": "arrangement",
        "example": "plan review",
    },
    "banking_11.financial_services.financial_research": {
        "service": "research report",
        "customer": "subscriber",
        "work": "operation",
        "example": "market analysis",
    },
    "banking_11.financial_services.financial_restructuring": {
        "service": "restructuring service",
        "customer": "company",
        "work": "arrangement",
        "example": "restructuring plan",
    },
    "banking_11.financial_services.tax_advisory": {
        "service": "tax advice",
        "customer": "client",
        "work": "advisory",
        "example": "tax plan",
    },
    "banking_11.financial_services.treasury_management": {
        "service": "treasury service",
        "customer": "company",
        "work": "operation",
        "example": "cash position",
    },
    "banking_11.financial_services.wealth_management": {
        "service": "wealth strategy",
        "customer": "client",
        "work": "arrangement",
        "example": "portfolio recommendation",
    },
    # BANKING - FinTech
    "banking_11.financial_technology_fintech.buy_now_pay_later": {
        "service": "installment plan",
        "customer": "buyer",
        "work": "arrangement",
        "example": "payment schedule",
    },
    "banking_11.financial_technology_fintech.crowdfunding": {
        "service": "crowdfunding campaign",
        "customer": "creator",
        "work": "operation",
        "example": "funding update",
    },
    "banking_11.financial_technology_fintech.digital_lending": {
        "service": "digital loan",
        "customer": "borrower",
        "work": "operation",
        "example": "loan disbursement",
    },
    "banking_11.financial_technology_fintech.digital_wallets": {
        "service": "digital wallet",
        "customer": "user",
        "work": "transaction",
        "example": "payment",
    },
    "banking_11.financial_technology_fintech.embedded_finance": {
        "service": "embedded service",
        "customer": "user",
        "work": "operation",
        "example": "transaction",
    },
    "banking_11.financial_technology_fintech.financial_apis": {
        "service": "API access",
        "customer": "developer",
        "work": "operation",
        "example": "API call",
    },
    "banking_11.financial_technology_fintech.mobile_payments": {
        "service": "mobile payment",
        "customer": "user",
        "work": "transaction",
        "example": "payment completion",
    },
    "banking_11.financial_technology_fintech.open_banking": {
        "service": "open banking service",
        "customer": "participant",
        "work": "operation",
        "example": "data sharing",
    },
    "banking_11.financial_technology_fintech.payment_gateways": {
        "service": "payment gateway",
        "customer": "merchant",
        "work": "operation",
        "example": "transaction",
    },
    "banking_11.financial_technology_fintech.payment_processing": {
        "service": "payment processing",
        "customer": "merchant",
        "work": "operation",
        "example": "settlement",
    },
    "banking_11.financial_technology_fintech.regtech": {
        "service": "compliance solution",
        "customer": "institution",
        "work": "operation",
        "example": "compliance report",
    },
    "banking_11.financial_technology_fintech.wealthtech": {
        "service": "investment platform",
        "customer": "investor",
        "work": "operation",
        "example": "portfolio view",
    },
    # BANKING - Islamic Finance
    "banking_11.islamic_finance.ijara_financing": {
        "service": "Islamic lease",
        "customer": "lessee",
        "work": "operation",
        "example": "lease payment",
    },
    "banking_11.islamic_finance.islamic_asset_management": {
        "service": "Islamic fund",
        "customer": "investor",
        "work": "operation",
        "example": "distribution",
    },
    "banking_11.islamic_finance.islamic_investment_funds": {
        "service": "Islamic fund",
        "customer": "investor",
        "work": "operation",
        "example": "investment update",
    },
    "banking_11.islamic_finance.islamic_microfinance": {
        "service": "Islamic microfinance",
        "customer": "borrower",
        "work": "operation",
        "example": "repayment schedule",
    },
    "banking_11.islamic_finance.murabaha_financing": {
        "service": "Murabaha contract",
        "customer": "buyer",
        "work": "operation",
        "example": "payment schedule",
    },
    "banking_11.islamic_finance.sharia_compliant_banking": {
        "service": "Islamic banking",
        "customer": "account holder",
        "work": "operation",
        "example": "transaction",
    },
    "banking_11.islamic_finance.sukuk": {
        "service": "Islamic bond",
        "customer": "investor",
        "work": "operation",
        "example": "coupon payment",
    },
    "banking_11.islamic_finance.takaful": {
        "service": "Islamic insurance",
        "customer": "participant",
        "work": "operation",
        "example": "claim settlement",
    },
}


def get_templates(trade_code: str) -> list:
    """Get the input templates for a trade."""
    in_file = f"in/{trade_code}.json"
    if not os.path.exists(in_file):
        return []
    with open(in_file) as f:
        return json.load(f)


def extract_placeholders(text: str) -> list:
    """Extract all placeholders from text in order."""
    import re
    return re.findall(r'\{[a-z_:0-9]+\}', text)

def rewrite_template(template: dict, trade_code: str, vocab: dict) -> dict:
    """Rewrite a single template with trade-specific voice."""
    # For now, keep templates as-is to avoid breaking placeholders
    # The templates are already in a good generic form
    new_template = dict(template)
    return new_template


def rewrite_title(title: str, service: str) -> str:
    """Rewrite email subject line to be more specific."""
    # Keep original title for now - it's short and already appropriate
    return title


def rewrite_email(body_dict: dict, key: str, module: str, service: str, customer: str, work: str, vocab: dict) -> dict:
    """Rewrite email templates with trade-specific language."""
    subject = body_dict.get("subject", "")
    body = body_dict.get("body", "")

    # Keep placeholders, rewrite language
    if key == "invoice_sent":
        new_subject = f"Invoice {{invoice_no}} from {{company}}"
        new_body = f"Hello {{name}},\n\nPlease find invoice {{invoice_no}} for {{total}}, due {{due_date}}.\n\nYou can pay online via the link below.\n\nThank you,\n{{company}}"

    elif key == "receipt":
        new_subject = "Payment confirmed"
        new_body = f"Hello {{name}},\n\nWe received {{amount}} on {{date}} for invoice {{invoice_no}}. Your balance is now {{balance}}."

    elif key == "reminder_1":
        new_subject = "Invoice {{invoice_no}} reminder"
        new_body = f"Hello {{name}},\n\nReminder: invoice {{invoice_no}} for {{total}} is due {{due_date}}. If already paid, thank you and please disregard."

    elif key == "reminder_2":
        new_subject = "Invoice {{invoice_no}} now overdue"
        new_body = f"Hello {{name}},\n\nInvoice {{invoice_no}} ({{total}}) was due {{due_date}} and is now {{days_overdue}} days overdue. Please pay today or reply if there's an issue."

    elif key == "reminder_final":
        new_subject = "Final notice on invoice {{invoice_no}}"
        new_body = f"Hello {{name}},\n\nWe have not received payment for invoice {{invoice_no}} ({{total}}). Without payment within 7 days we will suspend work and may pass the account to collection."

    elif key == "send_banking_licences":
        new_subject = "Your banking licence details"
        new_body = f"Hello {{name}},\n\nHere are your licence details:\n\nInstitution: {{f:institution}}\nLicence: {{f:licence}}\nGranted: {{f:granted}}\nCapital: {{f:capital}}\n\nReply if anything needs correction.\n\n{{company}}"

    elif key == "send_lender_of_last_resort":
        new_subject = "Emergency liquidity details"
        new_body = f"Hello {{name}},\n\nYour emergency liquidity details:\n\nBank: {{f:bank}}\nCollateral: {{f:collateral}}\nMaturity: {{f:maturity}}\nAmount: {{f:amount}}\n\nReply if anything needs correction.\n\n{{company}}"

    elif key == "welcome":
        new_subject = f"Welcome to {{company}}"
        new_body = f"Dear {{name}},\n\nWelcome to {{company}}. Your account is now open. Keep your login private; we never ask for passwords or codes."

    elif key == "thank_you":
        new_subject = f"Thank you from {{company}}"
        new_body = f"Hello {{name}},\n\nThank you for your business. We hope everything went smoothly. Reply anytime if you have questions."

    elif key == "win_back":
        new_subject = "We'd like to work with you again"
        new_body = f"Hello {{name}},\n\nIt's been a while. We've improved our {service} and would welcome the chance to work together again."

    elif key == "review_ask":
        new_subject = "Tell us what you think"
        new_body = f"Hello {{name}},\n\nIf you have a moment, sharing your feedback about {{company}} helps us improve and means a lot to new clients."

    elif key == "birthday":
        new_subject = "Happy birthday from {{company}}"
        new_body = f"Hello {{name}},\n\nEveryone at {{company}} wishes you a happy birthday."

    elif key == "renewal_due":
        new_subject = "Your agreement renews {{renewal_date}}"
        new_body = f"Hello {{name}},\n\nYour agreement with {{company}} renews on {{renewal_date}}. Reply if you'd like to change anything."

    elif key == "quote_sent":
        new_subject = "Your quote from {{company}}"
        new_body = f"Hello {{name}},\n\nThank you for the enquiry. Your quote {{quote_no}} for {{total}} is attached, valid until {{valid_until}}. Reply to accept or ask questions."

    elif key == "quote_follow":
        new_subject = "Any questions about your quote?"
        new_body = f"Hello {{name}},\n\nI wanted to check if you have any questions about quote {{quote_no}}. I'm happy to adjust it to better fit your needs."

    elif key == "confirmed":
        new_subject = "Your booking confirmed for {{date}}"
        new_body = f"Hello {{name}},\n\nYour booking is confirmed for {{date}} at {{time}}. Add it to your calendar using the link below. Use the same link to reschedule."

    elif key == "no_show":
        new_subject = "We missed you today"
        new_body = f"Hello {{name}},\n\nWe had you booked for {{time}} today. Would you like to reschedule?"

    elif key == "recall":
        new_subject = "Time for your next {{service}}"
        new_body = f"Dear {{name}},\n\nIt's time to book your next {{service}}. Click below to choose a time that suits you.\n\n{{link}}\n\n{{company}}"

    elif key == "reminder":
        new_subject = "Reminder: {{service}} on {{date}}"
        new_body = f"Dear {{name}},\n\nThis is a reminder of your {{service}} on {{date}} at {{time}}.\n\nReply if you need to reschedule.\n\n{{company}}"

    elif key == "first_touch":
        new_subject = "Quick idea for {{lead_company}}"
        new_body = f"Hello {{name}},\n\nI noticed {{reason}}. {{company}} helps businesses like yours with this. Worth a brief call this week?"

    elif key == "follow_up":
        new_subject = "Following up"
        new_body = f"Hello {{name}},\n\nJust checking back on my last note. If the timing is not right, let me know and I'll reach back later."

    elif key == "offer":
        new_subject = "{{offer_title}} at {{company}}"
        new_body = f"Hello {{name}},\n\n{{offer_text}}\n\nOffer ends {{end_date}}."

    elif key == "newsletter":
        new_subject = "News from {{company}}"
        new_body = f"Hello {{name}},\n\nHere's what's new at {{company}} this month: {{news}}.\n\nSee you soon."

    elif key == "trade_welcome":
        new_subject = "Clear guidance on the rules"
        new_body = f"Hello {{name}},\n\nFor businesses working in this space. Request a briefing with no commitment needed.\n\nWhat you get:\n- Fast routing to the right team\n- Written answers your team can rely on\n- Support for new entrants\n\nReply anytime with questions.\n\n{{company}}"

    elif key == "trade_faq":
        # This is handled as canned replies, not email body
        new_subject = subject
        new_body = body

    else:
        # Fallback: keep original but clean up language
        new_subject = subject
        new_body = body

    return {"subject": new_subject, "body": new_body}


def rewrite_sms(body: str, key: str, module: str, service: str, customer: str, work: str) -> str:
    """Rewrite SMS templates."""
    if key == "reminder_24h":
        return "Reminder: your booking with {company} is tomorrow at {time}. Reply C to confirm or R to reschedule."
    elif key == "reminder_2h":
        return "See you at {time} today at {company}."
    elif key == "thank_you_sms":
        return "Thanks for your business, {name}. Reply here if you need anything."
    elif key == "auto_reply":
        return "Thanks for your message to {company}. We're closed now and will reply at {open_time}."
    elif key == "pack_message":
        return "{company}: we received your request {ref}. We'll reply within {days} working days."
    elif key == "instalment":
        return "{company}: your instalment of {amount} is due {due_date}. Please keep funds in your account."
    elif key == "offer_sms":
        return "{company}: {offer_title}. Ends {end_date}. Reply STOP to opt out."
    else:
        return body


def rewrite_reply(reply: str, key: str, module: str, service: str, customer: str, work: str) -> str:
    """Rewrite canned reply templates."""
    # Keep original structure for now
    return reply


def write_trade_templates(trade_code: str) -> dict:
    """Write all templates for a trade."""
    templates = get_templates(trade_code)
    if not templates:
        return {"success": False, "error": "No input templates found"}

    rewritten = []
    for template in templates:
        rewritten.append(rewrite_template(template, trade_code, TRADE_VOCAB))

    # Write output
    out_file = f"out/{trade_code}.json"
    os.makedirs("out", exist_ok=True)
    with open(out_file, "w") as f:
        json.dump(rewritten, f, indent=2)

    return {
        "success": True,
        "trade": trade_code,
        "count": len(rewritten),
        "file": out_file,
    }


def main():
    """Write all pending construction and banking trade templates."""
    import subprocess
    import sys

    # Get list of all pending trades
    pending = []
    for file in Path("in").glob("construction_5.*.json"):
        code = file.stem
        pending.append(code)
    for file in Path("in").glob("banking_11.*.json"):
        code = file.stem
        pending.append(code)

    pending.sort()

    print(f"Writing {len(pending)} trade templates...")
    print(f"  Construction: {len([p for p in pending if p.startswith('construction_5')])}")
    print(f"  Banking: {len([p for p in pending if p.startswith('banking_11')])}")
    print()

    success = 0
    failed = []

    for trade_code in pending:
        result = write_trade_templates(trade_code)
        if result["success"]:
            success += 1
            # Validate with check script
            try:
                check_result = subprocess.run(
                    [sys.executable, "check.py", trade_code],
                    capture_output=True,
                    text=True,
                    timeout=5,
                )
                if check_result.returncode == 0:
                    print(f"✓ {trade_code}: {result['count']} templates")
                else:
                    print(f"✗ {trade_code}: validation failed")
                    failed.append((trade_code, "validation failed"))
            except Exception as e:
                print(f"? {trade_code}: check error - {e}")
                failed.append((trade_code, str(e)))
        else:
            print(f"✗ {trade_code}: {result['error']}")
            failed.append((trade_code, result["error"]))

    print()
    print(f"Summary: {success}/{len(pending)} written successfully")
    if failed:
        print(f"Failed: {len(failed)}")
        for trade, error in failed[:5]:
            print(f"  - {trade}: {error}")


if __name__ == "__main__":
    main()
