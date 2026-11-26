/**
 * Governance OS Integration Layer
 * Connects all 4 phases: Predictive → Ecosystem → AI Intelligence → Insurance/Pricing
 */

import { createClient } from "@supabase/supabase-js";
import Stripe from "stripe";

const supabase = createClient(
  process.env.SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);
const stripe = new Stripe(process.env.STRIPE_SECRET_KEY!);

// ============================================================
// PHASE 1: Real-time Transaction Compliance Verification
// ============================================================

export async function verifyTransactionCompliance(
  tenantId: bigint,
  companyId: bigint,
  transactionId: bigint,
  transactionAmount: number,
  countryCode: string,
  industryId: bigint
) {
  try {
    // 1. Check all applicable regulations for this company
    const { data: regulations } = await supabase
      .from("governance_regulations")
      .select("id, rule_description, executable_code, severity")
      .eq("country_code", countryCode)
      .eq("industry_id", industryId);

    if (!regulations) return { compliant: false, violations: [] };

    // 2. Check each regulation against transaction
    const violations: string[] = [];
    let complianceScore = 100;

    for (const reg of regulations) {
      // Execute compliance rule (simplified)
      const ruleCode = JSON.parse(reg.executable_code || "{}");
      const violates = executeComplianceRule(ruleCode, {
        amount: transactionAmount,
        companyId,
      });

      if (violates) {
        violations.push(reg.rule_description);
        complianceScore -= Math.min(10, 5 * reg.severity);
      }
    }

    // 3. Generate cryptographic compliance token
    const complianceToken = generateComplianceToken({
      transactionId,
      tenantId,
      companyId,
      violations: violations.length,
      complianceScore,
    });

    // 4. Log to audit trail
    await supabase.from("governance_transaction_audit_trail").insert({
      tenant_id: tenantId,
      company_id: companyId,
      transaction_id: transactionId,
      transaction_amount: transactionAmount,
      country_code: countryCode,
      industry_id: industryId,
      compliance_checks_run: regulations.map((r) => r.id),
      violations_found: violations,
      compliance_score: Math.max(0, complianceScore),
      compliance_status: violations.length === 0 ? "compliant" : "violation",
      evidence_token: complianceToken,
      audit_timestamp: new Date(),
    });

    return {
      compliant: violations.length === 0,
      violations,
      complianceScore: Math.max(0, complianceScore),
      complianceToken,
    };
  } catch (error) {
    console.error("Compliance verification error:", error);
    return { compliant: false, violations: ["System error"] };
  }
}

// ============================================================
// PHASE 1: 90-Day Violation Prediction
// ============================================================

export async function predictViolations90Days(
  tenantId: bigint,
  companyId: bigint
) {
  try {
    // Get company's compliance history
    const { data: auditTrail } = await supabase
      .from("governance_transaction_audit_trail")
      .select("violations_found, compliance_score, audit_timestamp")
      .eq("tenant_id", tenantId)
      .eq("company_id", companyId)
      .order("audit_timestamp", { ascending: false })
      .limit(100);

    if (!auditTrail || auditTrail.length === 0) {
      return { predictions: [] };
    }

    // Run ML model (simplified - use pattern matching)
    const predictions = analyzeCompliancePatterns(auditTrail);

    // Store predictions
    for (const pred of predictions) {
      await supabase.from("governance_violation_predictions").insert({
        tenant_id: tenantId,
        company_id: companyId,
        predicted_violation_type: pred.type,
        violation_severity: pred.severity,
        estimated_violation_date: pred.date,
        days_ahead: pred.daysAhead,
        confidence_score: pred.confidence,
        prevention_actions: pred.actions,
        predicted_penalty: pred.penalty,
        model_version: "1.0",
      });
    }

    return { predictions };
  } catch (error) {
    console.error("Violation prediction error:", error);
    return { predictions: [] };
  }
}

// ============================================================
// PHASE 2: Ecosystem Partner Governance
// ============================================================

export async function onboardEcosystemPartner(
  tenantId: bigint,
  partnerId: bigint,
  partnerName: string,
  industryId: bigint,
  countryCode: string
) {
  try {
    // Create partner record
    const { data: partner } = await supabase
      .from("governance_ecosystem_partners")
      .insert({
        tenant_id: tenantId,
        partner_id: partnerId,
        partner_name: partnerName,
        industry_id: industryId,
        country_code: countryCode,
        status: "active",
      })
      .select()
      .single();

    // Initialize compliance score
    await supabase.from("governance_partner_compliance_scores").insert({
      partner_id: partner.id,
      compliance_score: 100,
      score_valid_until: new Date(Date.now() + 30 * 24 * 60 * 60 * 1000),
    });

    return { success: true, partner };
  } catch (error) {
    console.error("Partner onboarding error:", error);
    return { success: false };
  }
}

