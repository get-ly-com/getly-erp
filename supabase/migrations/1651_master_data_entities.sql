-- 1651: Master Data Management - Unified master data entities
-- Shared data across modules: customers, vendors, items, GL accounts, etc.
-- Tracks version history, lineage, quality scores, and governance flags

-- ========================================== SCHEMA: governance
CREATE SCHEMA IF NOT EXISTS governance;

-- ========================================== TABLES: Master Data
CREATE TABLE IF NOT EXISTS governance.master_data_entities (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  entity_type TEXT NOT NULL CHECK (entity_type IN ('customer', 'vendor', 'item', 'gl_account', 'employee', 'location', 'warehouse')),

  -- Core identity
  external_id TEXT,  -- ID from source system
  code TEXT NOT NULL,
  name TEXT NOT NULL,

  -- Version control
  version_number INT NOT NULL DEFAULT 1,
  is_latest BOOLEAN NOT NULL DEFAULT true,
  previous_id UUID,

  -- Source tracking
  original_source TEXT NOT NULL CHECK (original_source IN ('real_business', 'imported_legacy', 'demo', 'ai_estimate')),
  source_system TEXT,
  imported_at TIMESTAMPTZ,

  -- Data quality
  quality_score NUMERIC(5, 2),  -- 0-100
  completeness_pct NUMERIC(5, 2),
  accuracy_pct NUMERIC(5, 2),
  consistency_pct NUMERIC(5, 2),
  timeliness_pct NUMERIC(5, 2),
  last_quality_check TIMESTAMPTZ,

  -- Audit
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,

  UNIQUE (tenant_id, entity_type, code)
);
CREATE INDEX IF NOT EXISTS master_data_entities_tenant_type ON governance.master_data_entities (tenant_id, entity_type);
CREATE INDEX IF NOT EXISTS master_data_entities_latest ON governance.master_data_entities (tenant_id, is_latest);
CREATE INDEX IF NOT EXISTS master_data_entities_source ON governance.master_data_entities (tenant_id, original_source);

-- Master data attributes (key-value pairs per entity type)
CREATE TABLE IF NOT EXISTS governance.master_data_attributes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  entity_id UUID NOT NULL REFERENCES governance.master_data_entities (id) ON DELETE CASCADE,
  attribute_name TEXT NOT NULL,
  attribute_value TEXT,
  data_type TEXT NOT NULL DEFAULT 'text' CHECK (data_type IN ('text', 'number', 'date', 'boolean', 'json')),
  is_null BOOLEAN NOT NULL DEFAULT false,

  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  UNIQUE (entity_id, attribute_name)
);
CREATE INDEX IF NOT EXISTS master_data_attributes_entity ON governance.master_data_attributes (entity_id);

-- Version history of master data changes
CREATE TABLE IF NOT EXISTS governance.master_data_versions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  entity_id UUID NOT NULL REFERENCES governance.master_data_entities (id) ON DELETE CASCADE,
  version_number INT NOT NULL,

  code TEXT NOT NULL,
  name TEXT NOT NULL,

  -- What changed
  changed_by UUID,
  changed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  change_reason TEXT,

  -- Before/after for audit
  before_values JSONB,
  after_values JSONB,

  UNIQUE (entity_id, version_number)
);
CREATE INDEX IF NOT EXISTS master_data_versions_entity ON governance.master_data_versions (entity_id);

-- Custom fields per entity type (entity_type + field_name = field definition)
CREATE TABLE IF NOT EXISTS governance.master_data_fields (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  entity_type TEXT NOT NULL,
  field_name TEXT NOT NULL,
  field_label TEXT NOT NULL,
  data_type TEXT NOT NULL DEFAULT 'text' CHECK (data_type IN ('text', 'number', 'date', 'boolean', 'json', 'select', 'multiselect')),
  is_required BOOLEAN NOT NULL DEFAULT false,
  is_unique BOOLEAN NOT NULL DEFAULT false,
  sort_order INT,
  select_options JSONB,  -- for select/multiselect types

  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  UNIQUE (tenant_id, entity_type, field_name)
);
CREATE INDEX IF NOT EXISTS master_data_fields_tenant_type ON governance.master_data_fields (tenant_id, entity_type);

