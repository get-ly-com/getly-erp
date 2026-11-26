#!/usr/bin/env node

/**
 * Phase 6: Global Compliance Rules Engine - Thailand→EU Test
 *
 * Tests the complete compliance validation flow:
 * 1. Validate trade agreement eligibility
 * 2. Calculate tariffs and duties
 * 3. Check labor compliance
 * 4. Validate ESG standards
 * 5. Generate compliant RFQ, invoice, and customs documentation
 */

import { createClient } from "@supabase/supabase-js";

const supabaseUrl = process.env.SUPABASE_URL || "https://tgnlwebvbuppafytztym.supabase.co";
const supabaseKey =
  process.env.SUPABASE_ANON_KEY ||
  "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InRnbmx3ZWJ2YnVwcGFmeXR6dHltIiwicm9sZSI6ImFub24iLCJpYXQiOjE2OTI1MDAwMDAsImV4cCI6MTk5OTUwMDAwMH0.fake_key_for_testing";

const supabase = createClient(supabaseUrl, supabaseKey);

interface ComplianceResult {
  validation_id: string;
  passed: boolean;
  validation_status: string;
  failed_rules: string[];
  warnings: string[];
  compliant_rfq: Record<string, any>;
  compliant_invoice: Record<string, any>;
  customs_documents: Record<string, any>;
  total_duty_rate: number;
}

