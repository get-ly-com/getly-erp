-- 1654: Data Governance - Access policies, retention, deletion log
-- Who can read/write/delete, retention policies, export/deletion log

CREATE TABLE IF NOT EXISTS governance.data_governance_policies (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,

  -- Policy target
  policy_type TEXT NOT NULL CHECK (policy_type IN ('entity', 'table', 'schema', 'field')),
  entity_id UUID,  -- for entity-level policies
  schema_name TEXT,
  table_name TEXT,
  field_name TEXT,

  -- Owner & custodian
  owner_id UUID NOT NULL,
  owner_role TEXT,
  custodian_id UUID,
  custodian_role TEXT,

  -- Access policies
  read_policy TEXT NOT NULL CHECK (read_policy IN ('public', 'authenticated', 'owner', 'owner_company', 'specific_roles', 'restricted')),
  write_policy TEXT NOT NULL CHECK (write_policy IN ('owner', 'owner_company', 'specific_roles', 'restricted', 'immutable')),
  delete_policy TEXT NOT NULL CHECK (delete_policy IN ('owner', 'owner_company', 'specific_roles', 'restricted', 'never')),

  -- Specific roles (if policies are role-based)
  read_roles TEXT[] DEFAULT '{}',
  write_roles TEXT[] DEFAULT '{}',
  delete_roles TEXT[] DEFAULT '{}',

  -- Retention
  retention_days INT,  -- NULL = indefinite
  retention_rule TEXT CHECK (retention_rule IN ('archive', 'purge', 'anonymize')),

  -- Data classification
  classification TEXT NOT NULL DEFAULT 'internal' CHECK (classification IN ('public', 'internal', 'confidential', 'restricted')),
  pii_classification TEXT[] DEFAULT '{}',  -- name, email, phone, ssn, etc.

  -- Export & sharing
  is_exportable BOOLEAN NOT NULL DEFAULT false,
  export_formats TEXT[] DEFAULT '{}',  -- csv, json, xml, etc.
  require_export_approval BOOLEAN NOT NULL DEFAULT false,

  -- Audit logging
  enable_audit_logging BOOLEAN NOT NULL DEFAULT true,
  audit_events TEXT[] DEFAULT '{"read", "write", "delete", "export"}',

  -- Active flag
  is_active BOOLEAN NOT NULL DEFAULT true,

  -- Timestamps
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,

  UNIQUE (tenant_id, entity_id, policy_type)
);
CREATE INDEX IF NOT EXISTS data_governance_policies_tenant ON governance.data_governance_policies (tenant_id);
CREATE INDEX IF NOT EXISTS data_governance_policies_owner ON governance.data_governance_policies (owner_id);
CREATE INDEX IF NOT EXISTS data_governance_policies_active ON governance.data_governance_policies (is_active);

-- Deletion requests and audit trail
CREATE TABLE IF NOT EXISTS governance.data_deletion_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,

  -- What was deleted
  entity_type TEXT NOT NULL,
  entity_id UUID NOT NULL,
  schema_name TEXT,
  table_name TEXT,

  -- Why
  deletion_reason TEXT NOT NULL,
  deletion_requested_by UUID NOT NULL,
  deletion_requested_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  -- Approval chain
  deletion_approved_by UUID,
  deletion_approved_at TIMESTAMPTZ,
  approval_status TEXT NOT NULL DEFAULT 'pending' CHECK (approval_status IN ('pending', 'approved', 'rejected')),
  approval_reason TEXT,

  -- Execution
  deletion_executed_at TIMESTAMPTZ,
  deletion_records_count INT,
  deletion_method TEXT CHECK (deletion_method IN ('hard_delete', 'soft_delete', 'anonymize')),

  -- Data snapshot (before deletion)
  deleted_data JSONB,

  -- Audit
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  metadata JSONB NOT NULL DEFAULT '{}'::jsonb
);
CREATE INDEX IF NOT EXISTS data_deletion_log_tenant ON governance.data_deletion_log (tenant_id);
CREATE INDEX IF NOT EXISTS data_deletion_log_status ON governance.data_deletion_log (approval_status);
CREATE INDEX IF NOT EXISTS data_deletion_log_requested ON governance.data_deletion_log (deletion_requested_by);

-- Export requests and audit trail
CREATE TABLE IF NOT EXISTS governance.data_export_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,

  -- What's being exported
  entity_type TEXT NOT NULL,
  schema_name TEXT,
  table_name TEXT,
  filter_criteria JSONB,

  -- Export details
  export_format TEXT NOT NULL CHECK (export_format IN ('csv', 'json', 'xml', 'excel', 'pdf')),
  export_requested_by UUID NOT NULL,
  export_requested_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  -- Approval chain
  export_approved_by UUID,
  export_approved_at TIMESTAMPTZ,
  approval_status TEXT NOT NULL DEFAULT 'pending' CHECK (approval_status IN ('pending', 'approved', 'rejected')),
  approval_reason TEXT,

  -- Execution
  export_executed_at TIMESTAMPTZ,
  export_location TEXT,  -- S3 URI, etc.
  export_records_count INT,

  -- Access control
  shared_with_emails TEXT[],
  share_expires_at TIMESTAMPTZ,
  access_token TEXT,

  -- Audit
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  metadata JSONB NOT NULL DEFAULT '{}'::jsonb
);
CREATE INDEX IF NOT EXISTS data_export_log_tenant ON governance.data_export_log (tenant_id);
CREATE INDEX IF NOT EXISTS data_export_log_status ON governance.data_export_log (approval_status);
CREATE INDEX IF NOT EXISTS data_export_log_requestor ON governance.data_export_log (export_requested_by);