-- ========================================== FUNCTIONS: Version Management

CREATE OR REPLACE FUNCTION governance.create_master_data_entity(
  p_tenant UUID,
  p_entity_type TEXT,
  p_code TEXT,
  p_name TEXT,
  p_original_source TEXT,
  p_source_system TEXT DEFAULT NULL,
  p_created_by UUID DEFAULT NULL,
  p_metadata JSONB DEFAULT '{}'::jsonb
) RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id UUID;
BEGIN
  INSERT INTO governance.master_data_entities (
    tenant_id, entity_type, code, name, original_source, source_system,
    created_by, metadata
  ) VALUES (
    p_tenant, p_entity_type, p_code, p_name, p_original_source, p_source_system,
    p_created_by, p_metadata
  ) RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION governance.update_master_data_entity(
  p_entity_id UUID,
  p_code TEXT DEFAULT NULL,
  p_name TEXT DEFAULT NULL,
  p_updated_by UUID DEFAULT NULL,
  p_change_reason TEXT DEFAULT NULL
) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_entity RECORD;
  v_new_version INT;
BEGIN
  SELECT * INTO v_entity FROM governance.master_data_entities WHERE id = p_entity_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Entity not found';
  END IF;

  -- Mark current as not latest
  UPDATE governance.master_data_entities SET is_latest = false WHERE id = p_entity_id;

  -- Create new version
  v_new_version := v_entity.version_number + 1;
  INSERT INTO governance.master_data_versions (
    tenant_id, entity_id, version_number, code, name, changed_by, change_reason,
    before_values, after_values
  ) VALUES (
    v_entity.tenant_id, p_entity_id, v_new_version,
    COALESCE(p_code, v_entity.code), COALESCE(p_name, v_entity.name),
    p_updated_by, p_change_reason,
    jsonb_build_object('code', v_entity.code, 'name', v_entity.name),
    jsonb_build_object('code', COALESCE(p_code, v_entity.code), 'name', COALESCE(p_name, v_entity.name))
  );

  -- Insert new latest version
  INSERT INTO governance.master_data_entities (
    tenant_id, entity_type, code, name, original_source, source_system,
    version_number, is_latest, previous_id, created_by, metadata
  ) VALUES (
    v_entity.tenant_id, v_entity.entity_type,
    COALESCE(p_code, v_entity.code), COALESCE(p_name, v_entity.name),
    v_entity.original_source, v_entity.source_system,
    v_new_version, true, p_entity_id,
    p_updated_by, v_entity.metadata
  );
END;
$$;

CREATE OR REPLACE FUNCTION governance.get_master_data_history(p_entity_id UUID)
RETURNS TABLE (
  version INT,
  code TEXT,
  name TEXT,
  changed_by UUID,
  changed_at TIMESTAMPTZ,
  change_reason TEXT
) LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  SELECT version_number, code, name, changed_by, changed_at, change_reason
  FROM governance.master_data_versions
  WHERE entity_id = p_entity_id
  ORDER BY version_number DESC;
$$;

-- ========================================== TRIGGERS & NOTIFICATIONS

CREATE OR REPLACE FUNCTION governance.notify_master_data_change()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM pg_notify(
    'master_data_changed',
    jsonb_build_object(
      'entity_id', NEW.id,
      'entity_type', NEW.entity_type,
      'tenant_id', NEW.tenant_id,
      'action', TG_OP,
      'timestamp', now()
    )::text
  );
  RETURN NEW;
END;
$$;

CREATE TRIGGER master_data_entities_notify
AFTER INSERT OR UPDATE ON governance.master_data_entities
FOR EACH ROW
EXECUTE FUNCTION governance.notify_master_data_change();

-- ========================================== PERMISSIONS

GRANT SELECT, INSERT, UPDATE ON governance.master_data_entities TO authenticated;
GRANT SELECT ON governance.master_data_versions TO authenticated;
GRANT EXECUTE ON FUNCTION governance.create_master_data_entity TO authenticated;
GRANT EXECUTE ON FUNCTION governance.update_master_data_entity TO authenticated;
GRANT EXECUTE ON FUNCTION governance.get_master_data_history TO authenticated;

notify pgrst, 'reload schema';
