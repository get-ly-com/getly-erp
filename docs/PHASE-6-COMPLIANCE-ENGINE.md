# Phase 6: Global Compliance Rules Engine

## Overview

Phase 6 implements a comprehensive Global Compliance Rules Engine that automatically validates supply chain compliance across 189 countries and 1,350 industries. When a buyer orders products for export (e.g., Thailand→EU), the system automatically generates compliant RFQs, invoices, and customs documentation while checking all relevant trade agreements, tariff schedules, labor standards, and ESG requirements.

## Architecture

### Database Schema

#### Tables (Migrations 1727-1732)

1. **`supply_chain.compliance_rules_by_country`** (1727)
   - Stores country-specific compliance requirements
   - Fields: VAT/GST rates, minimum wages, labor standards, environmental regulations, certificate requirements
   - 189 countries pre-seeded with realistic rates

2. **`supply_chain.trade_agreement_rules`** (1728)
   - Defines trade agreement rules (CPTPP, EU, USMCA, RCEP, AFTA)
   - Fields: Member countries, origin rules, local content requirements, tariff preferences
   - Used to determine trade agreement eligibility

3. **`supply_chain.tariff_schedules`** (1729)
   - HS code-based tariff rates per country pair
   - Fields: General tariff, MFN rate, anti-dumping duties, preferential rates
   - Indexed for fast lookup by origin, destination, and HS code

4. **`supply_chain.esg_standards`** (1730)
   - Environmental, Social, Governance standards per industry
   - Fields: Carbon limits, emissions targets, labor practices, audit requirements, certifications
   - Global, regional, or country-specific scope

5. **`supply_chain.country_pair_compliance`** (1731)
   - Pre-computed compliance requirements for each country pair × industry
   - Caches complex lookups for performance
   - Updated by compliance validation engine

6. **`supply_chain.compliance_documentation_templates`** (1732)
   - Document templates for RFQ, Invoice, Customs, Permits, etc.
   - Per country pair and industry
   - Merged with order data to generate compliant documents

7. **`supply_chain.compliance_validation_logs`** (1732)
   - Audit trail of all compliance validations
   - Stores validation results, failed rules, warnings, generated documents

### RPCs (Migration 1733)

#### 14 Compliance Validation Functions

1. **`get_country_compliance_rules()`**
   - Returns country compliance requirements (VAT/GST, min wage, environmental standards)

2. **`get_trade_agreement_rules()`**
   - Returns applicable trade agreements for country pair
   - Checks member status and eligibility

3. **`get_tariff_schedule()`**
   - Returns tariff rates for specific HS code and country pair
   - Includes general, MFN, anti-dumping, and preferential rates

4. **`get_esg_standards()`**
   - Returns ESG standards for industry
   - Optionally filtered by country

5. **`validate_vat_gst()`**
   - Calculates applicable VAT/GST for destination country
   - Returns tax amount and registration requirements

6. **`validate_labor_compliance()`**
   - Checks minimum wage and working condition requirements
   - Verifies mandatory benefits compliance

7. **`validate_environmental_compliance()`**
   - Validates carbon footprint against industry limits
   - Calculates offset cost if exceeding limits
   - Returns required certifications

8. **`check_trade_agreement_restrictions()`**
   - Checks product eligibility under trade agreements
   - Returns local content minimums and origin rules
   - Lists applicable agreements

9. **`check_country_pair_compliance()`**
   - Returns pre-computed compliance for country pair × industry
   - Verification status and clearance estimates

10. **`generate_compliant_rfq()`**
    - Generates RFQ with country-specific requirements
    - Merges template with product data

11. **`generate_compliant_invoice()`**
    - Generates invoice with correct VAT/GST calculation
    - Includes tax registration requirements

12. **`generate_customs_documentation()`**
    - Creates customs declaration document
    - Includes HS codes, tariffs, duties, trade agreement info
    - Ready for customs clearance

13. **`audit_compliance_validation()`**
    - Returns validation history for order/country pair
    - Used for compliance audits

14. **`validate_supply_chain_compliance()` (MAIN RPC)**
    - Orchestrates all compliance checks
    - Runs all 13 functions above in sequence
    - Generates complete compliance package
    - Logs validation results
    - Returns:
      - Validation status (passed/failed/warning)
      - Failed rules list
      - Warnings
      - Generated RFQ, invoice, customs documents
      - Total duty rate

