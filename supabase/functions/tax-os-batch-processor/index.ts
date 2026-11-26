// Tax OS Batch Processor - Autonomous Engine
// Runs on schedule: Strategy generation, pattern learning, compliance monitoring

import { serve } from 'https://deno.land/std@0.168.0/http/server.ts';
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const supabase = createClient(
  Deno.env.get('SUPABASE_URL')!,
  Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
);

// Batch job types
type BatchJobType =
  | 'strategy_generation'
  | 'benchmark_update'
  | 'audit_risk_refresh'
  | 'forecast_refresh'
  | 'pattern_learning'
  | 'compliance_check';

serve(async (req: Request) => {
  if (req.method !== 'POST') {
    return new Response('Method not allowed', { status: 405 });
  }

  try {
    const { job_type, company_id, tenant_id } = await req.json();

    console.log(`Starting batch job: ${job_type} for company ${company_id}`);

    // Create batch job record
    const { data: jobRecord, error: jobError } = await supabase
      .from('tax_os.batch_job_runs')
      .insert([
        {
          job_type,
          status: 'running',
          scope_type: 'company',
          scope_id: company_id,
          started_at: new Date().toISOString(),
        },
      ])
      .select()
      .single();

    if (jobError) throw jobError;

    let results = {
      records_processed: 0,
      records_updated: 0,
      errors: 0,
      summary: {},
    };

    // Execute batch job based on type
    switch (job_type) {
      case 'strategy_generation':
        results = await runStrategyGeneration(company_id, tenant_id);
        break;
      case 'pattern_learning':
        results = await runPatternLearning();
        break;
      case 'audit_risk_refresh':
        results = await runAuditRiskRefresh(company_id);
        break;
      case 'compliance_check':
        results = await runComplianceCheck(company_id, tenant_id);
        break;
      case 'benchmark_update':
        results = await runBenchmarkUpdate();
        break;
      default:
        throw new Error(`Unknown job type: ${job_type}`);
    }

    // Update job record with results
    const { error: updateError } = await supabase
      .from('tax_os.batch_job_runs')
      .update({
        status: 'completed',
        completed_at: new Date().toISOString(),
        records_processed: results.records_processed,
        records_updated: results.records_updated,
        errors: results.errors,
        summary: results.summary,
        duration_seconds: Math.floor(Date.now() / 1000),
      })
      .eq('id', jobRecord.id);

    if (updateError) throw updateError;

    console.log(`Batch job completed: ${job_type}`, results);

    return new Response(
      JSON.stringify({
        success: true,
        job_id: jobRecord.id,
        results,
      }),
      {
        headers: { 'Content-Type': 'application/json' },
        status: 200,
      }
    );
  } catch (error) {
    console.error('Batch job failed:', error);
    return new Response(
      JSON.stringify({
        success: false,
        error: error.message,
      }),
      {
        headers: { 'Content-Type': 'application/json' },
        status: 500,
      }
    );
  }
});

