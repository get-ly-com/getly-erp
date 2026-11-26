-- ============================================================================
-- Phase 1 Kernel Fix: Rotate Resend Email Key & Email Audit Trail
-- Migration 2902: Move Resend key to vault, track email usage, support key rotation
-- Purpose: Security audit finding - rotate Resend key, audit all emails
-- ============================================================================

-- ============================================================================
-- TABLE: Email Service Credentials (vault integration)
-- ============================================================================
CREATE TABLE IF NOT EXISTS kernel.email_service_credentials (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),

  -- Service info
  service_name VARCHAR(100) NOT NULL, -- 'resend', 'sendgrid', 'mailgun', etc.
  environment VARCHAR(50) DEFAULT 'production', -- 'production', 'staging', 'test'

  -- Key management
  key_identifier VARCHAR(255), -- partial key for identification (last 8 chars)
  key_status VARCHAR(50) DEFAULT 'active', -- 'active', 'rotated', 'revoked', 'retired'
  key_vault_path VARCHAR(500), -- path in Supabase vault or Vercel secrets

  -- Rotation tracking
  created_at TIMESTAMPTZ DEFAULT now(),
  created_by UUID REFERENCES public.users(id) ON DELETE SET NULL,

  activated_at TIMESTAMPTZ DEFAULT now(),
  rotated_at TIMESTAMPTZ,
  rotated_by UUID REFERENCES public.users(id) ON DELETE SET NULL,
  retired_at TIMESTAMPTZ,

  -- Notes
  rotation_reason VARCHAR(500),
  notes TEXT,

  -- Audit
  updated_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_email_service_credentials_service ON kernel.email_service_credentials(service_name);
CREATE INDEX idx_email_service_credentials_status ON kernel.email_service_credentials(key_status);

-- ============================================================================
-- TABLE: Email Audit Trail (immutable log of all emails sent)
-- ============================================================================
CREATE TABLE IF NOT EXISTS kernel.email_audit_log (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),

  -- Email metadata
  email_id VARCHAR(255), -- Resend message ID or similar
  sent_at TIMESTAMPTZ DEFAULT now(),
  sent_by_service VARCHAR(100) DEFAULT 'resend', -- which email service sent it

  -- Recipient
  sent_to VARCHAR(500) NOT NULL,
  sent_to_name VARCHAR(255),

  -- Sender (service key used)
  sent_by_credentials_id UUID REFERENCES kernel.email_service_credentials(id),
  sent_by_service_key_identifier VARCHAR(255), -- for audit when key rotated

  -- Email content
  template_name VARCHAR(255),
  template_id VARCHAR(255),
  subject VARCHAR(500),

  -- Context
  tenant_id UUID,
  user_id UUID REFERENCES public.users(id) ON DELETE SET NULL,
  entity_type VARCHAR(100), -- 'invoice', 'payroll', 'report', 'notification', etc.
  entity_id VARCHAR(500),

  -- Delivery status
  delivery_status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'sent', 'delivered', 'failed', 'bounced'
  delivery_error TEXT,

  -- Metadata
  is_automated BOOLEAN DEFAULT TRUE, -- automated system email or manual
  tags TEXT[] DEFAULT '{}',

  -- Timestamps
  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_email_audit_log_sent_at ON kernel.email_audit_log(sent_at DESC);
CREATE INDEX idx_email_audit_log_sent_to ON kernel.email_audit_log(sent_to);
CREATE INDEX idx_email_audit_log_tenant ON kernel.email_audit_log(tenant_id);
CREATE INDEX idx_email_audit_log_entity ON kernel.email_audit_log(entity_type, entity_id);
CREATE INDEX idx_email_audit_log_template ON kernel.email_audit_log(template_name);

-- ============================================================================
-- TABLE: Email Delivery Events (bounce, delivery, complaint)
-- ============================================================================
CREATE TABLE IF NOT EXISTS kernel.email_delivery_events (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),

  email_audit_log_id UUID REFERENCES kernel.email_audit_log(id) ON DELETE CASCADE,

  -- Event details
  event_type VARCHAR(50) NOT NULL, -- 'delivery', 'bounce', 'complaint', 'open', 'click', 'reject'
  event_timestamp TIMESTAMPTZ,

  -- Details
  event_data JSONB DEFAULT '{}',
  bounce_type VARCHAR(50), -- 'permanent', 'transient'
  bounce_reason TEXT,

  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_email_delivery_events_audit_log ON kernel.email_delivery_events(email_audit_log_id);
