import { createClient } from '@supabase/supabase-js';
import { verifyComplianceCertificate } from '../certificates/verify-compliance';
import type { Database } from '../../types/database';

const supabase = createClient<Database>(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export interface BankVerificationRequest {
  certificate_id: string;
  company_id: string;
  loan_amount: number;
  interest_rate: number;
  country: string;
}

export interface BankVerificationResponse {
  verified: boolean;
  compliance_score: number;
  risk_level: 'low' | 'medium' | 'high';
  approval_recommendation: 'approve' | 'conditional' | 'deny';
  approval_conditions?: string[];
  approval_rate_adjustment?: number;
  audit_history?: any[];
}

/**
 * Verify compliance certificate with a specific bank
 * Banks call this endpoint to confirm certificate before approving loans
 */
export async function verifyWithBank(
  bankCode: string,
  request: BankVerificationRequest
): Promise<BankVerificationResponse> {
  // Get bank partnership configuration
  const { data: bank, error: bankError } = await supabase
    .from('compliance_insurance.bank_partnerships')
    .select('*')
    .eq('bank_code', bankCode)
    .eq('is_active', true)
    .single();

  if (bankError || !bank) {
    throw new Error(`Bank ${bankCode} not found or inactive`);
  }

  // Verify certificate
  const verification = await verifyComplianceCertificate({
    certificate_id: request.certificate_id,
    verifier_id: bankCode,
    verifier_type: 'bank',
  });

  if (!verification.verified) {
    return {
      verified: false,
      compliance_score: 0,
      risk_level: 'high',
      approval_recommendation: 'deny',
      approval_conditions: [`Certificate verification failed: ${verification.verification_result}`],
    };
  }

  // Check bank's acceptance rules
  const acceptanceRules = bank.certificate_acceptance_rules as any;

  if (verification.compliance_score < acceptanceRules.min_score) {
    return {
      verified: false,
      compliance_score: verification.compliance_score,
      risk_level: 'high',
      approval_recommendation: 'deny',
      approval_conditions: [`Compliance score ${verification.compliance_score} below minimum ${acceptanceRules.min_score}`],
    };
  }

  if (!acceptanceRules.countries.includes(request.country)) {
    return {
      verified: false,
      compliance_score: verification.compliance_score,
      risk_level: 'high',
      approval_recommendation: 'deny',
      approval_conditions: [`Country ${request.country} not in acceptance list`],
    };
  }

  // Calculate risk level based on compliance score
  let riskLevel: 'low' | 'medium' | 'high';
  if (verification.compliance_score >= 80) {
    riskLevel = 'low';
  } else if (verification.compliance_score >= 65) {
    riskLevel = 'medium';
  } else {
    riskLevel = 'high';
  }

  // Determine approval recommendation
  let approvalRecommendation: 'approve' | 'conditional' | 'deny';
  if (riskLevel === 'low') {
    approvalRecommendation = 'approve';
  } else if (riskLevel === 'medium') {
    approvalRecommendation = 'conditional';
  } else {
    approvalRecommendation = 'deny';
  }

  // Calculate rate adjustment (lower scores = higher rates)
  const scoreAdjustment = Math.max(0, (80 - verification.compliance_score) * 0.01); // 1% reduction per point above 80

  // Get audit history
  const { data: auditHistory } = await supabase
    .from('compliance_insurance.compliance_score_history')
    .select('*')
    .eq('company_id', request.company_id)
    .order('audit_date', { ascending: false })
    .limit(5);

  // Record bank transaction
  await recordBankTransaction({
    bank_id: bank.id,
    certificate_id: request.certificate_id,
    loan_amount: request.loan_amount,
    interest_rate: request.interest_rate,
    compliance_score: verification.compliance_score,
    approval: approvalRecommendation === 'approve' || approvalRecommendation === 'conditional',
  });

  return {
    verified: true,
    compliance_score: verification.compliance_score,
    risk_level: riskLevel,
    approval_recommendation: approvalRecommendation,
    approval_conditions:
      approvalRecommendation === 'conditional'
        ? ['Manual underwriter review recommended', `Score: ${verification.compliance_score}/100`]
        : undefined,
    approval_rate_adjustment: scoreAdjustment,
    audit_history: auditHistory as any[],
  };
}

/**
 * Record bank transaction for revenue tracking
 */
export async function recordBankTransaction(options: {
  bank_id: string;
  certificate_id: string;
  loan_amount: number;
  interest_rate: number;
  compliance_score: number;
  approval: boolean;
}): Promise<void> {
  if (!options.approval) {
    return; // Don't record failed verifications
  }

  // Get bank revenue share percentage
  const { data: bank } = await supabase
    .from('compliance_insurance.bank_partnerships')
    .select('revenue_share_percent')
    .eq('id', options.bank_id)
    .single();

  if (!bank) {
    return;
  }

  // Calculate interest earned and Getly revenue share
  const interestEarned = (options.loan_amount * options.interest_rate) / 100;
  const getlyRevenueShare = (interestEarned * bank.revenue_share_percent) / 100;

  // Insert transaction record
  await supabase
    .from('compliance_insurance.bank_partnership_transactions')
    .insert({
      bank_id: options.bank_id,
      certificate_id: options.certificate_id,
      loan_amount: options.loan_amount,
      interest_rate: options.interest_rate,
      interest_earned: interestEarned,
      getly_revenue_share: getlyRevenueShare,
      loan_date: new Date().toISOString().split('T')[0],
      status: 'active',
      transaction_hash: `${options.bank_id}-${options.certificate_id}-${Date.now()}`,
    } as any);

  // Update bank partnership metrics
  await supabase
    .from('compliance_insurance.bank_partnerships')
    .update({
      total_interest_earned: (parseInt(String((await supabase
        .from('compliance_insurance.bank_partnerships')
        .select('total_interest_earned')
        .eq('id', options.bank_id)
        .single()
        .then(r => r.data?.total_interest_earned || 0)
      )))) + interestEarned,
      updated_at: new Date().toISOString(),
    } as any)
    .eq('id', options.bank_id);
}

/**
 * Get revenue report from bank partnerships
 */
export async function getBankRevenueReport(
  startDate?: Date,
  endDate?: Date
): Promise<{
  total_revenue: number;
  banks: {
    bank_code: string;
    bank_name: string;
    revenue: number;
    loans_count: number;
    avg_loan_size: number;
  }[];
}> {
  const { data: transactions, error } = await supabase
    .from('compliance_insurance.bank_partnership_transactions')
    .select(`
      getly_revenue_share,
      loan_amount,
      bank_partnerships!inner(bank_code, bank_name)
    `)
    .gte('loan_date', startDate?.toISOString().split('T')[0] || '2000-01-01')
    .lte('loan_date', endDate?.toISOString().split('T')[0] || '2099-12-31');

  if (error || !transactions) {
    throw new Error('Failed to fetch bank transactions');
  }

  // Aggregate by bank
  const byBank: Record<string, any> = {};
  let totalRevenue = 0;

  for (const tx of transactions) {
    const bankCode = (tx.bank_partnerships as any).bank_code;
    const bankName = (tx.bank_partnerships as any).bank_name;

    if (!byBank[bankCode]) {
      byBank[bankCode] = {
        bank_code: bankCode,
        bank_name: bankName,
        revenue: 0,
        loans_count: 0,
        total_loan_amount: 0,
      };
    }

    byBank[bankCode].revenue += tx.getly_revenue_share || 0;
    byBank[bankCode].loans_count += 1;
    byBank[bankCode].total_loan_amount += tx.loan_amount || 0;
    totalRevenue += tx.getly_revenue_share || 0;
  }

  // Calculate averages
  const bankReports = Object.values(byBank).map((bank: any) => ({
    bank_code: bank.bank_code,
    bank_name: bank.bank_name,
    revenue: Math.round(bank.revenue * 100) / 100,
    loans_count: bank.loans_count,
    avg_loan_size: Math.round((bank.total_loan_amount / bank.loans_count) * 100) / 100,
  }));

  return {
    total_revenue: Math.round(totalRevenue * 100) / 100,
    banks: bankReports,
  };
}

/**
 * Get list of active banks
 */
export async function getActiveBanks(): Promise<
  {
    id: string;
    bank_name: string;
    bank_code: string;
    revenue_share_percent: number;
    total_loans_verified: number;
    total_interest_earned: number;
  }[]
> {
  const { data, error } = await supabase
    .from('compliance_insurance.bank_partnerships')
    .select('id, bank_name, bank_code, revenue_share_percent, total_loans_verified, total_interest_earned')
    .eq('is_active', true)
    .order('total_interest_earned', { ascending: false });

  if (error) {
    throw new Error('Failed to fetch active banks');
  }

  return data || [];
}

/**
 * Handle bank webhook callback for loan updates
 */
export async function handleBankWebhookCallback(
  bankCode: string,
  payload: {
    transaction_id: string;
    status: 'active' | 'completed' | 'defaulted' | 'cancelled';
    interest_paid?: number;
  }
): Promise<void> {
  // Verify webhook signature (in production)
  // const isValid = verifyWebhookSignature(payload, signature);

  // Update transaction status
  await supabase
    .from('compliance_insurance.bank_partnership_transactions')
    .update({
      status: payload.status,
      updated_at: new Date().toISOString(),
    } as any)
    .eq('transaction_hash', payload.transaction_id);
}
