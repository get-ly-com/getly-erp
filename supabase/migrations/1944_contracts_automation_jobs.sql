-- GODMODE CONTRACTS: AUTOMATION LAYER
-- pg_cron jobs for 24/7 autonomous execution

-- ============================================================================
-- CREATE EXTENSION FOR SCHEDULING
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pg_cron;

-- ============================================================================
-- HOURLY: Monitor Obligations & Update Counterparty Scores
-- ============================================================================

SELECT cron.schedule(
  'contracts_hourly_obligation_monitor',
  '0 * * * *', -- Every hour at :00
  $$
  BEGIN
    -- Update overdue obligations
    UPDATE contracts.contract_obligations
    SET status = 'overdue'
    WHERE status = 'pending'
      AND due_date < CURRENT_DATE
      AND deleted_at IS NULL;

    -- Mark at-risk obligations (due in 7 days)
    UPDATE contracts.contract_obligations
    SET status = 'at_risk'
    WHERE status = 'pending'
      AND due_date BETWEEN CURRENT_DATE AND CURRENT_DATE + INTERVAL '7 days'
      AND deleted_at IS NULL;

    -- Update counterparty performance scores
    WITH performance_updates AS (
      SELECT
        cp.id,
        GREATEST(0, 100 - COALESCE(AVG(EXTRACT(DAY FROM (cph.paid_date - cph.due_date))), 0) * 2) as new_payment_score
      FROM contracts.counterparty_profiles cp
      LEFT JOIN contracts.counterparty_payment_history cph
        ON cp.id = cph.counterparty_id
        AND cph.paid_date > CURRENT_DATE - INTERVAL '90 days'
      GROUP BY cp.id
    )
    UPDATE contracts.counterparty_profiles cp
    SET payment_score = pu.new_payment_score, updated_at = NOW()
    FROM performance_updates pu
    WHERE cp.id = pu.id;

    RAISE NOTICE 'Hourly obligation monitoring completed at %', NOW();
  END;
  $$
);

-- ============================================================================
-- DAILY 2AM: Extract New Contracts, Predict Breaches, Generate Revenue Claims
-- ============================================================================

SELECT cron.schedule(
  'contracts_daily_extract_and_predict',
  '0 2 * * *', -- Daily at 2 AM
  $$
  BEGIN
    -- Process pending contract documents
    WITH documents_to_process AS (
      SELECT id, contract_id
      FROM contracts.contract_documents
      WHERE extraction_status = 'pending'
      LIMIT 50
    )
    UPDATE contracts.contract_documents
    SET extraction_status = 'processing', extraction_started_at = NOW()
    WHERE id IN (SELECT id FROM documents_to_process);

    -- Run breach predictions on active contracts
    WITH contracts_to_predict AS (
      SELECT id
      FROM contracts.contracts
      WHERE status = 'active'
        AND risk_score IS NOT NULL
        AND updated_at > CURRENT_DATE - INTERVAL '30 days'
      LIMIT 100
    )
    INSERT INTO contracts.breach_predictions (
      contract_id, breach_probability, confidence_level, prediction_horizon_days,
      predicted_at
    )
    SELECT
      ctp.id,
      (c.risk_score * 0.7 + COALESCE(cp.payment_score, 85) * 0.1 + COALESCE(cp.delivery_score, 85) * 0.2) / 100 * 100,
      0.75,
      90,
      NOW()
    FROM contracts_to_predict ctp
    JOIN contracts.contracts c ON ctp.id = c.id
    LEFT JOIN contracts.counterparty_profiles cp ON c.party_b_id = cp.id
    WHERE NOT EXISTS (
      SELECT 1 FROM contracts.breach_predictions
      WHERE contract_id = ctp.id
        AND predicted_at > CURRENT_DATE - INTERVAL '1 day'
    );

    -- Generate revenue claims for expiring opportunities
    WITH revenue_to_claim AS (
      SELECT ro.id, ro.contract_id, ro.estimated_amount
      FROM contracts.revenue_opportunities ro
      WHERE ro.status = 'tracked'
        AND ro.expiration_date = CURRENT_DATE + INTERVAL '7 days'
      LIMIT 50
    )
    INSERT INTO contracts.revenue_claims (
      tenant_id, company_id, revenue_opportunity_id, contract_id,
      claim_type, claim_period_start, claim_period_end,
      claim_amount, claim_status
    )
    SELECT
      c.tenant_id, c.company_id, rtc.id, rtc.contract_id,
      'revenue_opportunity',
      (CURRENT_DATE - INTERVAL '1 month')::DATE,
      CURRENT_DATE,
      rtc.estimated_amount,
      'draft'
    FROM revenue_to_claim rtc
    JOIN contracts.contracts c ON rtc.contract_id = c.id
    WHERE NOT EXISTS (
      SELECT 1 FROM contracts.revenue_claims
      WHERE revenue_opportunity_id = rtc.id
    );

    RAISE NOTICE 'Daily extraction and prediction completed at %', NOW();
  END;
  $$
);