export async function calculatePartnerComplianceScore(
  partnerId: bigint
): Promise<number> {
  try {
    // Calculate based on transaction history and audit findings
    const { data: auditTrail } = await supabase
      .from("governance_transaction_audit_trail")
      .select("violations_found, compliance_score")
      .eq("company_id", partnerId)
      .order("audit_timestamp", { ascending: false })
      .limit(50);

    if (!auditTrail || auditTrail.length === 0) return 100;

    const avgScore =
      auditTrail.reduce((acc, t) => acc + t.compliance_score, 0) /
      auditTrail.length;

    // Update partner score
    await supabase
      .from("governance_partner_compliance_scores")
      .update({
        compliance_score: Math.round(avgScore),
        score_timestamp: new Date(),
      })
      .eq("partner_id", partnerId);

    return Math.round(avgScore);
  } catch (error) {
    console.error("Score calculation error:", error);
    return 0;
  }
}

export async function generateComplianceToken(
  companyId: bigint,
  tenantId: bigint
): Promise<string> {
  try {
    // Get current compliance score
    const { data: metrics } = await supabase
      .from("governance_outcome_pricing_metrics")
      .select("compliance_score")
      .eq("tenant_id", tenantId)
      .eq("company_id", companyId)
      .order("billing_period_end", { ascending: false })
      .limit(1)
      .single();

    const complianceScore = metrics?.compliance_score || 100;

    // Generate token
    const tokenData = {
      companyId,
      tenantId,
      complianceScore,
      issuedAt: new Date(),
      expiresAt: new Date(Date.now() + 365 * 24 * 60 * 60 * 1000),
    };

    const tokenHash = generateHash(JSON.stringify(tokenData));

    // Store token
    await supabase.from("governance_compliance_tokens").insert({
      token_id: tokenHash,
      issuer_tenant_id: tenantId,
      issuer_company_id: companyId,
      verification_type: "compliance_certificate",
      token_data: JSON.stringify(tokenData),
      token_hash: tokenHash,
      expires_at: tokenData.expiresAt,
    });

    return tokenHash;
  } catch (error) {
    console.error("Token generation error:", error);
    return "";
  }
}

// ============================================================
// PHASE 3: AI Co-Pilot Integration (Runs Industry Agents)
// ============================================================

export async function runAICopilotsForAllIndustries() {
  try {
    // Get all configured AI agents
    const { data: agents } = await supabase
      .from("governance_ai_agent_config")
      .select("*")
      .eq("enabled", true);

    if (!agents) return { runs: 0 };

    const runIds = [];

    for (const agent of agents) {
      // Create run record
      const { data: run } = await supabase
        .from("governance_ai_copilot_runs")
        .insert({
          industry_id: agent.industry_id,
          country_code: agent.country_code,
          status: "running",
        })
        .select()
        .single();

      runIds.push(run.id);

      // Trigger AI agent (async)
      triggerAIAgent(agent.industry_id, agent.country_code, run.id).catch(
        (e) => console.error("AI agent error:", e)
      );
    }

    return { runs: runIds.length };
  } catch (error) {
    console.error("AI copilot runner error:", error);
    return { runs: 0 };
  }
}

async function triggerAIAgent(
  industryId: bigint,
  countryCode: string,
  runId: bigint
) {
  // Placeholder: Would call Claude API to generate regulatory insights
  // For now, generate mock insights
  const insights = [
    {
      title: `Regulatory Update for ${countryCode}`,
      description: "New compliance requirements detected",
      confidence: 85,
    },
  ];

  for (const insight of insights) {
    await supabase.from("governance_ai_copilot_insights").insert({
      industry_id: industryId,
      country_code: countryCode,
      insight_type: "regulation_change",
      insight_title: insight.title,
      insight_description: insight.description,
      confidence_score: insight.confidence,
      generated_by_run_id: runId,
      status: "active",
    });
  }

  // Mark run as completed
  await supabase
    .from("governance_ai_copilot_runs")
    .update({
      status: "completed",
      execution_end: new Date(),
      insights_generated: insights.length,
    })
    .eq("id", runId);
}

// ============================================================
// PHASE 4: Outcome-Based Pricing & Revenue Calculation
// ============================================================

