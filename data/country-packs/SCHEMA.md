# Country pack format (v1)

One JSON file per country: `data/country-packs/<ISO2>.json`. Shared contract between the generator
(scripts/generate-country-packs.js), the installer (migration 116, `accounting.install_country_pack`)
and the onboarding wizard.

```json
{
  "schema_version": 1,
  "country": "AE",                       // ISO 3166-1 alpha-2
  "name": "United Arab Emirates",
  "status": "starter",                   // "starter" (AI generated, verify) | "verified" (partner signed off)
  "verified_by": null,                   // partner name when verified
  "generated_at": "2026-11-10",
  "locale": {
    "currency": "AED",                   // ISO 4217
    "languages": ["ar", "en"],
    "date_format": "DD/MM/YYYY",
    "number_format": "1,234.56",
    "fiscal_year_start": "01-01",        // MM-DD
    "week_start": "monday",
    "timezone": "Asia/Dubai"
  },
  "gaap": {
    "framework": "IFRS",                 // IFRS | IFRS_SME | local GAAP name
    "ifrs_status": "required",           // required | permitted | not_permitted
    "local_book_needed": false
  },
  "coa": [                               // local statutory accounts, each mapped to an ERP/IFRS account code
    { "code": "1101", "name": "Cash in hand", "type": "asset", "ifrs_code": "1000" }
  ],
  "taxes": [
    { "code": "VAT", "name": "VAT", "kind": "vat",        // vat | gst | sales_tax | excise | other
      "rates": [ { "category": "standard", "rate": 5, "from": "2018-01-01" },
                 { "category": "zero", "rate": 0, "from": "2018-01-01" },
                 { "category": "exempt", "rate": 0, "from": "2018-01-01" } ],
      "registration_threshold": 375000, "filing_frequency": "quarterly", "reverse_charge_b2b": true }
  ],
  "withholding": [ { "service": "non_resident_services", "rate": 0, "note": "" } ],
  "corporate_tax": { "rate": 9, "threshold": 375000, "note": "" },
  "einvoicing": { "mandate": "planned", "system": "UAE FTA e-invoicing (Peppol)", "from": "2026-07-01",
                  "format": "peppol_pint_ae", "aggregator_supported": true },
  "invoice_requirements": ["seller TRN", "buyer TRN for B2B", "tax amount per line", "Arabic or English"],
  "payroll": { "social_security": [ { "name": "GPSSA (nationals only)", "employer_pct": 12.5, "employee_pct": 5 } ],
               "end_of_service": "21 days basic pay per year for first 5 years, 30 days after",
               "income_tax": "none" },
  "holidays": [ { "date": "2026-12-02", "name": "National Day" } ],
  "banking": { "payment_file_formats": ["WPS SIF", "SWIFT MT103"], "iban": true },
  "sources": ["https://..."],
  "verify_notes": ["Corporate tax small business relief rules change often"]
}
```

Rules: all rates are percentages (5 = 5%). Unknown values are `null`, never guessed silently; put doubts in
`verify_notes`. Every `coa[].ifrs_code` must be one of the ERP account codes (see migration files, e.g. 1000,
1200, 1250, 1400, 1500, 1800, 2000, 2100, 2160, 2170, 2200, 2400, 2500, 2550, 2600, 2700, 3100, 3200, 4000,
5000, 6000, 6100, 6200, 7100, 7200, 8000).