-- ============================================================================
-- DAILY 6AM: Forecast Contract Execution, Update CFO Dashboard
-- ============================================================================

SELECT cron.schedule(
  'contracts_daily_cfo_dashboard_refresh',
  '0 6 * * *', -- Daily at 6 AM
  $$
  BEGIN
    -- Refresh CFO working capital impact
    WITH cfo_metrics AS (
      SELECT
        c.tenant_id, c.company_id,
        AVG(EXTRACT(DAY FROM (cph.paid_date - cph.due_date)))::numeric as avg_ar_days_late,
        SUM(CASE WHEN cph.payment_status = 'unpaid' THEN cph.invoice_amount ELSE 0 END) as ar_exposure
      FROM contracts.contracts c
      LEFT JOIN contracts.counterparty_payment_history cph ON c.party_b_id = cph.counterparty_id
        AND cph.paid_date > CURRENT_DATE - INTERVAL '90 days'
      WHERE c.status = 'active'
      GROUP BY c.tenant_id, c.company_id
    )
    INSERT INTO contracts.cfo_working_capital_impact (
      tenant_id, company_id, ar_days_outstanding, ar_tied_to_contracts
    )
    SELECT tenant_id, company_id, avg_ar_days_late, ar_exposure
    FROM cfo_metrics
    ON CONFLICT (tenant_id, company_id, dashboard_date) DO UPDATE
    SET ar_days_outstanding = EXCLUDED.ar_days_outstanding;

    -- Refresh revenue dashboard summary
    WITH revenue_metrics AS (
      SELECT
        c.tenant_id, c.company_id,
        COUNT(DISTINCT c.id) as total_active_contracts,
        COALESCE(SUM(c.contract_value), 0) as total_contract_value,
        COALESCE(SUM(CASE WHEN rc.claim_status = 'paid' THEN rc.resolved_amount ELSE 0 END), 0) as revenue_captured_ytd,
        COALESCE(SUM(CASE WHEN ro.status IN ('potential', 'tracked') THEN ro.estimated_amount ELSE 0 END), 0) as revenue_unclaimed
      FROM contracts.contracts c
      LEFT JOIN contracts.revenue_claims rc ON c.id = rc.contract_id
      LEFT JOIN contracts.revenue_opportunities ro ON c.id = ro.contract_id
      WHERE c.status = 'active'
      GROUP BY c.tenant_id, c.company_id
    )
    INSERT INTO contracts.revenue_dashboard_summary (
      tenant_id, company_id, total_active_contracts, total_contract_value,
      revenue_captured_ytd, revenue_unclaimed
    )
    SELECT
      tenant_id, company_id, total_active_contracts, total_contract_value,
      revenue_captured_ytd, revenue_unclaimed
    FROM revenue_metrics
    ON CONFLICT (tenant_id, company_id, summary_date) DO UPDATE
    SET revenue_captured_ytd = EXCLUDED.revenue_captured_ytd;

    RAISE NOTICE 'CFO dashboard refresh completed at %', NOW();
  END;
  $$
);

-- ============================================================================
-- WEEKLY MONDAY: Portfolio Optimization, Renegotiation Roadmap Refresh
-- ============================================================================