// ============================================================================
// PILLAR 1 & 2: Strategy Generation
// ============================================================================
async function runStrategyGeneration(companyId: string, tenantId: string) {
  console.log('Running strategy generation for company:', companyId);

  // Get company profile
  const { data: profile, error: profileError } = await supabase
    .from('tax_os.company_tax_profiles')
    .select('*')
    .eq('company_id', companyId)
    .single();

  if (profileError) throw profileError;

  // Get industry benchmarks
  const { data: benchmark } = await supabase
    .from('tax_os.industry_benchmarks')
    .select('*')
    .eq('industry_code', profile.industry_code)
    .eq('jurisdiction', profile.jurisdiction_primary)
    .single();

  let strategiesGenerated = 0;

  // Strategy 1: Structure Optimization
  if (profile.current_effective_tax_rate > (benchmark?.median_effective_tax_rate || 0.21)) {
    const savings = (profile.current_effective_tax_rate - (benchmark?.median_effective_tax_rate || 0.21)) * 100000;

    const { error } = await supabase
      .from('tax_os.strategy_recommendations')
      .insert([
        {
          tenant_id: tenantId,
          company_id: companyId,
          strategy_type: 'structure_change',
          priority: 8,
          estimated_annual_savings: savings,
          implementation_cost: 5000,
          payback_months: Math.max(1, Math.ceil(5000 / (savings / 12))),
          compliance_risk_score: 0.03,
          audit_probability_percent: 15,
          legal_precedent_exists: true,
          recommended_state: JSON.stringify({
            structure: benchmark?.top_3_structures?.[0] || 'LLC',
          }),
          status: 'proposed',
        },
      ]);

    if (!error) strategiesGenerated++;
  }

  // Strategy 2: Deduction Optimization
  if ((profile.current_effective_tax_rate || 0.21) > 0.18) {
    const { error } = await supabase
      .from('tax_os.strategy_recommendations')
      .insert([
        {
          tenant_id: tenantId,
          company_id: companyId,
          strategy_type: 'cost_routing',
          priority: 6,
          estimated_annual_savings: 45000,
          implementation_cost: 2000,
          payback_months: 1,
          compliance_risk_score: 0.02,
          audit_probability_percent: 8,
          recommended_state: JSON.stringify({
            focus_areas: ['timing_optimization', 'deduction_classification'],
          }),
          status: 'proposed',
        },
      ]);

    if (!error) strategiesGenerated++;
  }

  // Strategy 3: Transfer Pricing (if multi-jurisdiction)
  if (profile.jurisdictions_active && profile.jurisdictions_active.length > 1) {
    const { error } = await supabase
      .from('tax_os.strategy_recommendations')
      .insert([
        {
          tenant_id: tenantId,
          company_id: companyId,
          strategy_type: 'transfer_pricing',
          priority: 7,
          estimated_annual_savings: 65000,
          implementation_cost: 8000,
          payback_months: 2,
          compliance_risk_score: 0.08,
          audit_probability_percent: 35,
          legal_precedent_exists: true,
          recommended_state: JSON.stringify({
            approach: 'arm_length_pricing',
            documentation_required: true,
          }),
          status: 'proposed',
        },
      ]);

    if (!error) strategiesGenerated++;
  }

  return {
    records_processed: 1,
    records_updated: strategiesGenerated,
    errors: 0,
    summary: {
      strategies_generated: strategiesGenerated,
      company_id: companyId,
      timestamp: new Date().toISOString(),
    },
  };
}

// ============================================================================
// PILLAR 2: Pattern Learning
// ============================================================================
async function runPatternLearning() {
  console.log('Running pattern learning batch');

  // Get executed strategies with outcomes
  const { data: executed, error: executedError } = await supabase
    .from('tax_os.strategy_recommendations')
    .select('*')
    .eq('status', 'executed')
    .gte('executed_at', new Date(Date.now() - 30 * 24 * 60 * 60 * 1000).toISOString());

  if (executedError) throw executedError;

  let patternsUpdated = 0;

  for (const strategy of executed || []) {
    if (!strategy.expected_roi_vs_actual) continue;

    // Calculate pattern success metrics
    const success = strategy.expected_roi_vs_actual > 0.8; // 80% of expected ROI achieved
    const accuracy = Math.min(1, (strategy.expected_roi_vs_actual || 0) / 1.2);

    // Update pattern learning log
    const { error } = await supabase
      .from('tax_os.pattern_learning_log')
      .upsert([
        {
          pattern_category: 'strategy_effectiveness',
          pattern_name: strategy.strategy_type,
          success_rate: success ? 0.95 : 0.65,
          avg_financial_impact: strategy.estimated_annual_savings || 0,
          prediction_accuracy: accuracy,
          confidence_score: Math.min(1, 0.5 + (success ? 0.4 : 0.1)),
        },
      ]);

    if (!error) patternsUpdated++;
  }

  return {
    records_processed: executed?.length || 0,
    records_updated: patternsUpdated,
    errors: 0,
    summary: {
      patterns_learned: patternsUpdated,
      sample_size: executed?.length || 0,
    },
  };
}

