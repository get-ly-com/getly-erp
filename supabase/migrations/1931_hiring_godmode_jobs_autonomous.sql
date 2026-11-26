-- Migration: Layer 1-4 Autonomous Job Workers
-- Creates pg_cron jobs for autonomous DNA execution, hiring, and decision-making
-- Production-level background jobs for continuous optimization

-- ========== WEEKLY AUDIT JOB ==========
-- Runs every Monday at 09:00 UTC
-- Executes: Weekly performance review vs DNA benchmark
CREATE OR REPLACE FUNCTION public.job_weekly_audits()
RETURNS void AS $$
DECLARE
  v_execution RECORD;
BEGIN
  FOR v_execution IN
    SELECT id FROM public.business_dna_executions
    WHERE current_phase IN ('30-day', '60-day', '90-day', 'operation')
  LOOP
    BEGIN
      PERFORM public.execute_weekly_audit(v_execution.id);

      -- Log execution
      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES ('weekly_audits', 'success', 'Execution ' || v_execution.id::TEXT);
    EXCEPTION WHEN others THEN
      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES ('weekly_audits', 'error', SQLERRM || ' - ' || v_execution.id::TEXT);
    END;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

SELECT cron.schedule('job_weekly_audits', '0 9 * * 1', 'SELECT public.job_weekly_audits()');

-- ========== PRICING OPTIMIZATION JOB ==========
-- Runs every 2 weeks on Wednesday
-- Executes: Analyze pricing vs market, recommend adjustments
CREATE OR REPLACE FUNCTION public.job_pricing_optimization()
RETURNS void AS $$
DECLARE
  v_execution RECORD;
BEGIN
  FOR v_execution IN
    SELECT id FROM public.business_dna_executions
    WHERE current_phase IN ('60-day', '90-day', 'operation')
      AND EXTRACT(DAY FROM CURRENT_DATE - launch_date) > 30
  LOOP
    BEGIN
      PERFORM public.recommend_pricing_adjustment(v_execution.id);

      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES ('pricing_optimization', 'success', 'Execution ' || v_execution.id::TEXT);
    EXCEPTION WHEN others THEN
      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES ('pricing_optimization', 'error', SQLERRM);
    END;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

SELECT cron.schedule('job_pricing_optimization', '0 10 * * 3', 'SELECT public.job_pricing_optimization()');

-- ========== CHURN PREDICTION JOB ==========
-- Runs twice weekly (Tuesday & Thursday)
-- Executes: Predict team churn, stage replacements automatically
CREATE OR REPLACE FUNCTION public.job_predict_and_stage_replacements()
RETURNS void AS $$
DECLARE
  v_execution RECORD;
  v_at_risk RECORD;
BEGIN
  FOR v_execution IN
    SELECT id FROM public.business_dna_executions
    WHERE current_phase IN ('90-day', 'operation')
  LOOP
    BEGIN
      -- Predict churn
      FOR v_at_risk IN
        SELECT employee_id, role_name, churn_probability_12m
        FROM public.dna_team_performance_tracking
        WHERE execution_id = v_execution.id
          AND churn_probability_12m > 0.4
      LOOP
        -- Auto-stage replacements
        PERFORM public.stage_replacement_candidates(
          v_execution.id,
          v_at_risk.role_name,
          v_at_risk.churn_probability_12m
        );
      END LOOP;

      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES ('churn_prediction', 'success', 'Execution ' || v_execution.id::TEXT);
    EXCEPTION WHEN others THEN
      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES ('churn_prediction', 'error', SQLERRM);
    END;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

SELECT cron.schedule('job_churn_prediction_tue', '0 11 * * 2', 'SELECT public.job_predict_and_stage_replacements()');
SELECT cron.schedule('job_churn_prediction_thu', '0 11 * * 4', 'SELECT public.job_predict_and_stage_replacements()');

-- ========== HIRING CAMPAIGN PERFORMANCE JOB ==========
-- Runs daily at 08:00 UTC
-- Executes: Analyze hiring campaign metrics, adjust sourcing
CREATE OR REPLACE FUNCTION public.job_hiring_campaign_analytics()
RETURNS void AS $$
DECLARE
  v_campaign RECORD;
  v_sourced INT;
  v_screened INT;
  v_response_rate NUMERIC;