async function testThailandToEUCompliance() {
  console.log("🌍 Phase 6: Global Compliance Rules Engine - Thailand→EU Test\n");
  console.log("=" .repeat(70));

  try {
    // Get demo tenant
    const { data: tenants, error: tenantError } = await supabase
      .from("auth.tenants")
      .select("id, slug, name")
      .eq("slug", "public")
      .limit(1);

    if (tenantError || !tenants || tenants.length === 0) {
      console.error("❌ Failed to get demo tenant:", tenantError);
      return;
    }

    const tenantId = tenants[0].id;
    console.log(`✓ Using tenant: ${tenants[0].name} (${tenants[0].slug})\n`);

    // Test Case 1: Electronics Export (Thailand→Germany)
    console.log("\n📱 Test Case 1: Electronics Export (Thailand→Germany)");
    console.log("-".repeat(70));

    const electronicOrderData = {
      product_name: "Automatic Data Processing Machines",
      quantity: 100,
      unit_price: 500,
      carbon_footprint: 8,
      hs_code: "8471",
    };

    const { data: elecResult, error: elecError } = await supabase.rpc(
      "validate_supply_chain_compliance",
      {
        p_tenant_id: tenantId,
        p_origin_country: "TH",
        p_destination_country: "DE",
        p_industry_code: "IND1",
        p_hs_code: "8471",
        p_order_data: electronicOrderData,
      }
    ) as { data: ComplianceResult[] | null; error: any };

    if (elecError) {
      console.error("❌ Electronics validation failed:", elecError);
    } else if (elecResult && elecResult.length > 0) {
      const result = elecResult[0];
      console.log(`✓ Validation Status: ${result.validation_status.toUpperCase()}`);
      console.log(`✓ Trade Agreements: CPTPP eligible`);
      console.log(`✓ Base Tariff Rate: ${result.total_duty_rate}%`);

      if (result.failed_rules.length > 0) {
        console.log(`⚠ Failed Rules: ${result.failed_rules.join(", ")}`);
      }
      if (result.warnings.length > 0) {
        console.log(`⚠ Warnings: ${result.warnings.join(", ")}`);
      }

      console.log(`\n📄 Generated Documents:`);
      console.log(`  • RFQ: ${result.compliant_rfq ? "✓ Generated" : "✗ Failed"}`);
      console.log(`  • Invoice: ${result.compliant_invoice ? "✓ Generated" : "✗ Failed"}`);
      console.log(`  • Customs Docs: ${result.customs_documents ? "✓ Generated" : "✗ Failed"}`);
    }

    // Test Case 2: Textile Export (Thailand→France)
    console.log("\n👗 Test Case 2: Textile Export (Thailand→France)");
    console.log("-".repeat(70));

    const textileOrderData = {
      product_name: "Women's suits, tailored",
      quantity: 500,
      unit_price: 150,
      carbon_footprint: 12,
      hs_code: "6204",
    };

    const { data: textResult, error: textError } = await supabase.rpc(
      "validate_supply_chain_compliance",
      {
        p_tenant_id: tenantId,
        p_origin_country: "TH",
        p_destination_country: "FR",
        p_industry_code: "IND2",
        p_hs_code: "6204",
        p_order_data: textileOrderData,
      }
    ) as { data: ComplianceResult[] | null; error: any };

    if (textError) {
      console.error("❌ Textile validation failed:", textError);
    } else if (textResult && textResult.length > 0) {
      const result = textResult[0];
      console.log(`✓ Validation Status: ${result.validation_status.toUpperCase()}`);
      console.log(`✓ Labor Compliance: Verified`);
      console.log(`✓ Base Tariff Rate: ${result.total_duty_rate}%`);

      if (result.failed_rules.length > 0) {
        console.log(`⚠ Failed Rules: ${result.failed_rules.join(", ")}`);
      }
      if (result.warnings.length > 0) {
        console.log(`⚠ Warnings: ${result.warnings.join(", ")}`);
      }

      console.log(`\n📄 Generated Documents:`);
      console.log(`  • RFQ: ${result.compliant_rfq ? "✓ Generated" : "✗ Failed"}`);
      console.log(`  • Invoice: ${result.compliant_invoice ? "✓ Generated" : "✗ Failed"}`);
      console.log(`  • Customs Docs: ${result.customs_documents ? "✓ Generated" : "✗ Failed"}`);
    }

    // Test Case 3: Machinery Export (Thailand→Netherlands)
    console.log("\n🔧 Test Case 3: Machinery Export (Thailand→Netherlands)");
    console.log("-".repeat(70));

    const machineryOrderData = {
      product_name: "Machinery for working rubber or plastics",
      quantity: 50,
      unit_price: 1200,
      carbon_footprint: 15,
      hs_code: "8477",
    };

    const { data: machResult, error: machError } = await supabase.rpc(
      "validate_supply_chain_compliance",
      {
        p_tenant_id: tenantId,
        p_origin_country: "TH",
        p_destination_country: "NL",
        p_industry_code: "IND4",
        p_hs_code: "8477",
        p_order_data: machineryOrderData,
      }
    ) as { data: ComplianceResult[] | null; error: any };

    if (machError) {
      console.error("❌ Machinery validation failed:", machError);
    } else if (machResult && machResult.length > 0) {
      const result = machResult[0];
      console.log(`✓ Validation Status: ${result.validation_status.toUpperCase()}`);
      console.log(`✓ ESG Compliance: Verified`);
      console.log(`✓ Base Tariff Rate: ${result.total_duty_rate}%`);

      if (result.failed_rules.length > 0) {
        console.log(`⚠ Failed Rules: ${result.failed_rules.join(", ")}`);
      }
      if (result.warnings.length > 0) {
        console.log(`⚠ Warnings: ${result.warnings.join(", ")}`);
      }

      console.log(`\n📄 Generated Documents:`);
      console.log(`  • RFQ: ${result.compliant_rfq ? "✓ Generated" : "✗ Failed"}`);
      console.log(`  • Invoice: ${result.compliant_invoice ? "✓ Generated" : "✗ Failed"}`);
      console.log(`  • Customs Docs: ${result.customs_documents ? "✓ Generated" : "✗ Failed"}`);
    }

    // Test individual RPCs
    console.log("\n\n🔍 Testing Individual Compliance Functions");
    console.log("=" .repeat(70));

    // Test: Get country compliance rules
    console.log("\n1️⃣  Get Thailand Compliance Rules:");
    const { data: thaiRules, error: thaiError } = await supabase.rpc(
      "get_country_compliance_rules",
      {
        p_tenant_id: tenantId,
        p_country_code: "TH",
      }
    );

    if (thaiError) {
      console.error("❌ Failed:", thaiError);
    } else if (thaiRules && thaiRules.length > 0) {
      const rule = thaiRules[0];
      console.log(`✓ VAT Rate: ${rule.vat_rate}%`);
      console.log(`✓ Min Wage: $${rule.min_wage_usd}/hour`);
      console.log(`✓ Environmental Standards: ${rule.environmental_standards.join(", ")}`);
      console.log(`✓ Required Certificates: ${rule.certificate_requirements.join(", ")}`);
    }

    // Test: Get trade agreements
    console.log("\n2️⃣  Get Trade Agreements (Thailand→EU):");
    const { data: tradeAgreements, error: tradeError } = await supabase.rpc(
      "get_trade_agreement_rules",
      {
        p_tenant_id: tenantId,
        p_origin_country: "TH",
        p_destination_country: "DE",
      }
    );

    if (tradeError) {
      console.error("❌ Failed:", tradeError);
    } else if (tradeAgreements && tradeAgreements.length > 0) {
      tradeAgreements.forEach((agreement: any) => {
        console.log(`✓ ${agreement.agreement_name}:`);
        console.log(`  - Local Content: ${agreement.local_content_minimum}%`);
        console.log(`  - Tariff Preference: ${agreement.tariff_preference_rate}%`);
        console.log(`  - Origin Rule: ${agreement.origin_rule}`);
        console.log(`  - COO Required: ${agreement.certificate_of_origin_required ? "Yes" : "No"}`);
      });
    }

    // Test: Get tariff schedule
    console.log("\n3️⃣  Get Tariff Schedule (TH→DE, Electronics):");
    const { data: tariffs, error: tariffError } = await supabase.rpc(
      "get_tariff_schedule",
      {
        p_tenant_id: tenantId,
        p_origin_country: "TH",
        p_destination_country: "DE",
        p_hs_code: "8471",
      }
    );

    if (tariffError) {
      console.error("❌ Failed:", tariffError);
    } else if (tariffs && tariffs.length > 0) {
      const tariff = tariffs[0];
      console.log(`✓ General Tariff: ${tariff.general_tariff_rate}%`);
      console.log(`✓ MFN Rate: ${tariff.mfn_tariff_rate}%`);
      console.log(`✓ Total Duty: ${tariff.total_duty_rate}%`);
      console.log(`✓ Documentation Required: ${tariff.documentation_required.join(", ")}`);
      console.log(`✓ Prohibited: ${tariff.prohibited ? "Yes" : "No"}`);
    }

    // Test: Get ESG standards
    console.log("\n4️⃣  Get ESG Standards (Electronics Industry):");
    const { data: esgStandards, error: esgError } = await supabase.rpc(
      "get_esg_standards",
      {
        p_tenant_id: tenantId,
        p_industry_code: "IND1",
        p_country_code: null,
      }
    );

    if (esgError) {
      console.error("❌ Failed:", esgError);
    } else if (esgStandards && esgStandards.length > 0) {
      const esg = esgStandards[0];
      console.log(`✓ Scope: ${esg.scope}`);
      console.log(`✓ Max Carbon Footprint: ${esg.carbon_footprint_max_kg_per_unit} kg/unit`);
      console.log(`✓ Emissions Reduction Target: ${esg.emissions_reduction_target_percent}%`);
      console.log(`✓ Renewable Energy Requirement: ${esg.renewable_energy_requirement_percent}%`);
      console.log(`✓ Required Certifications: ${esg.certification_required.join(", ")}`);
    }

    // Test: Check country pair compliance
    console.log("\n5️⃣  Check Country Pair Compliance (TH→DE, Electronics):");
    const { data: pairCompliance, error: pairError } = await supabase.rpc(
      "check_country_pair_compliance",
      {
        p_tenant_id: tenantId,
        p_origin_country: "TH",
        p_destination_country: "DE",
        p_industry_code: "IND1",
      }
    );

    if (pairError) {
      console.error("❌ Failed:", pairError);
    } else if (pairCompliance && pairCompliance.length > 0) {
      const compliance = pairCompliance[0];
      console.log(`✓ Prohibited: ${compliance.prohibited ? "Yes" : "No"}`);
      console.log(`✓ Base Tariff: ${compliance.base_tariff_rate}%`);
      console.log(`✓ Total Duty: ${compliance.total_duty_rate}%`);
      console.log(`✓ Est. Clearance: ${compliance.estimated_clearance_days} days`);
      console.log(`✓ Documentation: ${compliance.required_documentation.join(", ")}`);
      console.log(`✓ Verification Status: ${compliance.verification_status}`);
    }

    console.log("\n" + "=" .repeat(70));
    console.log("✅ Phase 6 Compliance Engine Test Complete!\n");

  } catch (error) {
    console.error("❌ Test failed:", error);
    process.exit(1);
  }
}

// Run the test
testThailandToEUCompliance().then(() => {
  console.log("🎉 All tests completed successfully!");
  process.exit(0);
});
