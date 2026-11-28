-- 1652: Data Lineage - Track data transformations and sources
-- Records where every field comes from, transformations applied, audit trail

CREATE TABLE IF NOT EXISTS governance.data_lineage (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,

  -- Source
  source_schema TEXT NOT NULL,
  source_table TEXT NOT NULL,
  source_field TEXT NOT NULL,

  -- Transformation
  transformation_type TEXT CHECK (transformation_type IN ('direct', 'calculated', 'concatenated', 'mapped', 'aggregated', 'joined', 'custom_function')),
  transformation_sql TEXT,
  transformation_description TEXT,

  -- Target
  target_schema TEXT NOT NULL,
  target_table TEXT NOT NULL,
  target_field TEXT NOT NULL,

  -- Confidence
  confidence_score NUMERIC(5, 2) DEFAULT 1.0,  -- 0-1

  -- Application tracking
  applied_by UUID,
  applied_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  applied_to_records INT,

  -- Audit
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  -- Circular reference detection
  is_circular BOOLEAN NOT NULL DEFAULT false,

  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,

  UNIQUE (tenant_id, source_schema, source_table, source_field, target_schema, target_table, target_field)
);
CREATE INDEX IF NOT EXISTS data_lineage_tenant ON governance.data_lineage (tenant_id);
CREATE INDEX IF NOT EXISTS data_lineage_source ON governance.data_lineage (source_schema, source_table, source_field);
CREATE INDEX IF NOT EXISTS data_lineage_target ON governance.data_lineage (target_schema, target_table, target_field);
CREATE INDEX IF NOT EXISTS data_lineage_circular ON governance.data_lineage (is_circular);

-- Data lineage audit trail - immutable log of lineage changes
CREATE TABLE IF NOT EXISTS governance.data_lineage_audit (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL,
  lineage_id UUID NOT NULL REFERENCES governance.data_lineage (id) ON DELETE CASCADE,

  action TEXT NOT NULL CHECK (action IN ('created', 'updated', 'activated', 'deactivated')),
  action_by UUID,
  action_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  before_values JSONB,
  after_values JSONB,

  metadata JSONB NOT NULL DEFAULT '{}'::jsonb
);
CREATE INDEX IF NOT EXISTS data_lineage_audit_lineage ON governance.data_lineage_audit (lineage_id);
CREATE INDEX IF NOT EXISTS data_lineage_audit_tenant ON governance.data_lineage_audit (tenant_id);

-- Data lineage dependencies - which lineages reference other lineages
CREATE TABLE IF NOT EXISTS governance.data_lineage_dependencies (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  lineage_id UUID NOT NULL REFERENCES governance.data_lineage (id) ON DELETE CASCADE,
  depends_on_lineage_id UUID NOT NULL REFERENCES governance.data_lineage (id) ON DELETE CASCADE,

  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  UNIQUE (lineage_id, depends_on_lineage_id)
);
CREATE INDEX IF NOT EXISTS data_lineage_dependencies_lineage ON governance.data_lineage_dependencies (lineage_id);
CREATE INDEX IF NOT EXISTS data_lineage_dependencies_depends ON governance.data_lineage_dependencies (depends_on_lineage_id);

-- ========================================== FUNCTIONS: Lineage Management

CREATE OR REPLACE FUNCTION governance.create_data_lineage(
  p_tenant UUID,
  p_source_schema TEXT,
  p_source_table TEXT,
  p_source_field TEXT,
  p_transformation_type TEXT,
  p_transformation_sql TEXT DEFAULT NULL,
  p_transformation_description TEXT DEFAULT NULL,
  p_target_schema TEXT,
  p_target_table TEXT,
  p_target_field TEXT,
  p_created_by UUID DEFAULT NULL
) RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id UUID;
BEGIN
  INSERT INTO governance.data_lineage (
    tenant_id, source_schema, source_table, source_field, transformation_type,
    transformation_sql, transformation_description, target_schema, target_table, target_field,
    created_by
  ) VALUES (
    p_tenant, p_source_schema, p_source_table, p_source_field, p_transformation_type,
    p_transformation_sql, p_transformation_description, p_target_schema, p_target_table, p_target_field,
    p_created_by
  ) RETURNING id INTO v_id;

  INSERT INTO governance.data_lineage_audit (
    tenant_id, lineage_id, action, action_by, after_values
  ) SELECT
    p_tenant, v_id, 'created', p_created_by,
    to_jsonb(governance.data_lineage.*) FROM governance.data_lineage WHERE id = v_id;

  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION governance.get_data_lineage_upstream(
  p_tenant UUID,
  p_target_schema TEXT,
  p_target_table TEXT,
  p_target_field TEXT,
  p_max_depth INT DEFAULT 10
) RETURNS TABLE (
  depth INT,
  source_schema TEXT,
  source_table TEXT,
  source_field TEXT,
  transformation_type TEXT,
  confidence_score NUMERIC,
  applied_at TIMESTAMPTZ
) LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  WITH RECURSIVE lineage_chain AS (
    SELECT
      1 as depth,
      source_schema, source_table, source_field,
      transformation_type, confidence_score, applied_at,
      array[id] as chain
    FROM governance.data_lineage
    WHERE tenant_id = p_tenant
      AND target_schema = p_target_schema
      AND target_table = p_target_table
      AND target_field = p_target_field

    UNION ALL

    SELECT
      lc.depth + 1,
      dl.source_schema, dl.source_table, dl.source_field,
      dl.transformation_type, dl.confidence_score, dl.applied_at,
      lc.chain || dl.id
    FROM lineage_chain lc
    JOIN governance.data_lineage dl ON (
      dl.tenant_id = p_tenant
      AND dl.target_schema = lc.source_schema
      AND dl.target_table = lc.source_table
      AND dl.target_field = lc.source_field
      AND NOT dl.id = ANY(lc.chain)
      AND lc.depth < p_max_depth
    )
  )
  SELECT depth, source_schema, source_table, source_field, transformation_type, confidence_score, applied_at
  FROM lineage_chain
  ORDER BY depth;