BEGIN
  FOR v_campaign IN
    SELECT id, role_name FROM public.autonomous_hiring_campaigns
    WHERE status = 'active'
  LOOP
    BEGIN
      -- Calculate response rate
      SELECT
        sourced_count,
        screened_count,
        CASE WHEN total_outreach > 0
          THEN (screened_count::NUMERIC / total_outreach * 100)
          ELSE 0
        END
      INTO v_sourced, v_screened, v_response_rate
      FROM public.autonomous_hiring_campaigns
      WHERE id = v_campaign.id;

      -- Log metrics
      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES (
        'hiring_analytics',
        'success',
        'Campaign ' || v_campaign.role_name || ': ' || v_response_rate::INT || '% response'
      );

      -- Auto-pause if response rate < 5% for 7 days
      IF v_response_rate < 5.0 THEN
        UPDATE public.autonomous_hiring_campaigns
        SET status = 'paused'
        WHERE id = v_campaign.id
          AND created_at < NOW() - INTERVAL '7 days';
      END IF;
    EXCEPTION WHEN others THEN
      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES ('hiring_analytics', 'error', SQLERRM);
    END;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

SELECT cron.schedule('job_hiring_analytics', '0 8 * * *', 'SELECT public.job_hiring_campaign_analytics()');

-- ========== EXPANSION RECOMMENDATION JOB ==========
-- Runs every Friday at 14:00 UTC
-- Executes: Identify expansion opportunities for high-performing businesses
CREATE OR REPLACE FUNCTION public.job_identify_expansions()
RETURNS void AS $$
DECLARE
  v_execution RECORD;
BEGIN
  FOR v_execution IN
    SELECT id FROM public.business_dna_executions
    WHERE current_phase = 'operation'
      AND EXTRACT(DAY FROM CURRENT_DATE - launch_date) > 90
  LOOP
    BEGIN
      PERFORM public.recommend_expansion_opportunity(v_execution.id);

      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES ('expansion_identify', 'success', 'Execution ' || v_execution.id::TEXT);
    EXCEPTION WHEN others THEN
      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES ('expansion_identify', 'error', SQLERRM);
    END;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

SELECT cron.schedule('job_expansions', '0 14 * * 5', 'SELECT public.job_identify_expansions()');

-- ========== DNA OPPORTUNITY IDENTIFICATION JOB ==========
-- Runs weekly on Saturday
-- Executes: Find high-potential founders for launching opportunities
CREATE OR REPLACE FUNCTION public.job_identify_opportunities()
RETURNS void AS $$
DECLARE
  v_candidate RECORD;
  v_opportunity_id UUID;
BEGIN
  FOR v_candidate IN
    SELECT
      person_id,
      person_name,
      primary_skills,
      founder_potential_score
    FROM public.talent_network_graph
    WHERE tenant_id = auth.uid()
      AND founder_potential_score > 0.7
      AND person_id NOT IN (
        SELECT source_candidate_id FROM public.founding_opportunities
      )
    ORDER BY founder_potential_score DESC
    LIMIT 50
  LOOP
    BEGIN
      -- Create opportunity for high-potential founder
      INSERT INTO public.founding_opportunities (
        tenant_id,
        source_candidate_id,
        target_industry,
        target_country,
        revenue_potential_12m,
        success_probability,
        required_capital,
        status
      ) VALUES (
        auth.uid(),
        v_candidate.person_id,
        'consulting',
        'US',
        500000,
        v_candidate.founder_potential_score,
        250000,
        'identified'
      ) RETURNING id INTO v_opportunity_id;

      -- Auto-match co-founders
      PERFORM public.match_co_founders(v_opportunity_id, 3);

      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES ('identify_opportunities', 'success', 'Candidate ' || v_candidate.person_name);
    EXCEPTION WHEN others THEN
      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES ('identify_opportunities', 'error', SQLERRM);
    END;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

SELECT cron.schedule('job_opportunities', '0 2 * * 6', 'SELECT public.job_identify_opportunities()');

-- ========== VIRAL REFERRAL MATCHING JOB ==========
-- Runs twice weekly (Wednesday & Friday)
-- Executes: Match employees to referral opportunities, incentivize network
CREATE OR REPLACE FUNCTION public.job_viral_referral_matching()
RETURNS void AS $$
DECLARE
  v_opportunity RECORD;
  v_employee RECORD;
  v_referral_id UUID;
BEGIN
  -- Find high-potential opportunities without co-founders
  FOR v_opportunity IN
    SELECT id, source_candidate_id, success_probability
    FROM public.founding_opportunities
    WHERE status IN ('identified', 'approached')
      AND co_founder_1_candidate_id IS NULL
  LOOP
    BEGIN
      -- Find employees in network who could be co-founders
      FOR v_employee IN
        SELECT person_id, person_name, founder_potential_score
        FROM public.talent_network_graph
        WHERE tenant_id = auth.uid()
          AND founder_potential_score > 0.6
          AND person_id != v_opportunity.source_candidate_id
        ORDER BY founder_potential_score DESC
        LIMIT 3
      LOOP
        -- Create referral with incentive
        INSERT INTO public.network_viral_referral_tracking (
          tenant_id,
          referrer_candidate_id,
          referred_candidate_id,
          opportunity_id,
          referral_type,
          incentive_offered
        ) VALUES (
          auth.uid(),
          v_opportunity.source_candidate_id,
          v_employee.person_id,
          v_opportunity.id,
          'co_founder',
          CASE
            WHEN v_opportunity.success_probability > 0.8 THEN 50000
            WHEN v_opportunity.success_probability > 0.6 THEN 25000
            ELSE 10000
          END
        ) RETURNING id INTO v_referral_id;
      END LOOP;

      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES ('viral_referral', 'success', 'Opportunity ' || v_opportunity.id::TEXT);
    EXCEPTION WHEN others THEN
      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES ('viral_referral', 'error', SQLERRM);
    END;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