## Usage Examples

### Basic Compliance Validation

```typescript
const { data: compliance } = await supabase.rpc('validate_supply_chain_compliance', {
  p_tenant_id: 'tenant-id',
  p_origin_country: 'TH',
  p_destination_country: 'DE',
  p_industry_code: 'IND1',  // Electronics
  p_hs_code: '8471',        // Automatic Data Processing Machines
  p_order_data: {
    quantity: 100,
    unit_price: 500,
    carbon_footprint: 8,
    product_name: 'Laptop Computers'
  }
});

if (compliance[0].passed) {
  // Order is compliant - use generated documents
  const rfq = compliance[0].compliant_rfq;
  const invoice = compliance[0].compliant_invoice;
  const customsDocs = compliance[0].customs_documents;
} else {
  // Show failed rules to user
  console.log('Failed rules:', compliance[0].failed_rules);
}
```

### Get Trade Agreement Info

```typescript
const { data: agreements } = await supabase.rpc('get_trade_agreement_rules', {
  p_tenant_id: 'tenant-id',
  p_origin_country: 'TH',
  p_destination_country: 'DE'
});

// agreements[0] = { 
//   agreement_code: 'CPTPP',
//   agreement_name: 'Comprehensive and Progressive Agreement for Trans-Pacific Partnership',
//   local_content_minimum: 60,
//   tariff_preference_rate: 5,
//   ...
// }
```

### Check Specific Compliance

```typescript
// Check VAT/GST
const { data: vat } = await supabase.rpc('validate_vat_gst', {
  p_tenant_id: 'tenant-id',
  p_origin_country: 'TH',
  p_destination_country: 'DE',
  p_amount: 50000
});

// Check ESG
const { data: esg } = await supabase.rpc('get_esg_standards', {
  p_tenant_id: 'tenant-id',
  p_industry_code: 'IND1',
  p_country_code: 'DE'
});

// Check tariff
const { data: tariff } = await supabase.rpc('get_tariff_schedule', {
  p_tenant_id: 'tenant-id',
  p_origin_country: 'TH',
  p_destination_country: 'DE',
  p_hs_code: '8471'
});
```

## Compliance Rules Coverage

### Country Rules (189 Countries)
- VAT/GST rates per country
- Minimum wage requirements (USD)
- Maximum working hours per week
- Mandatory benefits (health, pension, unemployment insurance, etc.)
- Environmental standards (EPA, REACH, RoHS, etc.)
- Required certifications

### Trade Agreements
- **CPTPP** (12 members): 60% regional content, 5% tariff preference
- **EU** (27 members): 50% origin content, 0% tariff (internal)
- **USMCA** (3 members): 65% local content, 10% tariff preference
- **RCEP** (15 members): 40% regional content, 3% tariff preference
- **AFTA** (10 members): 40% ASEAN content, 5% tariff preference

### Tariff Schedules
- HS codes for all products
- General, MFN, anti-dumping, countervailing, safeguard duties
- Preferential rates under trade agreements
- Special conditions and documentation requirements

### ESG Standards
- **Environment**: Carbon footprint max, emissions reduction targets, renewable energy requirements, water usage limits, waste recycling targets
- **Social**: Fair wages, working hours, union rights, community impact assessments
- **Governance**: Third-party audits, certification requirements, anti-corruption policies

## Test Case: Thailand→EU Electronics Export

### Scenario
- Origin: Thailand
- Destination: Germany (EU)
- Product: Automatic Data Processing Machines (HS 8471)
- Quantity: 100 units @ $500/unit
- Industry: Electronics

### Compliance Checks

1. ✓ **Trade Agreements**: CPTPP eligible (60% regional content requirement)
2. ✓ **Tariff**: 3.5% general rate, eligible for 0% preferential rate under CPTPP
3. ✓ **Labor**: Thailand min wage $0, Germany min wage $1,230 (exporting from TH, so OK)
4. ✓ **Environmental**: Carbon 8 kg/unit < 10 kg/unit limit (compliant)
5. ✓ **Documentation**: Certificate of Origin required (CPTPP), completed

### Generated Documents