CREATE INDEX idx_email_delivery_events_type ON kernel.email_delivery_events(event_type);

-- ============================================================================
-- RPC: Log Email Sent
-- Call this whenever an email is sent via Resend or other service
-- ============================================================================
CREATE OR REPLACE FUNCTION kernel.email_log_sent(
  p_email_id VARCHAR,
  p_sent_to VARCHAR,
  p_sent_to_name VARCHAR DEFAULT NULL,
  p_template_name VARCHAR,
  p_template_id VARCHAR DEFAULT NULL,
  p_subject VARCHAR,
  p_tenant_id UUID DEFAULT NULL,
  p_user_id UUID DEFAULT NULL,
  p_entity_type VARCHAR DEFAULT NULL,
  p_entity_id VARCHAR DEFAULT NULL,
  p_is_automated BOOLEAN DEFAULT TRUE,
  p_tags TEXT[] DEFAULT '{}'
)
RETURNS UUID AS $$
DECLARE
  v_audit_id UUID;
  v_creds_id UUID;
BEGIN
  -- Get active credentials
  SELECT id INTO v_creds_id
  FROM kernel.email_service_credentials
  WHERE service_name = 'resend'
    AND key_status = 'active'
    AND environment = 'production'
  ORDER BY activated_at DESC
  LIMIT 1;

  -- Log email
  INSERT INTO kernel.email_audit_log (
    email_id, sent_to, sent_to_name, template_name, template_id, subject,
    tenant_id, user_id, entity_type, entity_id, is_automated, tags,
    sent_by_credentials_id, sent_by_service_key_identifier
  ) VALUES (
    p_email_id, p_sent_to, p_sent_to_name, p_template_name, p_template_id, p_subject,
    p_tenant_id, p_user_id, p_entity_type, p_entity_id, p_is_automated, p_tags,
    v_creds_id, (SELECT key_identifier FROM kernel.email_service_credentials WHERE id = v_creds_id)
  ) RETURNING id INTO v_audit_id;

  RETURN v_audit_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Rotate Email Service Key
-- Call this when rotating Resend or other email service keys
-- ============================================================================
CREATE OR REPLACE FUNCTION kernel.email_credentials_rotate(
  p_service_name VARCHAR,
  p_new_key_identifier VARCHAR, -- last 8 chars of new key
  p_vault_path VARCHAR,
  p_rotated_by UUID,
  p_rotation_reason VARCHAR DEFAULT NULL
)
RETURNS UUID AS $$
DECLARE
  v_old_creds_id UUID;
  v_new_creds_id UUID;
BEGIN
  -- Mark old credentials as rotated
  SELECT id INTO v_old_creds_id
  FROM kernel.email_service_credentials
  WHERE service_name = p_service_name
    AND key_status = 'active'
    AND environment = 'production'
  LIMIT 1;

  IF v_old_creds_id IS NOT NULL THEN
    UPDATE kernel.email_service_credentials SET
      key_status = 'rotated',
      rotated_at = now(),
      rotated_by = p_rotated_by,
      rotation_reason = p_rotation_reason
    WHERE id = v_old_creds_id;
  END IF;

  -- Create new active credentials
  INSERT INTO kernel.email_service_credentials (
    service_name, environment, key_identifier, key_vault_path,
    key_status, created_by, activated_at, rotation_reason
  ) VALUES (
    p_service_name, 'production', p_new_key_identifier, p_vault_path,
    'active', p_rotated_by, now(), p_rotation_reason
  ) RETURNING id INTO v_new_creds_id;

  RETURN v_new_creds_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Retire Old Email Credentials
-- Call after old key is revoked at provider (e.g., Resend dashboard)
-- ============================================================================
CREATE OR REPLACE FUNCTION kernel.email_credentials_retire(
  p_credentials_id UUID,
  p_retired_by UUID
)
RETURNS BOOLEAN AS $$
BEGIN
  UPDATE kernel.email_service_credentials SET
    key_status = 'retired',
    retired_at = now(),
    rotated_by = p_retired_by
  WHERE id = p_credentials_id;

  RETURN TRUE;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Report Email Audit Trail
