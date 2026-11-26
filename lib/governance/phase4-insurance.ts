/**
 * Phase 4: Governance Insurance & Outcome-Based Pricing Engine
 *
 * Handles:
 * - Insurance policy management (Tier 1-3)
 * - Outcome-based pricing calculation
 * - Compliance token generation & sales
 * - Penalty prevention tracking
 * - Revenue settlement & Stripe integration
 * - Insurance claims processing
 */

import { supabase } from '@/lib/supabase'
import { aiFor } from '@/lib/aiFor'
import Stripe from 'stripe'

const stripe = new Stripe(process.env.STRIPE_SECRET_KEY || '', {
  apiVersion: '2024-11-20'
})

// Pricing tier configuration
export const PRICING_TIERS = {
  Passive: {
    baseMonthly: 5000,
    violationRate: 100,
    auditSavingsPercent: 0,
    penaltyPercentages: 0
  },
  Active: {
    baseMonthly: 20000,
    violationRate: 150,
    auditSavingsPercent: 20,
    penaltyPercentages: 5
  },
  Enterprise: {
    baseMonthly: 50000,
    violationRate: 200,
    auditSavingsPercent: 30,
    penaltyPercentages: 15
  }
}

/**
 * Create insurance policy
 */
export async function createInsurancePolicy(
  tenantId: string,
  companyId: string,
  policyName: string,
  tier: 'Passive' | 'Active' | 'Enterprise',
  coverageAmount: number
) {
  const { data, error } = await supabase.rpc('rpc_create_insurance_policy', {
    p_tenant: tenantId,
    p_company_id: companyId,
    p_policy_name: policyName,
    p_pricing_tier: tier,
    p_coverage_amount: coverageAmount
  })

  if (error) throw error
  return data
}

/**
 * Generate compliance certificate/token
 */
export async function issueComplianceCertificate(
  tenantId: string,
  companyId: string,
  certificateType: 'compliance_certificate' | 'audit_ready' | 'ecosystem_verified',
  validityDays: number = 365,
  canBeSold: boolean = true,
  salePrice: number = 1000
) {
  const { data, error } = await supabase.rpc('rpc_issue_compliance_certificate', {
    p_tenant: tenantId,
    p_company_id: companyId,
    p_certificate_type: certificateType,
    p_validity_days: validityDays,
    p_can_sell: canBeSold,
    p_sale_price: salePrice
  })

  if (error) throw error
  return data
}

/**
 * Track penalties prevented (compliance success)
 */
export async function trackPenaltyPrevented(
  tenantId: string,
  companyId: string,
  policyId: string,
  penaltyAmount: number,
  regulationRef: string,
  countryCode: string,
  industryId: string | null,
  description: string,
  preventionMethod: 'predictive_model' | 'auto_enforcement' | 'audit_evidence' | 'ecosystem_governance'
) {
  const { data, error } = await supabase.rpc('rpc_track_penalties_prevented', {
    p_tenant: tenantId,
    p_company_id: companyId,
    p_policy_id: policyId,
    p_penalty_amount: penaltyAmount,
    p_regulation_ref: regulationRef,
    p_country_code: countryCode,
    p_industry_id: industryId,
    p_description: description,
    p_prevention_method: preventionMethod
  })

  if (error) throw error
  return data
}

/**
 * Calculate outcome-based pricing for period
 */
export async function calculateOutcomePricing(
  tenantId: string,
  companyId: string,
  policyId: string,
  billingPeriodStart: Date,
  billingPeriodEnd: Date
) {
  const startDate = billingPeriodStart.toISOString().split('T')[0]
  const endDate = billingPeriodEnd.toISOString().split('T')[0]

  const { data, error } = await supabase.rpc('rpc_calculate_outcome_pricing', {
    p_tenant: tenantId,
    p_company_id: companyId,
    p_policy_id: policyId,
    p_billing_period_start: startDate,
    p_billing_period_end: endDate
  })

  if (error) throw error
  return data
}

/**
 * Calculate monthly revenue and create billing log
 */
export async function calculateMonthlyRevenue(
  tenantId: string,
  companyId: string,
  policyId: string,
  billingMonth: Date
) {
  const monthDate = new Date(billingMonth.getFullYear(), billingMonth.getMonth(), 1)
    .toISOString()
    .split('T')[0]

  const { data, error } = await supabase.rpc('rpc_calculate_monthly_revenue', {
    p_tenant: tenantId,
    p_company_id: companyId,
    p_policy_id: policyId,
    p_billing_month: monthDate
  })

  if (error) throw error
  return data
}

/**
 * Create Stripe billing configuration
 */
export async function setupStripeBilling(
  tenantId: string,
  companyId: string,
  billingEmail: string
) {
  const { data, error } = await supabase.rpc('rpc_setup_stripe_billing', {
    p_tenant: tenantId,
    p_company_id: companyId,
    p_billing_email: billingEmail
  })

  if (error) throw error
  return data
}

/**
 * Process Stripe charge for outcome-based revenue
 */
export async function processStripeCharge(
  tenantId: string,
  companyId: string,
  logId: string,
  amount: number
) {
  const { data, error } = await supabase.rpc('rpc_process_stripe_charge', {
    p_tenant: tenantId,
    p_company_id: companyId,
    p_log_id: logId,
    p_amount: amount
  })

  if (error) throw error
  return data
}

/**
 * Create settlement record for period
 */