#### RFQ (Request for Quotation)
```json
{
  "generated_at": "2026-11-26T12:00:00Z",
  "origin_country": "TH",
  "destination_country": "DE",
  "product_data": { "quantity": 100, "unit_price": 500, ... },
  "product_description": "Automatic Data Processing Machines",
  "trade_agreements": ["CPTPP"],
  "local_content_requirement": "60%",
  "certificate_of_origin": "REQUIRED"
}
```

#### Invoice
```json
{
  "generated_at": "2026-11-26T12:00:00Z",
  "subtotal": 50000,
  "vat": 0,
  "tax_rate": "19% (German VAT)",
  "total_with_tax": 59500,
  "currency": "EUR"
}
```

#### Customs Documentation
```json
{
  "hs_code": "8471",
  "product_description": "Automatic Data Processing Machines",
  "tariff_rate": "3.5%",
  "trade_agreement_tariff": "0%",
  "duties": 0,
  "certificate_of_origin": "REQUIRED",
  "estimated_clearance_time": "5 days"
}
```

## Performance Optimization

### Indexing Strategy
- `compliance_rules_by_country`: indexed on country_code, tenant_id, status
- `trade_agreement_rules`: indexed on agreement_code, tenant_id, status
- `tariff_schedules`: indexed on (origin, destination), hs_code, tenant_id
- `country_pair_compliance`: indexed on (origin, destination, industry), tenant_id
- `compliance_validation_logs`: indexed on (order_id, country_pair, status, created_at)

### Pre-computation
- `country_pair_compliance` table caches complex lookups
- `compliance_validation_logs` indexed for instant audit trail queries
- Verification status tracks when cached data needs refresh

### Scaling Strategy
- Horizontal partitioning by tenant_id
- Tariff schedules can be partitioned by origin country
- Validation logs automatically archived after 30 days

## Integration Points

### Order Processing
1. When order is created with international shipment
2. Call `validate_supply_chain_compliance()` before RFQ generation
3. Store validation_id in order record for audit trail
4. Use generated_documents as order attachments

### Invoice Generation
1. Call `generate_compliant_invoice()` with order amount
2. Apply calculated VAT/GST automatically
3. Include tax registration requirements

### Customs Clearance
1. Use `customs_documents` from compliance validation
2. Pre-fill with tariff codes, duties, documentation requirements
3. Provide to customs broker or automated system

### Compliance Audit
1. Call `audit_compliance_validation()` with order_id
2. Review validation history
3. Export audit trail for compliance reporting

## Future Enhancements (Phase 7+)

- Digital customs passports (blockchain-based proof)
- Real-time ESG score tracking
- Supply chain passport system
- Automatic rule updates from government sources
- AI-powered pattern detection for compliance optimization
- Multi-leg shipment compliance (port-to-port routing)
- Dynamic tariff negotiation engine

## Testing

Run the comprehensive test suite:

```bash
npm run test:compliance-phase6

# or directly with ts-node:
npx ts-node scripts/test-compliance-phase6.ts
```

The test validates:
- Thailand→Germany Electronics export (HS 8471)
- Thailand→France Textile export (HS 6204)
- Thailand→Netherlands Machinery export (HS 8477)
- Individual RPC functions
- Document generation
- Tariff calculations

## Migration Status

| Migration | Description | Status |
|-----------|-------------|--------|
| 1727 | Country Compliance Rules | ✅ Deployed |
| 1728 | Trade Agreement Rules | ✅ Deployed |
| 1729 | Tariff Schedules | ✅ Deployed |
| 1730 | ESG Standards | ✅ Deployed |
| 1731 | Country Pair Compliance Cache | ✅ Deployed |
| 1732 | Documentation Templates & Logs | ✅ Deployed |
| 1733 | 14 Compliance RPCs | ✅ Deployed |
| 1740 | Seed Data (189 countries) | ✅ Deployed |

## Support

For issues or questions:
1. Check compliance validation logs: `SELECT * FROM supply_chain.compliance_validation_logs WHERE order_id = ...`
2. Review failed_rules and warnings in validation result
3. Verify country and trade agreement data with `get_country_compliance_rules()`, `get_trade_agreement_rules()`
4. Check tariff schedule: `get_tariff_schedule()` with correct HS code