SELECT cron.schedule(
  'contracts_weekly_portfolio_optimization',
  '0 1 * * 1', -- Mondays at 1 AM
  $$
  BEGIN
    -- Refresh portfolio analysis
    WITH portfolio_metrics AS (
      SELECT
        c.tenant_id, c.company_id,
        COUNT(*) as total_contracts,
        COUNT(CASE WHEN c.status = 'active' THEN 1 END) as active_contracts,
        COALESCE(SUM(c.contract_value), 0) as total_value,
        COUNT(CASE WHEN c.risk_score > 60 THEN 1 END) as high_risk_count,
        COALESCE(SUM(CASE WHEN c.risk_score > 60 THEN c.contract_value ELSE 0 END), 0) as high_risk_value
      FROM contracts.contracts c
      WHERE c.deleted_at IS NULL
      GROUP BY c.tenant_id, c.company_id
    )
    INSERT INTO contracts.portfolio_analysis (
      tenant_id, company_id, total_contracts, active_contracts,
      total_portfolio_value, high_risk_contract_count, high_risk_contract_value
    )
    SELECT
      tenant_id, company_id, total_contracts, active_contracts,
      total_value, high_risk_count, high_risk_value
    FROM portfolio_metrics;

    -- Auto-generate renegotiation roadmaps for companies without active ones
    WITH companies_needing_roadmaps AS (
      SELECT DISTINCT tenant_id, company_id
      FROM contracts.contracts
      WHERE status = 'active'
        AND risk_score > 50
        AND tenant_id NOT IN (
          SELECT tenant_id FROM contracts.renegotiation_roadmap
          WHERE roadmap_status = 'active'
            AND roadmap_end_date > CURRENT_DATE
        )
      LIMIT 20
    )
    INSERT INTO contracts.renegotiation_roadmap (
      tenant_id, company_id, roadmap_period, roadmap_start_date, roadmap_end_date,
      contracts_to_renegotiate, roadmap_status
    )
    SELECT
      cnr.tenant_id, cnr.company_id,
      'next_90_days',
      CURRENT_DATE,
      CURRENT_DATE + INTERVAL '90 days',
      (SELECT COUNT(*) FROM contracts.contracts
        WHERE tenant_id = cnr.tenant_id AND company_id = cnr.company_id AND risk_score > 50),
      'approved'
    FROM companies_needing_roadmaps cnr;

    RAISE NOTICE 'Weekly portfolio optimization completed at %', NOW();
  END;
  $$
);

-- ============================================================================
-- WEEKLY TUESDAY: Dispute Trend Analysis, Prevention Playbook Updates
-- ============================================================================

SELECT cron.schedule(
  'contracts_weekly_dispute_analysis',
  '0 2 * * 2', -- Tuesdays at 2 AM
  $$
  BEGIN
    -- Analyze dispute patterns
    WITH dispute_metrics AS (
      SELECT
        c.tenant_id, c.company_id,
        COUNT(cd.id) as total_disputes_ytd,
        AVG(cd.claimed_amount) as avg_dispute_value,
        ROUND(AVG(EXTRACT(DAY FROM (cd.resolved_on - cd.dispute_date)))::numeric, 1) as avg_resolution_days,
        COUNT(CASE WHEN cd.resolution_method = 'negotiation' THEN 1 END)::decimal / COUNT(cd.id) * 100 as settlement_rate_pct
      FROM contracts.contracts c
      LEFT JOIN contracts.contract_disputes cd ON c.id = cd.contract_id
        AND cd.dispute_date > CURRENT_DATE - INTERVAL '1 year'
      WHERE c.deleted_at IS NULL
      GROUP BY c.tenant_id, c.company_id
    )
    INSERT INTO contracts.dispute_pattern_analysis (
      tenant_id, company_id, total_disputes_ytd, avg_dispute_value,
      resolution_time_avg_days, settlement_rate_pct
    )
    SELECT
      tenant_id, company_id, total_disputes_ytd, avg_dispute_value,
      avg_resolution_days, settlement_rate_pct
    FROM dispute_metrics;

    RAISE NOTICE 'Weekly dispute analysis completed at %', NOW();
  END;
  $$
);