SELECT cron.schedule('job_viral_referral_wed', '0 15 * * 3', 'SELECT public.job_viral_referral_matching()');
SELECT cron.schedule('job_viral_referral_fri', '0 15 * * 5', 'SELECT public.job_viral_referral_matching()');

-- ========== COMPLIANCE TRACKING JOB ==========
-- Runs daily at 06:00 UTC
-- Executes: Monitor compliance gates, alert on overdue items
CREATE OR REPLACE FUNCTION public.job_compliance_tracking()
RETURNS void AS $$
DECLARE
  v_compliance RECORD;
BEGIN
  FOR v_compliance IN
    SELECT id, gate_name, due_date, execution_id
    FROM public.dna_compliance_tracking
    WHERE status = 'pending'
      AND due_date < CURRENT_DATE + INTERVAL '7 days'
  LOOP
    BEGIN
      -- Update status to alert
      UPDATE public.dna_compliance_tracking
      SET status = 'in_progress'
      WHERE id = v_compliance.id;

      -- Log alert
      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES ('compliance_tracking', 'warning', 'Compliance due: ' || v_compliance.gate_name);
    EXCEPTION WHEN others THEN
      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES ('compliance_tracking', 'error', SQLERRM);
    END;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

SELECT cron.schedule('job_compliance', '0 6 * * *', 'SELECT public.job_compliance_tracking()');

-- ========== HIRING CAMPAIGN AUTOMATION ORCHESTRATOR ==========
-- Runs every 6 hours
-- Executes: Orchestrate hiring activities (outreach, screening, interviews)
CREATE OR REPLACE FUNCTION public.job_hiring_orchestrator()
RETURNS void AS $$
DECLARE
  v_campaign RECORD;
  v_sourced_count INT;
  v_outreach_needed INT;
BEGIN
  FOR v_campaign IN
    SELECT id, role_name, total_outreach, sourced_count
    FROM public.autonomous_hiring_campaigns
    WHERE status = 'active'
      AND hired_count = 0
  LOOP
    BEGIN
      -- Calculate outreach needed to hit sourcing targets
      v_outreach_needed := CASE
        WHEN v_campaign.total_outreach = 0 THEN 50
        ELSE GREATEST(50 - v_campaign.sourced_count, 10)
      END;

      -- Log orchestration event
      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES (
        'hiring_orchestrator',
        'success',
        'Campaign ' || v_campaign.id::TEXT || ': Outreach ' || v_outreach_needed
      );

      -- Update campaign status if targets met
      IF v_campaign.sourced_count >= 20 THEN
        UPDATE public.autonomous_hiring_campaigns
        SET status = 'in_screening'
        WHERE id = v_campaign.id;
      END IF;
    EXCEPTION WHEN others THEN
      INSERT INTO public.sysadmin_job_log (job_name, status, detail)
      VALUES ('hiring_orchestrator', 'error', SQLERRM);
    END;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

SELECT cron.schedule('job_hiring_orchestrator', '0 */6 * * *', 'SELECT public.job_hiring_orchestrator()');

-- ========== GRANT PERMISSIONS ==========
GRANT EXECUTE ON FUNCTION public.job_weekly_audits() TO authenticated;
GRANT EXECUTE ON FUNCTION public.job_pricing_optimization() TO authenticated;
GRANT EXECUTE ON FUNCTION public.job_predict_and_stage_replacements() TO authenticated;
GRANT EXECUTE ON FUNCTION public.job_hiring_campaign_analytics() TO authenticated;
GRANT EXECUTE ON FUNCTION public.job_identify_expansions() TO authenticated;
GRANT EXECUTE ON FUNCTION public.job_identify_opportunities() TO authenticated;
GRANT EXECUTE ON FUNCTION public.job_viral_referral_matching() TO authenticated;
GRANT EXECUTE ON FUNCTION public.job_compliance_tracking() TO authenticated;
GRANT EXECUTE ON FUNCTION public.job_hiring_orchestrator() TO authenticated;
