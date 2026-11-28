-- 1655: Data Source Flags - Distinguish real vs imported vs demo vs AI estimates
-- Never present estimate as fact; show confidence scores

CREATE TABLE IF NOT EXISTS governance.data_source_flags (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,

  -- Record identification
  schema_name TEXT NOT NULL,
  table_name TEXT NOT NULL,
  record_id UUID NOT NULL,

  -- Source classification
  source_type TEXT NOT NULL CHECK (source_type IN ('real_business', 'imported_legacy', 'demo', 'ai_estimate')),

  -- Confidence scoring (for estimates)
  confidence_score NUMERIC(5, 2) CHECK (confidence_score IS NULL OR (confidence_score >= 0 AND confidence_score <= 1)),

  -- Confidence breakdown (for AI estimates)
  confidence_basis JSONB,  -- {model: 'haiku-5.5', factors: {...}}

  -- Source details
  source_system TEXT,  -- e.g., 'SAP', 'oracle', 'manual', 'ai-inference'
  imported_from TEXT,
  imported_at TIMESTAMPTZ,

  -- Approval tracking (for estimates)
  requires_human_review BOOLEAN NOT NULL DEFAULT false,
  reviewed_by UUID,
  reviewed_at TIMESTAMPTZ,
  review_status TEXT CHECK (review_status IN ('approved', 'rejected', 'pending')),
  review_comments TEXT,

  -- Human confirmation
  human_confirmed_by UUID,
  human_confirmed_at TIMESTAMPTZ,

  -- Data change tracking
  original_value TEXT,
  current_value TEXT,

  -- Timestamps
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  -- Metadata
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,

  UNIQUE (tenant_id, schema_name, table_name, record_id)
);
CREATE INDEX IF NOT EXISTS data_source_flags_tenant ON governance.data_source_flags (tenant_id);
CREATE INDEX IF NOT EXISTS data_source_flags_source_type ON governance.data_source_flags (source_type);
CREATE INDEX IF NOT EXISTS data_source_flags_confidence ON governance.data_source_flags (confidence_score ASC);
CREATE INDEX IF NOT EXISTS data_source_flags_pending_review ON governance.data_source_flags (requires_human_review, review_status);
CREATE INDEX IF NOT EXISTS data_source_flags_estimate ON governance.data_source_flags (tenant_id, source_type) WHERE source_type = 'ai_estimate';

-- Flag application audit trail
CREATE TABLE IF NOT EXISTS governance.data_source_flags_audit (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL,
  flag_id UUID NOT NULL REFERENCES governance.data_source_flags (id) ON DELETE CASCADE,

  action TEXT NOT NULL CHECK (action IN ('created', 'updated', 'reviewed', 'approved', 'confirmed')),
  action_by UUID,
  action_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  before_values JSONB,
  after_values JSONB,

  metadata JSONB NOT NULL DEFAULT '{}'::jsonb
);
CREATE INDEX IF NOT EXISTS data_source_flags_audit_flag ON governance.data_source_flags_audit (flag_id);

-- Global data quality catalog - aggregate stats
CREATE TABLE IF NOT EXISTS governance.data_source_statistics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,

  -- Aggregation period
  period_start DATE NOT NULL,
  period_end DATE NOT NULL,

  -- By source type
  real_business_count INT DEFAULT 0,
  imported_legacy_count INT DEFAULT 0,
  demo_count INT DEFAULT 0,
  ai_estimate_count INT DEFAULT 0,

  -- Estimates breakdown
  ai_estimates_pending_review INT DEFAULT 0,
  ai_estimates_approved INT DEFAULT 0,
  ai_estimates_rejected INT DEFAULT 0,

  -- Quality
  avg_estimate_confidence NUMERIC(5, 2),
  min_estimate_confidence NUMERIC(5, 2),
  max_estimate_confidence NUMERIC(5, 2),

  -- Totals
  total_flagged_records INT DEFAULT 0,
  total_records INT,

  -- Timestamps
  calculated_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  UNIQUE (tenant_id, period_start, period_end)
);
CREATE INDEX IF NOT EXISTS data_source_statistics_tenant ON governance.data_source_statistics (tenant_id);