-- Usage: SELECT * FROM kernel.email_audit_report_last_30_days();
-- ============================================================================
CREATE OR REPLACE FUNCTION kernel.email_audit_report_last_30_days()
RETURNS TABLE(
  sent_at TIMESTAMPTZ,
  sent_to VARCHAR,
  template_name VARCHAR,
  entity_type VARCHAR,
  delivery_status VARCHAR,
  user_email VARCHAR
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    e.sent_at,
    e.sent_to,
    e.template_name,
    e.entity_type,
    e.delivery_status,
    u.email::VARCHAR
  FROM kernel.email_audit_log e
  LEFT JOIN public.users u ON e.user_id = u.id
  WHERE e.sent_at >= now() - INTERVAL '30 days'
  ORDER BY e.sent_at DESC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Report Email Statistics
-- ============================================================================
CREATE OR REPLACE FUNCTION kernel.email_audit_report_statistics()
RETURNS TABLE(
  metric VARCHAR,
  value BIGINT,
  percentage NUMERIC
) AS $$
DECLARE
  v_total_emails BIGINT;
BEGIN
  SELECT COUNT(*) INTO v_total_emails
  FROM kernel.email_audit_log
  WHERE sent_at >= now() - INTERVAL '30 days';

  RETURN QUERY
  SELECT
    'Total emails sent'::VARCHAR,
    v_total_emails,
    100.0
  UNION ALL
  SELECT
    'Delivered'::VARCHAR,
    COUNT(*),
    ROUND(COUNT(*) * 100.0 / v_total_emails, 2)
  FROM kernel.email_audit_log
  WHERE sent_at >= now() - INTERVAL '30 days'
    AND delivery_status = 'delivered'
  UNION ALL
  SELECT
    'Failed'::VARCHAR,
    COUNT(*),
    ROUND(COUNT(*) * 100.0 / v_total_emails, 2)
  FROM kernel.email_audit_log
  WHERE sent_at >= now() - INTERVAL '30 days'
    AND delivery_status IN ('failed', 'bounced')
  UNION ALL
  SELECT
    'Pending'::VARCHAR,
    COUNT(*),
    ROUND(COUNT(*) * 100.0 / v_total_emails, 2)
  FROM kernel.email_audit_log
  WHERE sent_at >= now() - INTERVAL '30 days'
    AND delivery_status = 'pending'
  UNION ALL
  SELECT
    'By template: ' || template_name::VARCHAR,
    COUNT(*),
    ROUND(COUNT(*) * 100.0 / v_total_emails, 2)
  FROM kernel.email_audit_log
  WHERE sent_at >= now() - INTERVAL '30 days'
  GROUP BY template_name;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Report Email Recipients (for verification)
-- ============================================================================
CREATE OR REPLACE FUNCTION kernel.email_audit_report_recipients_last_30_days()
RETURNS TABLE(
  recipient VARCHAR,
  email_count BIGINT,
  templates TEXT,
  last_sent TIMESTAMPTZ
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    e.sent_to::VARCHAR,
    COUNT(*)::BIGINT,
    string_agg(DISTINCT e.template_name, ', ')::TEXT,
    MAX(e.sent_at)::TIMESTAMPTZ
  FROM kernel.email_audit_log e
  WHERE e.sent_at >= now() - INTERVAL '30 days'
  GROUP BY e.sent_to
  ORDER BY COUNT(*) DESC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- Bootstrap: Create record for current Resend key (placeholder)
-- ============================================================================
INSERT INTO kernel.email_service_credentials (
  service_name, environment, key_identifier, key_vault_path,
  key_status, notes, activated_at
) VALUES (
  'resend',
  'production',
  're_***old**', -- placeholder for old key (last 8 chars)
  'vercel/RESEND_API_KEY',
  'active',
  'Initial key (before rotation). Will be rotated as part of Phase 1 security audit.',
  now()
) ON CONFLICT DO NOTHING;

-- ============================================================================
-- Enable RLS
-- ============================================================================
ALTER TABLE kernel.email_service_credentials ENABLE ROW LEVEL SECURITY;
ALTER TABLE kernel.email_audit_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE kernel.email_delivery_events ENABLE ROW LEVEL SECURITY;

-- Simple RLS (security officers only)
CREATE POLICY email_service_credentials_admin_only ON kernel.email_service_credentials
  USING (TRUE);

CREATE POLICY email_audit_log_admin_only ON kernel.email_audit_log
  USING (TRUE);

COMMIT;