export async function createSettlementRecord(
  tenantId: string,
  companyId: string,
  policyId: string,
  periodStart: Date,
  periodEnd: Date
) {
  const startDate = periodStart.toISOString().split('T')[0]
  const endDate = periodEnd.toISOString().split('T')[0]

  const { data, error } = await supabase.rpc('rpc_create_settlement_record', {
    p_tenant: tenantId,
    p_company_id: companyId,
    p_policy_id: policyId,
    p_period_start: startDate,
    p_period_end: endDate
  })

  if (error) throw error
  return data
}

/**
 * Log policy audit event
 */
export async function logPolicyAudit(
  tenantId: string,
  policyId: string,
  action: string,
  description: string,
  previousValue?: any,
  newValue?: any,
  reason?: string
) {
  const { data, error } = await supabase.rpc('rpc_log_policy_audit', {
    p_tenant: tenantId,
    p_policy_id: policyId,
    p_action: action,
    p_description: description,
    p_previous_value: previousValue,
    p_new_value: newValue,
    p_reason: reason
  })

  if (error) throw error
  return data
}

/**
 * Create token sale
 */
export async function createTokenSale(
  tenantId: string,
  tokenId: string,
  buyerTenantId: string,
  buyerCompanyId: string,
  quantity: number,
  useCase: string
) {
  const { data, error } = await supabase.rpc('rpc_create_token_sale', {
    p_tenant: tenantId,
    p_token_id: tokenId,
    p_buyer_tenant_id: buyerTenantId,
    p_buyer_company_id: buyerCompanyId,
    p_quantity: quantity,
    p_use_case: useCase
  })

  if (error) throw error
  return data
}

/**
 * Verify compliance token
 */
export async function verifyComplianceToken(tokenValue: string, verificationType: string) {
  const { data, error } = await supabase.rpc('rpc_verify_compliance_token', {
    p_token_value: tokenValue,
    p_verification_type: verificationType
  })

  if (error) throw error
  return data
}

/**
 * Submit insurance claim
 */
export async function submitInsuranceClaim(
  tenantId: string,
  companyId: string,
  policyId: string,
  claimType: 'penalty_prevention' | 'audit_savings' | 'violation_correction' | 'ecosystem_benefit',
  claimedAmount: number,
  description: string,
  evidenceUrl?: string,
  documents?: any[]
) {
  const { data, error } = await supabase.rpc('rpc_submit_insurance_claim', {
    p_tenant: tenantId,
    p_company_id: companyId,
    p_policy_id: policyId,
    p_claim_type: claimType,
    p_claimed_amount: claimedAmount,
    p_description: description,
    p_evidence_url: evidenceUrl,
    p_documents: documents
  })

  if (error) throw error
  return data
}

/**
 * Review and approve/deny insurance claim
 */
export async function reviewInsuranceClaim(
  claimId: string,
  approved: boolean,
  approvedAmount?: number,
  reviewNotes?: string,
  denialReason?: string
) {
  const { data, error } = await supabase.rpc('rpc_review_insurance_claim', {
    p_claim_id: claimId,
    p_approved: approved,
    p_approved_amount: approvedAmount,
    p_review_notes: reviewNotes,
    p_denial_reason: denialReason
  })

  if (error) throw error
  return data
}

/**
 * Generate revenue report for tenant
 */
export async function generateRevenueReport(
  tenantId: string,
  startMonth: Date,
  endMonth: Date
) {
  const startDate = new Date(startMonth.getFullYear(), startMonth.getMonth(), 1)
    .toISOString()
    .split('T')[0]
  const endDate = new Date(endMonth.getFullYear(), endMonth.getMonth() + 1, 0)
    .toISOString()
    .split('T')[0]

  const { data, error } = await supabase.rpc('rpc_generate_revenue_report', {
    p_tenant: tenantId,
    p_start_month: startDate,
    p_end_month: endDate
  })

  if (error) throw error
  return data
}

/**
 * Monthly automation: Calculate all pending revenues and create Stripe charges
 */
export async function runMonthlyBillingAutomation(tenantId: string, billingMonth: Date) {
  const monthDate = new Date(billingMonth.getFullYear(), billingMonth.getMonth(), 1)
    .toISOString()
    .split('T')[0]

  // Get all active policies
  const { data: policies, error: policiesError } = await supabase
    .from('governance.compliance_insurance_policies')
    .select('id, company_id, pricing_tier, base_monthly_rate')
    .eq('tenant_id', tenantId)
    .eq('status', 'active')

  if (policiesError) throw policiesError

  const results = []

  for (const policy of policies) {
    try {
      // Calculate outcome pricing for period
      const startDate = new Date(billingMonth.getFullYear(), billingMonth.getMonth(), 1)
      const endDate = new Date(billingMonth.getFullYear(), billingMonth.getMonth() + 1, 0)

      const pricingResult = await calculateMonthlyRevenue(
        tenantId,
        policy.company_id,
        policy.id,
        billingMonth
      )

      results.push({
        policyId: policy.id,
        status: 'billed',
        revenue: pricingResult.total_charge
      })
    } catch (err) {
      results.push({
        policyId: policy.id,
        status: 'error',
        error: err
      })
    }
  }

  return results
}

export default {
  createInsurancePolicy,
  issueComplianceCertificate,
  trackPenaltyPrevented,
  calculateOutcomePricing,
  calculateMonthlyRevenue,
  setupStripeBilling,
  processStripeCharge,
  createSettlementRecord,
  logPolicyAudit,
  createTokenSale,
  verifyComplianceToken,
  submitInsuranceClaim,
  reviewInsuranceClaim,
  generateRevenueReport,
  runMonthlyBillingAutomation
}