-- Data import batch tracking
CREATE TABLE IF NOT EXISTS governance.data_import_batches (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,

  source_system TEXT NOT NULL,
  import_file_name TEXT,
  import_file_hash TEXT,

  -- Batch details
  total_records INT NOT NULL,
  successful_records INT DEFAULT 0,
  failed_records INT DEFAULT 0,

  -- Source classification
  import_as_source_type TEXT NOT NULL DEFAULT 'imported_legacy' CHECK (import_as_source_type IN ('real_business', 'imported_legacy', 'demo')),

  -- Timing
  import_started_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  import_completed_at TIMESTAMPTZ,

  -- Validation
  validation_rules_applied TEXT[],
  validation_passed BOOLEAN,
  validation_errors JSONB,

  -- Audit
  imported_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  metadata JSONB NOT NULL DEFAULT '{}'::jsonb
);
CREATE INDEX IF NOT EXISTS data_import_batches_tenant ON governance.data_import_batches (tenant_id);
CREATE INDEX IF NOT EXISTS data_import_batches_source ON governance.data_import_batches (source_system);

-- ========================================== FUNCTIONS: Source Flagging

CREATE OR REPLACE FUNCTION governance.flag_record_source(
  p_tenant UUID,
  p_schema_name TEXT,
  p_table_name TEXT,
  p_record_id UUID,
  p_source_type TEXT,
  p_confidence_score NUMERIC DEFAULT NULL,
  p_source_system TEXT DEFAULT NULL,
  p_created_by UUID DEFAULT NULL
) RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id UUID;
BEGIN
  INSERT INTO governance.data_source_flags (
    tenant_id, schema_name, table_name, record_id, source_type,
    confidence_score, source_system, created_by,
    requires_human_review
  ) VALUES (
    p_tenant, p_schema_name, p_table_name, p_record_id, p_source_type,
    p_confidence_score, p_source_system, created_by,
    CASE WHEN p_source_type = 'ai_estimate' THEN true ELSE false END
  )
  ON CONFLICT (tenant_id, schema_name, table_name, record_id) DO UPDATE SET
    source_type = p_source_type,
    confidence_score = COALESCE(p_confidence_score, EXCLUDED.confidence_score),
    source_system = COALESCE(p_source_system, EXCLUDED.source_system),
    updated_at = now()
  RETURNING id INTO v_id;

  INSERT INTO governance.data_source_flags_audit (
    tenant_id, flag_id, action, action_by
  ) VALUES (
    p_tenant, v_id, 'created', p_created_by
  );

  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION governance.review_ai_estimate(
  p_flag_id UUID,
  p_reviewed_by UUID,
  p_review_status TEXT,
  p_review_comments TEXT DEFAULT NULL
) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  UPDATE governance.data_source_flags
  SET
    reviewed_by = p_reviewed_by,
    reviewed_at = now(),
    review_status = p_review_status,
    review_comments = p_review_comments,
    requires_human_review = false
  WHERE id = p_flag_id;

  INSERT INTO governance.data_source_flags_audit (
    flag_id, action, action_by
  ) SELECT id, 'reviewed', p_reviewed_by FROM governance.data_source_flags WHERE id = p_flag_id;
END;
$$;

CREATE OR REPLACE FUNCTION governance.confirm_data_as_human_verified(
  p_flag_id UUID,
  p_confirmed_by UUID
) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  UPDATE governance.data_source_flags
  SET
    human_confirmed_by = p_confirmed_by,
    human_confirmed_at = now(),
    requires_human_review = false
  WHERE id = p_flag_id;

  INSERT INTO governance.data_source_flags_audit (
    flag_id, action, action_by
  ) SELECT id, 'confirmed', p_confirmed_by FROM governance.data_source_flags WHERE id = p_flag_id;
END;
$$;

CREATE OR REPLACE FUNCTION governance.get_records_needing_review(p_tenant UUID)
RETURNS TABLE (
  flag_id UUID,
  schema_name TEXT,
  table_name TEXT,
  record_id UUID,
  source_type TEXT,
  confidence_score NUMERIC,
  created_at TIMESTAMPTZ
) LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  SELECT
    id, schema_name, table_name, record_id, source_type,
    confidence_score, created_at
  FROM governance.data_source_flags
  WHERE tenant_id = p_tenant
    AND requires_human_review = true
    AND (review_status IS NULL OR review_status = 'pending')
  ORDER BY confidence_score ASC, created_at;
$$;