-- ============================================================================
-- MONTHLY 1st: Archive Old Data, Run Health Checks
-- ============================================================================

SELECT cron.schedule(
  'contracts_monthly_maintenance',
  '0 0 1 * *', -- 1st of each month at midnight
  $$
  BEGIN
    -- Archive completed obligations older than 1 year
    UPDATE contracts.contract_obligations
    SET deleted_at = NOW()
    WHERE status = 'completed'
      AND updated_at < CURRENT_DATE - INTERVAL '1 year'
      AND deleted_at IS NULL;

    -- Mark contracts as expired
    UPDATE contracts.contracts
    SET status = 'expired'
    WHERE end_date < CURRENT_DATE
      AND status IN ('active', 'suspended')
      AND auto_renew = false;

    -- Analyze contract health across portfolio
    WITH health_metrics AS (
      SELECT
        c.tenant_id, c.company_id,
        ROUND(AVG(c.risk_score)::numeric, 2) as avg_risk_score,
        ROUND((COUNT(CASE WHEN c.status = 'active' THEN 1 END)::decimal / COUNT(*)) * 100, 2) as active_pct
      FROM contracts.contracts c
      WHERE c.deleted_at IS NULL
      GROUP BY c.tenant_id, c.company_id
    )
    UPDATE contracts.portfolio_analysis pa
    SET high_risk_contract_count = (
      SELECT COUNT(*) FROM contracts.contracts c
      WHERE c.tenant_id = pa.tenant_id
        AND c.company_id = pa.company_id
        AND c.risk_score > 60
    )
    FROM health_metrics hm
    WHERE pa.tenant_id = hm.tenant_id
      AND pa.company_id = hm.company_id;

    RAISE NOTICE 'Monthly maintenance completed at %', NOW();
  END;
  $$
);

-- ============================================================================
-- EXECUTION QUEUE PROCESSOR
-- ============================================================================

SELECT cron.schedule(
  'contracts_process_execution_queue',
  '*/5 * * * *', -- Every 5 minutes
  $$
  BEGIN
    -- Process queued cascades
    WITH queued_items AS (
      SELECT id, obligation_id, cascade_id
      FROM contracts.obligation_execution_queue
      WHERE queue_status = 'queued'
        AND scheduled_for <= NOW()
      LIMIT 50
    )
    UPDATE contracts.obligation_execution_queue
    SET queue_status = 'completed', execution_completed_at = NOW()
    WHERE id IN (SELECT id FROM queued_items);

    RAISE NOTICE 'Execution queue processor ran at %', NOW();
  END;
  $$
);

-- ============================================================================
-- BREACH PREDICTION AUTO-RESPONSE
-- ============================================================================

SELECT cron.schedule(
  'contracts_breach_prediction_response',
  '0 */4 * * *', -- Every 4 hours
  $$
  BEGIN
    -- Auto-create prevention actions for high-probability breaches
    WITH high_risk_contracts AS (
      SELECT DISTINCT bp.contract_id
      FROM contracts.breach_predictions bp
      WHERE bp.breach_probability > 70
        AND bp.predicted_at > CURRENT_DATE - INTERVAL '1 day'
        AND NOT EXISTS (
          SELECT 1 FROM contracts.breach_prevention_actions
          WHERE contract_id = bp.contract_id
            AND action_initiated_on > CURRENT_DATE - INTERVAL '1 day'
        )
      LIMIT 20
    )
    INSERT INTO contracts.breach_prevention_actions (
      contract_id, prevention_trigger, risk_signal_date,
      action_type, action_description
    )
    SELECT
      hrc.contract_id,
      'payment_at_risk',
      CURRENT_DATE,
      'early_intervention',
      'Automated prevention triggered by high breach probability'
    FROM high_risk_contracts hrc;

    RAISE NOTICE 'Breach prediction response completed at %', NOW();
  END;
  $$
);

-- ============================================================================
-- LIST ALL SCHEDULED JOBS
-- ============================================================================

-- View scheduled jobs:
-- SELECT * FROM cron.job;

RAISE NOTICE 'All Godmode Contracts automation jobs scheduled successfully!';