$$;

CREATE OR REPLACE FUNCTION governance.get_data_lineage_downstream(
  p_tenant UUID,
  p_source_schema TEXT,
  p_source_table TEXT,
  p_source_field TEXT,
  p_max_depth INT DEFAULT 10
) RETURNS TABLE (
  depth INT,
  target_schema TEXT,
  target_table TEXT,
  target_field TEXT,
  transformation_type TEXT,
  confidence_score NUMERIC,
  applied_at TIMESTAMPTZ
) LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  WITH RECURSIVE lineage_chain AS (
    SELECT
      1 as depth,
      target_schema, target_table, target_field,
      transformation_type, confidence_score, applied_at,
      array[id] as chain
    FROM governance.data_lineage
    WHERE tenant_id = p_tenant
      AND source_schema = p_source_schema
      AND source_table = p_source_table
      AND source_field = p_source_field

    UNION ALL

    SELECT
      lc.depth + 1,
      dl.target_schema, dl.target_table, dl.target_field,
      dl.transformation_type, dl.confidence_score, dl.applied_at,
      lc.chain || dl.id
    FROM lineage_chain lc
    JOIN governance.data_lineage dl ON (
      dl.tenant_id = p_tenant
      AND dl.source_schema = lc.target_schema
      AND dl.source_table = lc.target_table
      AND dl.source_field = lc.target_field
      AND NOT dl.id = ANY(lc.chain)
      AND lc.depth < p_max_depth
    )
  )
  SELECT depth, target_schema, target_table, target_field, transformation_type, confidence_score, applied_at
  FROM lineage_chain
  ORDER BY depth;
$$;

CREATE OR REPLACE FUNCTION governance.detect_circular_lineage(p_tenant UUID)
RETURNS TABLE (
  lineage_id UUID,
  source_schema TEXT,
  source_table TEXT,
  source_field TEXT,
  target_schema TEXT,
  target_table TEXT,
  target_field TEXT
) LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  WITH RECURSIVE lineage_check AS (
    SELECT id, source_schema, source_table, source_field, target_schema, target_table, target_field,
           array[id] as chain, 1 as depth
    FROM governance.data_lineage WHERE tenant_id = p_tenant

    UNION ALL

    SELECT dl.id, dl.source_schema, dl.source_table, dl.source_field,
           dl.target_schema, dl.target_table, dl.target_field,
           lc.chain || dl.id, lc.depth + 1
    FROM lineage_check lc
    JOIN governance.data_lineage dl ON (
      dl.tenant_id = p_tenant
      AND dl.source_schema = lc.target_schema
      AND dl.source_table = lc.target_table
      AND dl.source_field = lc.target_field
      AND dl.id != ALL(lc.chain)
      AND lc.depth < 20
    )
  )
  SELECT DISTINCT ON (lineage_id) id, source_schema, source_table, source_field,
         target_schema, target_table, target_field
  FROM lineage_check lc
  WHERE EXISTS (
    SELECT 1 FROM lineage_check lc2
    WHERE lc2.target_schema = lc.source_schema
      AND lc2.target_table = lc.source_table
      AND lc2.target_field = lc.source_field
      AND lc2.id = ANY(lc.chain)
  );
$$;

-- ========================================== TRIGGERS

CREATE OR REPLACE FUNCTION governance.detect_and_mark_circular()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  UPDATE governance.data_lineage
  SET is_circular = true
  WHERE id IN (
    SELECT lineage_id FROM governance.detect_circular_lineage(NEW.tenant_id)
  );
  RETURN NEW;
END;
$$;

CREATE TRIGGER data_lineage_check_circular
AFTER INSERT OR UPDATE ON governance.data_lineage
FOR EACH ROW
EXECUTE FUNCTION governance.detect_and_mark_circular();

-- ========================================== PERMISSIONS

GRANT SELECT, INSERT ON governance.data_lineage TO authenticated;
GRANT SELECT ON governance.data_lineage_audit TO authenticated;
GRANT SELECT ON governance.data_lineage_dependencies TO authenticated;
GRANT EXECUTE ON FUNCTION governance.create_data_lineage TO authenticated;
GRANT EXECUTE ON FUNCTION governance.get_data_lineage_upstream TO authenticated;
GRANT EXECUTE ON FUNCTION governance.get_data_lineage_downstream TO authenticated;
GRANT EXECUTE ON FUNCTION governance.detect_circular_lineage TO authenticated;

notify pgrst, 'reload schema';