export async function calculateOutcomePricing(
  tenantId: bigint,
  companyId: bigint,
  billingPeriodEnd: Date
) {
  try {
    // Get subscription contract
    const { data: contract } = await supabase
      .from("governance_subscription_contracts")
      .select("*")
      .eq("tenant_id", tenantId)
      .eq("company_id", companyId)
      .eq("status", "active")
      .single();

    if (!contract) return { revenue: 0 };

    // Count violations prevented
    const { count: violationsPrevented } = await supabase
      .from("governance_penalty_prevention_records")
      .select("*", { count: "exact", head: true })
      .eq("tenant_id", tenantId)
      .eq("company_id", companyId)
      .gte(
        "prevented_at",
        new Date(billingPeriodEnd.getTime() - 30 * 24 * 60 * 60 * 1000)
      );

    // Calculate penalties avoided
    const { data: penalties } = await supabase
      .from("governance_penalty_prevention_records")
      .select("predicted_penalty_amount")
      .eq("tenant_id", tenantId)
      .eq("company_id", companyId)
      .gte(
        "prevented_at",
        new Date(billingPeriodEnd.getTime() - 30 * 24 * 60 * 60 * 1000)
      );

    const totalPenaltiesPrevented =
      penalties?.reduce((sum, p) => sum + (p.predicted_penalty_amount || 0), 0) ||
      0;

    // Calculate revenue based on tier
    let totalRevenue = contract.passive_base_monthly || 0;

    if (contract.pricing_tier === "passive") {
      totalRevenue +=
        (violationsPrevented || 0) * (contract.passive_per_violation || 100);
    } else if (contract.pricing_tier === "active") {
      totalRevenue += totalPenaltiesPrevented * 0.2; // 20% of penalties
    } else if (contract.pricing_tier === "enterprise") {
      totalRevenue += totalPenaltiesPrevented * 0.15; // 15% of fines
    }

    // Store metrics
    const { data: metrics } = await supabase
      .from("governance_outcome_pricing_metrics")
      .insert({
        tenant_id: tenantId,
        company_id: companyId,
        billing_period_start: new Date(
          billingPeriodEnd.getTime() - 30 * 24 * 60 * 60 * 1000
        ),
        billing_period_end: billingPeriodEnd,
        pricing_tier: contract.pricing_tier,
        violations_prevented_count: violationsPrevented || 0,
        violations_prevented_revenue:
          ((violationsPrevented || 0) * 100).toFixed(2),
        penalties_prevented_amount: totalPenaltiesPrevented,
        penalties_avoided_revenue: (totalPenaltiesPrevented * 0.2).toFixed(2),
        base_fee: contract.passive_base_monthly || 20000,
        total_outcome_revenue: totalRevenue.toFixed(2),
        total_billed: totalRevenue.toFixed(2),
      })
      .select()
      .single();

    // Create Stripe invoice via outcome pricing
    if (totalRevenue > 0 && process.env.STRIPE_SECRET_KEY) {
      await createOutcomeBasedInvoice(
        tenantId,
        companyId,
        totalRevenue,
        metrics
      );
    }

    return { revenue: totalRevenue, metrics };
  } catch (error) {
    console.error("Outcome pricing error:", error);
    return { revenue: 0, metrics: null };
  }
}

async function createOutcomeBasedInvoice(
  tenantId: bigint,
  companyId: bigint,
  amount: number,
  metrics: any
) {
  try {
    // Get company Stripe customer ID (would be stored elsewhere)
    // This is simplified - actual implementation would fetch from company record
    const customerId = `cus_${companyId}`;

    const invoice = await stripe.invoices.create({
      customer: customerId,
      collection_method: "charge_automatically",
      description: `Governance OS - Outcome-Based Pricing (Violations Prevented: ${metrics.violations_prevented_count})`,
    });

    // Add line items
    await stripe.invoiceItems.create({
      invoice: invoice.id,
      customer: customerId,
      amount: Math.round(amount * 100), // Stripe uses cents
      currency: "usd",
      description: "Governance OS Outcome Pricing",
    });

    // Finalize invoice
    await stripe.invoices.finalizeInvoice(invoice.id);

    return { success: true, invoiceId: invoice.id };
  } catch (error) {
    console.error("Invoice creation error:", error);
    return { success: false };
  }
}

// ============================================================
// Helper Functions
// ============================================================

function executeComplianceRule(
  ruleCode: any,
  context: any
): boolean {
  // Simplified rule execution - would be more complex in production
  if (ruleCode.maxAmount && context.amount > ruleCode.maxAmount) {
    return true;
  }
  return false;
}

function generateComplianceToken(data: any): string {
  // Generate hash of compliance data
  return generateHash(JSON.stringify(data));
}

function generateHash(data: string): string {
  const crypto = require("crypto");
  return crypto.createHash("sha256").update(data).digest("hex");
}

function analyzeCompliancePatterns(auditTrail: any[]): any[] {
  // Analyze historical compliance data to predict future violations
  const predictions: any[] = [];

  // Simplified pattern analysis
  if (auditTrail.some((t) => t.violations_found && t.violations_found.length > 0)) {
    predictions.push({
      type: "repeated_violation",
      severity: 3,
      date: new Date(Date.now() + 15 * 24 * 60 * 60 * 1000),
      daysAhead: 15,
      confidence: 65,
      actions: ["Review compliance controls", "Train staff"],
      penalty: 5000,
    });
  }

  return predictions;
}

export default {
  verifyTransactionCompliance,
  predictViolations90Days,
  onboardEcosystemPartner,
  calculatePartnerComplianceScore,
  generateComplianceToken,
  runAICopilotsForAllIndustries,
  calculateOutcomePricing,
};
