import { createClient } from '@supabase/supabase-js';
import { verifyComplianceCertificate, getComplianceScore } from '../certificates/verify-compliance';
import type { Database } from '../../types/database';

const supabase = createClient<Database>(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export interface InsuranceQuoteRequest {
  certificate_id: string;
  company_id: string;
  country: string;
  policy_type: string;
  base_premium: number;
}

export interface InsuranceQuoteResponse {
  verified: boolean;
  compliance_score: number;
  risk_level: 'low' | 'medium' | 'high';
  base_premium: number;
  discount_percent: number;
  final_premium: number;
  coverage_recommendation: {
    coverage_tier: string;
    coverage_amount: number;
    deductible: number;
  };
}

/**
 * Generate insurance quote with compliance-based discount
 * Insurers call this endpoint to price policies based on Getly verification
 */
export async function generateInsuranceQuote(
  insurerCode: string,
  request: InsuranceQuoteRequest
): Promise<InsuranceQuoteResponse> {
  // Get insurer partnership configuration
  const { data: insurer, error: insurerError } = await supabase
    .from('compliance_insurance.insurance_partnerships')
    .select('*')
    .eq('insurance_code', insurerCode)
    .eq('is_active', true)
    .single();

  if (insurerError || !insurer) {
    throw new Error(`Insurer ${insurerCode} not found or inactive`);
  }

  // Verify certificate
  const verification = await verifyComplianceCertificate({
    certificate_id: request.certificate_id,
    verifier_id: insurerCode,
    verifier_type: 'insurer',
  });

  if (!verification.verified) {
    return {
      verified: false,
      compliance_score: 0,
      risk_level: 'high',
      base_premium: request.base_premium,
      discount_percent: 0,
      final_premium: request.base_premium,
      coverage_recommendation: {
        coverage_tier: 'standard',
        coverage_amount: request.base_premium * 100,
        deductible: request.base_premium * 0.1,
      },
    };
  }

  // Check insurer's validation rules
  const validationRules = insurer.certificate_validation as any;

  if (verification.compliance_score < validationRules.min_score) {
    return {
      verified: false,
      compliance_score: verification.compliance_score,
      risk_level: 'high',
      base_premium: request.base_premium,
      discount_percent: 0,
      final_premium: request.base_premium,
      coverage_recommendation: {
        coverage_tier: 'standard',
        coverage_amount: request.base_premium * 100,
        deductible: request.base_premium * 0.1,
      },
    };
  }

  // Calculate risk level
  let riskLevel: 'low' | 'medium' | 'high';
  if (verification.compliance_score >= 85) {
    riskLevel = 'low';
  } else if (verification.compliance_score >= 70) {
    riskLevel = 'medium';
  } else {
    riskLevel = 'high';
  }

  // Calculate premium discount (Getly companies get 40% discount on average)
  // Scale based on compliance score
  const baseDiscountPercent = insurer.premium_reduction_percent || 40;
  const scoreAdjustment = (verification.compliance_score - 50) * 0.5; // Additional adjustment for high scores
  const discountPercent = Math.min(baseDiscountPercent, Math.max(10, baseDiscountPercent - scoreAdjustment));

  // Calculate final premium
  const finalPremium = request.base_premium * (1 - discountPercent / 100);

  // Determine coverage tier based on score
  let coverageTier = 'standard';
  let coverageAmount = request.base_premium * 100;
  if (verification.compliance_score >= 85) {
    coverageTier = 'premium';
    coverageAmount = request.base_premium * 150;
  } else if (verification.compliance_score >= 70) {
    coverageTier = 'enhanced';
    coverageAmount = request.base_premium * 125;
  }

  // Record insurance transaction (quote)
  await recordInsuranceTransaction({
    insurer_id: insurer.id,
    certificate_id: request.certificate_id,
    company_id: request.company_id,
    base_premium: request.base_premium,
    final_premium: finalPremium,
    discount_percent: discountPercent,
  });

  return {
    verified: true,
    compliance_score: verification.compliance_score,
    risk_level: riskLevel,
    base_premium: request.base_premium,
    discount_percent: Math.round(discountPercent * 100) / 100,
    final_premium: Math.round(finalPremium * 100) / 100,
    coverage_recommendation: {
      coverage_tier: coverageTier,
      coverage_amount: Math.round(coverageAmount * 100) / 100,
      deductible: Math.round((finalPremium * 0.1) * 100) / 100,
    },
  };
}

/**
 * Record insurance transaction for revenue tracking
 */
export async function recordInsuranceTransaction(options: {
  insurer_id: string;
  certificate_id: string;
  company_id: string;
  base_premium: number;
  final_premium: number;
  discount_percent: number;
}): Promise<void> {
  // Get insurer revenue share percentage
  const { data: insurer } = await supabase
    .from('compliance_insurance.insurance_partnerships')
    .select('revenue_share_percent')
    .eq('id', options.insurer_id)
    .single();

  if (!insurer) {
    return;
  }

  // Calculate Getly revenue share (1% of premiums)
  const getlyRevenueShare = (options.final_premium * insurer.revenue_share_percent) / 100;

  // Generate policy number
  const policyNumber = `GETLY-${Date.now()}-${Math.random().toString(36).substring(7).toUpperCase()}`;

  // Calculate coverage dates (1 year)
  const coverageStartDate = new Date();
  const coverageEndDate = new Date(coverageStartDate);
  coverageEndDate.setFullYear(coverageEndDate.getFullYear() + 1);

  // Insert transaction record
  await supabase
    .from('compliance_insurance.insurance_partnership_transactions')
    .insert({
      insurer_id: options.insurer_id,
      certificate_id: options.certificate_id,
      company_id: options.company_id,
      policy_number: policyNumber,
      base_premium: options.base_premium,
      discount_percent: options.discount_percent,
      final_premium: options.final_premium,
      getly_revenue_share: getlyRevenueShare,
      coverage_start_date: coverageStartDate.toISOString().split('T')[0],
      coverage_end_date: coverageEndDate.toISOString().split('T')[0],
      policy_status: 'active',
      transaction_hash: `${options.insurer_id}-${options.certificate_id}-${Date.now()}`,
    } as any);

  // Update insurer partnership metrics
  await supabase
    .from('compliance_insurance.insurance_partnerships')
    .update({
      total_premiums_earned: (parseInt(String((await supabase
        .from('compliance_insurance.insurance_partnerships')
        .select('total_premiums_earned')
        .eq('id', options.insurer_id)
        .single()
        .then(r => r.data?.total_premiums_earned || 0)
      )))) + options.final_premium,
      updated_at: new Date().toISOString(),
    } as any)
    .eq('id', options.insurer_id);
}

/**
 * Get revenue report from insurance partnerships
 */
export async function getInsuranceRevenueReport(
  startDate?: Date,
  endDate?: Date
): Promise<{
  total_revenue: number;
  total_premiums: number;
  total_discounts: number;
  insurers: {
    insurance_code: string;
    insurance_name: string;
    revenue: number;
    policies_count: number;
    total_discounts: number;
    avg_policy_premium: number;
  }[];
}> {
  const { data: transactions, error } = await supabase
    .from('compliance_insurance.insurance_partnership_transactions')
    .select(`
      getly_revenue_share,
      base_premium,
      final_premium,
      insurance_partnerships!inner(insurance_code, insurance_name)
    `)
    .gte('coverage_start_date', startDate?.toISOString().split('T')[0] || '2000-01-01')
    .lte('coverage_start_date', endDate?.toISOString().split('T')[0] || '2099-12-31');

  if (error || !transactions) {
    throw new Error('Failed to fetch insurance transactions');
  }

  // Aggregate by insurer
  const byInsurer: Record<string, any> = {};
  let totalRevenue = 0;
  let totalPremiums = 0;
  let totalDiscounts = 0;

  for (const tx of transactions) {
    const insuranceCode = (tx.insurance_partnerships as any).insurance_code;
    const insuranceName = (tx.insurance_partnerships as any).insurance_name;

    if (!byInsurer[insuranceCode]) {
      byInsurer[insuranceCode] = {
        insurance_code: insuranceCode,
        insurance_name: insuranceName,
        revenue: 0,
        policies_count: 0,
        total_premiums: 0,
        total_discounts: 0,
      };
    }

    byInsurer[insuranceCode].revenue += tx.getly_revenue_share || 0;
    byInsurer[insuranceCode].policies_count += 1;
    byInsurer[insuranceCode].total_premiums += tx.final_premium || 0;
    byInsurer[insuranceCode].total_discounts += (tx.base_premium - tx.final_premium) || 0;

    totalRevenue += tx.getly_revenue_share || 0;
    totalPremiums += tx.final_premium || 0;
    totalDiscounts += (tx.base_premium - tx.final_premium) || 0;
  }

  // Calculate averages
  const insurerReports = Object.values(byInsurer).map((insurer: any) => ({
    insurance_code: insurer.insurance_code,
    insurance_name: insurer.insurance_name,
    revenue: Math.round(insurer.revenue * 100) / 100,
    policies_count: insurer.policies_count,
    total_discounts: Math.round(insurer.total_discounts * 100) / 100,
    avg_policy_premium: Math.round((insurer.total_premiums / insurer.policies_count) * 100) / 100,
  }));

  return {
    total_revenue: Math.round(totalRevenue * 100) / 100,
    total_premiums: Math.round(totalPremiums * 100) / 100,
    total_discounts: Math.round(totalDiscounts * 100) / 100,
    insurers: insurerReports,
  };
}

/**
 * Get list of active insurers
 */
export async function getActiveInsurers(): Promise<
  {
    id: string;
    insurance_name: string;
    insurance_code: string;
    premium_reduction_percent: number;
    revenue_share_percent: number;
    total_policies_issued: number;
    total_premiums_earned: number;
  }[]
> {
  const { data, error } = await supabase
    .from('compliance_insurance.insurance_partnerships')
    .select(
      'id, insurance_name, insurance_code, premium_reduction_percent, revenue_share_percent, total_policies_issued, total_premiums_earned'
    )
    .eq('is_active', true)
    .order('total_premiums_earned', { ascending: false });

  if (error) {
    throw new Error('Failed to fetch active insurers');
  }

  return data || [];
}

/**
 * Handle insurer webhook callback for policy updates
 */
export async function handleInsurerWebhookCallback(
  insurerCode: string,
  payload: {
    policy_number: string;
    status: 'active' | 'claimed' | 'expired' | 'cancelled';
    claim_amount?: number;
  }
): Promise<void> {
  // Verify webhook signature (in production)
  // const isValid = verifyWebhookSignature(payload, signature);

  // Update transaction status
  await supabase
    .from('compliance_insurance.insurance_partnership_transactions')
    .update({
      policy_status: payload.status,
      updated_at: new Date().toISOString(),
    } as any)
    .eq('policy_number', payload.policy_number);
}

/**
 * Process insurance claim
 */
export async function processInsuranceClaim(
  companyId: string,
  claimAmount: number,
  claimReason: string
): Promise<{ claim_id: string; status: string }> {
  const claimId = `CLAIM-${Date.now()}-${Math.random().toString(36).substring(7).toUpperCase()}`;

  // In a real system, this would route to claims management
  // For now, just log it
  console.log(`Processed insurance claim ${claimId} for company ${companyId}: ${claimAmount} - ${claimReason}`);

  return {
    claim_id: claimId,
    status: 'submitted',
  };
}
