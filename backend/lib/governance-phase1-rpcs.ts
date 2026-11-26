/**
 * Governance OS Phase 1 RPC Functions
 * Core functions for predictive violation detection, rule compilation, real-time verification,
 * and cryptographic compliance token generation
 */

import { createClient } from "@supabase/supabase-js";

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

/**
 * RPC: Predict violations 90 days ahead using ML model
 * Returns predicted violations with prevention actions
 */
export async function rpcPredictViolations90Days(
  pTenant: string,
  pCompany: string
) {
  try {
    const { data, error } = await supabase.rpc(
      "predict_violations_90days",
      {
        p_tenant: pTenant,
        p_company: pCompany,
      }
    );

    if (error) throw error;

    // Format response with violations and prevention actions
    const predictions = data.map((pred: any) => ({
      id: pred.id,
      violationType: pred.violation_type,
      description: pred.violation_description,
      daysAhead: pred.days_ahead_to_violation,
      confidenceScore: pred.confidence_score,
      preventionActions: pred.prevention_actions,
      estimatedCost: pred.estimated_cost_to_remediate,
      status: pred.status,
    }));

    return { success: true, predictions, count: predictions.length };
  } catch (error) {
    console.error("[RPC] Predict violations error:", error);
    return { success: false, error: String(error) };
  }
}

/**
 * RPC: Compile regulation to executable compliance code
 * Converts regulation text into PostgreSQL rules/JSON
 */
export async function rpcCompileRegulationToCode(
  regulationId: string,
  regulationText: string
) {
  try {
    const { data, error } = await supabase.rpc(
      "compile_regulation_to_code",
      {
        p_regulation_id: regulationId,
        p_regulation_text: regulationText,
      }
    );

    if (error) throw error;

    const compiledCode = {
      ruleCode: data.rule_code,
      ruleName: data.rule_name,
      compiledLogic: data.compiled_code,
      thresholdAmount: data.threshold_amount,
      approvalRequired: data.approval_required,
      escalationPath: data.escalation_path,
      autoEnforcement: data.auto_enforcement,
    };

    return { success: true, compiledCode };
  } catch (error) {
    console.error("[RPC] Compile regulation error:", error);
    return { success: false, error: String(error) };
  }
}

/**
 * RPC: Real-time transaction compliance verification
 * Checks transaction against all applicable compliance rules
 */
export async function rpcCheckTransactionCompliance(
  pTenant: string,
  transactionId: string,
  transactionType: string,
  transactionAmount: number,
  currency: string
) {
  try {
    const { data, error } = await supabase.rpc(
      "check_transaction_compliance",
      {
        p_tenant: pTenant,
        p_transaction_id: transactionId,
        p_transaction_type: transactionType,
        p_amount: transactionAmount,
        p_currency: currency,
      }
    );

    if (error) throw error;

    const complianceResult = {
      status: data.compliance_status, // 'approved', 'blocked', 'flagged', 'exception'
      rulesChecked: data.rules_checked,
      rulesViolated: data.rules_violated,
      approvalChain: data.approval_chain,
      complianceScore: data.compliance_score,
      requiresApproval: data.requires_approval,
      escalationLevel: data.escalation_level,
    };

    return { success: true, complianceResult };
  } catch (error) {
    console.error("[RPC] Check transaction compliance error:", error);
    return { success: false, error: String(error) };
  }
}

/**
 * RPC: Generate cryptographic compliance token
 * Creates a unique verifiable token proving control execution
 */
export async function rpcGenerateComplianceToken(
  pTenant: string,
  evidenceType: string,
  controlId: string,
  evidenceData: any
) {
  try {
    const { data, error } = await supabase.rpc(
      "generate_compliance_token",
      {
        p_tenant: pTenant,
        p_evidence_type: evidenceType, // 'token', 'approval', 'report', 'audit', 'scan'
        p_control_id: controlId,
        p_evidence_data: evidenceData,
      }
    );

    if (error) throw error;

    const token = {
      tokenValue: data.token_value,
      tokenType: data.token_type,
      cryptographicHash: data.cryptographic_hash,
      verificationToken: data.verification_token,
      verificationUrl: `${process.env.NEXT_PUBLIC_APP_URL}/verify/compliance/${data.verification_token}`,
      expiresAt: data.expires_at,
      status: data.status,
    };

    return { success: true, token };
  } catch (error) {
    console.error("[RPC] Generate compliance token error:", error);
    return { success: false, error: String(error) };
  }
}

