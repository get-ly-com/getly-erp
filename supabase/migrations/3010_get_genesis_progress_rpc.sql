-- RPC: get_genesis_progress - Get company creation progress
-- Migration: 3010

CREATE OR REPLACE FUNCTION genesis.get_genesis_progress(p_company_id uuid)
RETURNS jsonb AS $$
DECLARE
  v_progress jsonb;
  v_total_jobs integer;
  v_completed_jobs integer;
  v_legal_complete boolean;
  v_tax_complete boolean;
  v_bank_complete boolean;
  v_branding_complete boolean;
  v_marketing_complete boolean;
  v_revenue_complete boolean;
BEGIN
  -- Get job completion status
  SELECT COUNT(*) INTO v_total_jobs FROM genesis.genesis_jobs WHERE company_id = p_company_id;
  SELECT COUNT(*) INTO v_completed_jobs FROM genesis.genesis_jobs
    WHERE company_id = p_company_id AND status = 'completed';

  -- Check specific stages
  SELECT status = 'completed' INTO v_legal_complete FROM genesis.genesis_jobs
    WHERE company_id = p_company_id AND stage = 'legal_entity_setup';

  SELECT status = 'completed' INTO v_tax_complete FROM genesis.genesis_jobs
    WHERE company_id = p_company_id AND stage = 'tax_registration';

  SELECT status = 'completed' INTO v_bank_complete FROM genesis.genesis_jobs
    WHERE company_id = p_company_id AND stage = 'bank_account_setup';

  SELECT status = 'completed' INTO v_branding_complete FROM genesis.genesis_jobs
    WHERE company_id = p_company_id AND stage = 'brand_assets_generation';

  SELECT status = 'completed' INTO v_marketing_complete FROM genesis.genesis_jobs
    WHERE company_id = p_company_id AND stage = 'initial_market_positioning';

  SELECT status = 'completed' INTO v_revenue_complete FROM genesis.genesis_jobs
    WHERE company_id = p_company_id AND stage = 'revenue_tracking_setup';

  v_progress := jsonb_build_object(
    'company_id', p_company_id,
    'total_progress_percent', CASE WHEN v_total_jobs = 0 THEN 0 ELSE (v_completed_jobs * 100 / v_total_jobs) END,
    'legal_complete', COALESCE(v_legal_complete, false),
    'tax_complete', COALESCE(v_tax_complete, false),
    'bank_complete', COALESCE(v_bank_complete, false),
    'branding_complete', COALESCE(v_branding_complete, false),
    'marketing_complete', COALESCE(v_marketing_complete, false),
    'revenue_complete', COALESCE(v_revenue_complete, false),
    'completed_jobs', v_completed_jobs,
    'total_jobs', v_total_jobs
  );

  RETURN v_progress;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Grant execute to authenticated users
GRANT EXECUTE ON FUNCTION genesis.get_genesis_progress(uuid) TO authenticated;