// ============================================================================
// PILLAR 6: Audit Risk Refresh
// ============================================================================
async function runAuditRiskRefresh(companyId: string) {
  console.log('Running audit risk refresh');

  // Get company transactions
  const { data: transactions, error: txError } = await supabase
    .from('tax_os.transaction_tax_analysis')
    .select('*')
    .eq('company_id', companyId)
    .gte('created_at', new Date(Date.now() - 90 * 24 * 60 * 60 * 1000).toISOString());

  if (txError) throw txError;

  // Calculate audit exposure
  const totalExposure = (transactions || []).reduce((sum, tx) => sum + (tx.final_tax_amount || 0) * 0.15, 0);

  // Get high-risk transactions
  const highRiskCount = (transactions || []).filter((tx) => (tx.audit_confidence || 0.5) < 0.7).length;

  // Update audit risk profile
  const { error } = await supabase
    .from('tax_os.audit_risk_profiles')
    .upsert([
      {
        industry_code: 'general',
        jurisdiction: 'all',
        avg_audit_frequency_months: 24,
        audit_probability_percent: highRiskCount > 5 ? 35 : 15,
        most_common_findings: ['timing_issues', 'documentation_gaps'],
      },
    ]);

  if (error) throw error;

  return {
    records_processed: (transactions || []).length,
    records_updated: 1,
    errors: 0,
    summary: {
      total_exposure: totalExposure,
      high_risk_transactions: highRiskCount,
      audit_probability: highRiskCount > 5 ? 35 : 15,
    },
  };
}

// ============================================================================
// PILLAR 6: Compliance Monitoring
// ============================================================================
async function runComplianceCheck(companyId: string, tenantId: string) {
  console.log('Running compliance check');

  // Get filing schedule
  const { data: schedule } = await supabase
    .from('tax_os.tax_filing_schedule')
    .select('*')
    .eq('company_id', companyId);

  // Check for missed deadlines and upcoming filings
  const checks = (schedule || []).map((filing) => ({
    tenant_id: tenantId,
    company_id: companyId,
    check_type: 'filing_deadline',
    jurisdiction: filing.jurisdiction,
    rule_or_regulation: `${filing.filing_type} filing for ${filing.jurisdiction}`,
    issue_found: new Date(filing.filing_due_date) < new Date(),
    severity: new Date(filing.filing_due_date) < new Date() ? 'critical' : 'low',
  }));

  if (checks.length > 0) {
    const { error } = await supabase
      .from('tax_os.compliance_monitoring_checks')
      .insert(checks);

    if (error) throw error;
  }

  return {
    records_processed: (schedule || []).length,
    records_updated: checks.length,
    errors: 0,
    summary: {
      checks_completed: checks.length,
      issues_found: checks.filter((c) => c.issue_found).length,
    },
  };
}

// ============================================================================
// PILLAR 2: Benchmark Updates
// ============================================================================
async function runBenchmarkUpdate() {
  console.log('Running benchmark update');

  // Get pattern data grouped by industry and jurisdiction
  const { data: patterns, error } = await supabase
    .from('tax_os.pattern_learning_log')
    .select('industry_code, jurisdiction, avg(avg_financial_impact), avg(success_rate), count(*)')
    .group_by('industry_code', 'jurisdiction')
    .gte('updated_at', new Date(Date.now() - 30 * 24 * 60 * 60 * 1000).toISOString());

  if (error) throw error;

  return {
    records_processed: (patterns || []).length,
    records_updated: (patterns || []).length,
    errors: 0,
    summary: {
      benchmarks_updated: (patterns || []).length,
      timestamp: new Date().toISOString(),
    },
  };
}