/**
 * RPC: Get compliance score for company
 * Returns real-time compliance scorecard
 */
export async function rpcGetComplianceScore(
  pTenant: string,
  companyId: string
) {
  try {
    const { data, error } = await supabase.rpc("get_compliance_score", {
      p_tenant: pTenant,
      p_company_id: companyId,
    });

    if (error) throw error;

    const scorecard = {
      overallScore: data.overall_score,
      regulatoryScore: data.regulatory_compliance_score,
      auditReadiness: data.audit_readiness_score,
      violationPrevention: data.violation_prevention_score,
      violationCount: data.violation_count,
      preventedViolations: data.prevented_violations_count,
      auditFindings: data.audit_findings_count,
      totalPenalties: data.total_potential_penalties,
      penaltiesPrevented: data.estimated_penalties_prevented,
      industryRank: data.scorecard_rank_in_industry,
      percentile: data.scorecard_percentile,
    };

    return { success: true, scorecard };
  } catch (error) {
    console.error("[RPC] Get compliance score error:", error);
    return { success: false, error: String(error) };
  }
}

/**
 * RPC: Get predictive violations dashboard
 * Returns 90-day forecast with prevention actions
 */
export async function rpcGetViolationForecast(
  pTenant: string,
  companyId: string,
  daysAhead: number = 90
) {
  try {
    const { data, error } = await supabase.rpc(
      "get_violation_forecast",
      {
        p_tenant: pTenant,
        p_company_id: companyId,
        p_days_ahead: daysAhead,
      }
    );

    if (error) throw error;

    return {
      success: true,
      forecast: data,
      totalPredicted: data.length,
      criticalCount: data.filter((v: any) => v.severity === "critical").length,
      highCount: data.filter((v: any) => v.severity === "high").length,
    };
  } catch (error) {
    console.error("[RPC] Get violation forecast error:", error);
    return { success: false, error: String(error) };
  }
}

/**
 * RPC: Get compliance rules for jurisdiction/industry
 * Returns all applicable compliance rules
 */
export async function rpcGetComplianceRules(
  pTenant: string,
  jurisdiction: string,
  industryCode: string
) {
  try {
    const { data, error } = await supabase.rpc("get_compliance_rules", {
      p_tenant: pTenant,
      p_jurisdiction: jurisdiction,
      p_industry_code: industryCode,
    });

    if (error) throw error;

    return {
      success: true,
      rules: data,
      totalRules: data.length,
      activeRules: data.filter((r: any) => r.status === "active").length,
    };
  } catch (error) {
    console.error("[RPC] Get compliance rules error:", error);
    return { success: false, error: String(error) };
  }
}

/**
 * RPC: Get transaction audit trail
 * Returns compliance history for transaction
 */
export async function rpcGetTransactionAuditTrail(
  pTenant: string,
  transactionId: string
) {
  try {
    const { data, error } = await supabase.rpc(
      "get_transaction_audit_trail",
      {
        p_tenant: pTenant,
        p_transaction_id: transactionId,
      }
    );

    if (error) throw error;

    return {
      success: true,
      auditTrail: data,
      complianceStatus: data.compliance_status,
      approvalsRequired: data.approval_chain.length,
      approvalsDone: data.approval_timestamps.length,
    };
  } catch (error) {
    console.error("[RPC] Get audit trail error:", error);
    return { success: false, error: String(error) };
  }
}

/**
 * RPC: Verify compliance token
 * Instant verification of compliance token for ecosystem partners
 */
export async function rpcVerifyComplianceToken(tokenValue: string) {
  try {
    const { data, error } = await supabase.rpc("verify_compliance_token", {
      p_token_value: tokenValue,
    });

    if (error) throw error;

    const verification = {
      isValid: data.is_valid,
      companyName: data.company_name,
      complianceScore: data.compliance_score,
      verificationDate: data.verification_date,
      expiryDate: data.expires_at,
      jurisdiction: data.jurisdiction,
      industryCode: data.industry_code,
    };

    return { success: true, verification };
  } catch (error) {
    console.error("[RPC] Verify compliance token error:", error);
    return { success: false, error: String(error) };
  }
}

export default {
  rpcPredictViolations90Days,
  rpcCompileRegulationToCode,
  rpcCheckTransactionCompliance,
  rpcGenerateComplianceToken,
  rpcGetComplianceScore,
  rpcGetViolationForecast,
  rpcGetComplianceRules,
  rpcGetTransactionAuditTrail,
  rpcVerifyComplianceToken,
};