CREATE OR REPLACE FUNCTION governance.get_data_summary(p_tenant UUID)
RETURNS TABLE (
  total_records INT,
  real_business_records INT,
  imported_legacy_records INT,
  demo_records INT,
  ai_estimate_records INT,
  ai_estimates_pending_review INT,
  avg_estimate_confidence NUMERIC
) LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  SELECT
    COUNT(*)::INT,
    COUNT(CASE WHEN source_type = 'real_business' THEN 1 END)::INT,
    COUNT(CASE WHEN source_type = 'imported_legacy' THEN 1 END)::INT,
    COUNT(CASE WHEN source_type = 'demo' THEN 1 END)::INT,
    COUNT(CASE WHEN source_type = 'ai_estimate' THEN 1 END)::INT,
    COUNT(CASE WHEN source_type = 'ai_estimate' AND requires_human_review THEN 1 END)::INT,
    AVG(CASE WHEN source_type = 'ai_estimate' THEN confidence_score END)
  FROM governance.data_source_flags
  WHERE tenant_id = p_tenant;
$$;

CREATE OR REPLACE FUNCTION governance.flag_records_from_import(
  p_tenant UUID,
  p_schema_name TEXT,
  p_table_name TEXT,
  p_source_system TEXT,
  p_source_type TEXT DEFAULT 'imported_legacy',
  p_record_ids UUID[] DEFAULT NULL
) RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_count INT;
BEGIN
  INSERT INTO governance.data_source_flags (
    tenant_id, schema_name, table_name, record_id, source_type, source_system,
    requires_human_review
  )
  SELECT
    p_tenant, p_schema_name, p_table_name, r.id, p_source_type, p_source_system,
    false
  FROM (SELECT * FROM unnest(p_record_ids) AS id) r
  ON CONFLICT (tenant_id, schema_name, table_name, record_id) DO NOTHING;

  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

-- ========================================== VIEWS: Data Quality Dashboards

CREATE OR REPLACE VIEW governance.v_data_quality_summary AS
SELECT
  d.tenant_id,
  COUNT(*) as total_records,
  COUNT(CASE WHEN d.source_type = 'real_business' THEN 1 END) as real_business_count,
  COUNT(CASE WHEN d.source_type = 'imported_legacy' THEN 1 END) as imported_legacy_count,
  COUNT(CASE WHEN d.source_type = 'demo' THEN 1 END) as demo_count,
  COUNT(CASE WHEN d.source_type = 'ai_estimate' THEN 1 END) as ai_estimate_count,
  COUNT(CASE WHEN d.source_type = 'ai_estimate' AND d.requires_human_review THEN 1 END) as estimates_pending_review,
  COUNT(CASE WHEN d.source_type = 'ai_estimate' AND d.review_status = 'approved' THEN 1 END) as estimates_approved,
  ROUND(AVG(CASE WHEN d.source_type = 'ai_estimate' THEN d.confidence_score END)::numeric, 2) as avg_estimate_confidence,
  MIN(CASE WHEN d.source_type = 'ai_estimate' THEN d.confidence_score END) as min_estimate_confidence,
  MAX(CASE WHEN d.source_type = 'ai_estimate' THEN d.confidence_score END) as max_estimate_confidence
FROM governance.data_source_flags d
GROUP BY d.tenant_id;

-- ========================================== PERMISSIONS

GRANT SELECT, INSERT ON governance.data_source_flags TO authenticated;
GRANT SELECT ON governance.data_source_flags_audit TO authenticated;
GRANT SELECT ON governance.data_import_batches TO authenticated;
GRANT SELECT ON governance.data_source_statistics TO authenticated;
GRANT EXECUTE ON FUNCTION governance.flag_record_source TO authenticated;
GRANT EXECUTE ON FUNCTION governance.review_ai_estimate TO authenticated;
GRANT EXECUTE ON FUNCTION governance.confirm_data_as_human_verified TO authenticated;
GRANT EXECUTE ON FUNCTION governance.get_records_needing_review TO authenticated;
GRANT EXECUTE ON FUNCTION governance.get_data_summary TO authenticated;
GRANT EXECUTE ON FUNCTION governance.flag_records_from_import TO authenticated;
GRANT SELECT ON governance.v_data_quality_summary TO authenticated;

notify pgrst, 'reload schema';