-- Data retention schedule
CREATE TABLE IF NOT EXISTS governance.data_retention_schedule (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,

  schema_name TEXT NOT NULL,
  table_name TEXT NOT NULL,

  retention_days INT NOT NULL,
  retention_rule TEXT NOT NULL CHECK (retention_rule IN ('archive', 'purge', 'anonymize')),

  -- Retention window
  created_before_date DATE,
  updated_before_date DATE,
  accessed_before_date DATE,

  -- Scheduled execution
  next_run_at TIMESTAMPTZ,
  last_run_at TIMESTAMPTZ,
  cron_expression TEXT,  -- for recurring tasks

  is_active BOOLEAN NOT NULL DEFAULT true,

  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS data_retention_schedule_tenant ON governance.data_retention_schedule (tenant_id);

-- ========================================== FUNCTIONS: Governance Management

CREATE OR REPLACE FUNCTION governance.create_governance_policy(
  p_tenant UUID,
  p_policy_type TEXT,
  p_owner_id UUID,
  p_read_policy TEXT DEFAULT 'owner',
  p_write_policy TEXT DEFAULT 'owner',
  p_delete_policy TEXT DEFAULT 'owner',
  p_classification TEXT DEFAULT 'internal',
  p_retention_days INT DEFAULT NULL,
  p_created_by UUID DEFAULT NULL
) RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id UUID;
BEGIN
  INSERT INTO governance.data_governance_policies (
    tenant_id, policy_type, owner_id, read_policy, write_policy, delete_policy,
    classification, retention_days, created_by
  ) VALUES (
    p_tenant, p_policy_type, p_owner_id, p_read_policy, p_write_policy, p_delete_policy,
    p_classification, p_retention_days, p_created_by
  ) RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION governance.request_data_deletion(
  p_tenant UUID,
  p_entity_type TEXT,
  p_entity_id UUID,
  p_deletion_reason TEXT,
  p_requested_by UUID DEFAULT NULL
) RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id UUID;
BEGIN
  INSERT INTO governance.data_deletion_log (
    tenant_id, entity_type, entity_id, deletion_reason, deletion_requested_by
  ) VALUES (
    p_tenant, p_entity_type, p_entity_id, p_deletion_reason, p_requested_by
  ) RETURNING id INTO v_id;

  PERFORM pg_notify(
    'deletion_requested',
    jsonb_build_object(
      'deletion_log_id', v_id,
      'entity_type', p_entity_type,
      'entity_id', p_entity_id,
      'tenant_id', p_tenant
    )::text
  );

  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION governance.approve_data_deletion(
  p_deletion_log_id UUID,
  p_approved_by UUID,
  p_approval_reason TEXT DEFAULT NULL
) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  UPDATE governance.data_deletion_log
  SET
    deletion_approved_by = p_approved_by,
    deletion_approved_at = now(),
    approval_status = 'approved'
  WHERE id = p_deletion_log_id;

  PERFORM pg_notify(
    'deletion_approved',
    jsonb_build_object(
      'deletion_log_id', p_deletion_log_id,
      'approved_by', p_approved_by,
      'timestamp', now()
    )::text
  );
END;
$$;

CREATE OR REPLACE FUNCTION governance.request_data_export(
  p_tenant UUID,
  p_schema_name TEXT,
  p_table_name TEXT,
  p_export_format TEXT,
  p_requested_by UUID,
  p_filter_criteria JSONB DEFAULT NULL
) RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id UUID;
BEGIN
  INSERT INTO governance.data_export_log (
    tenant_id, schema_name, table_name, export_format, export_requested_by, filter_criteria
  ) VALUES (
    p_tenant, p_schema_name, p_table_name, p_export_format, p_requested_by, p_filter_criteria
  ) RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION governance.can_delete_entity(
  p_tenant UUID,
  p_entity_id UUID
) RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_policy RECORD;
BEGIN
  SELECT * INTO v_policy
  FROM governance.data_governance_policies
  WHERE tenant_id = p_tenant
    AND entity_id = p_entity_id
    AND is_active = true;

  IF NOT FOUND THEN
    RETURN true;  -- No policy = allow
  END IF;

  IF v_policy.delete_policy = 'never' THEN
    RETURN false;
  END IF;

  RETURN true;
END;
$$;

-- ========================================== PERMISSIONS

GRANT SELECT, INSERT ON governance.data_governance_policies TO authenticated;
GRANT SELECT, INSERT ON governance.data_deletion_log TO authenticated;
GRANT SELECT, INSERT ON governance.data_export_log TO authenticated;
GRANT SELECT ON governance.data_retention_schedule TO authenticated;
GRANT EXECUTE ON FUNCTION governance.create_governance_policy TO authenticated;
GRANT EXECUTE ON FUNCTION governance.request_data_deletion TO authenticated;
GRANT EXECUTE ON FUNCTION governance.approve_data_deletion TO authenticated;
GRANT EXECUTE ON FUNCTION governance.request_data_export TO authenticated;
GRANT EXECUTE ON FUNCTION governance.can_delete_entity TO authenticated;

notify pgrst, 'reload schema';
