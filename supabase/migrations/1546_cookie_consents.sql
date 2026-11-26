-- SUPERSEDED: do not apply. Replaced by supabase-migration-1574-cookie-consent-newsletter-safe.sql (security review 2026-11-25).
-- Migration 1546: Cookie Consent Management
-- Tracks user consent for analytics and marketing pixels (GA4, GTM, Meta, TikTok)
-- Author: Claude Haiku 4.5
-- Date: 2026-11-25

-- ============================================================================
-- CREATE COOKIE CONSENTS TABLE IN MARKETING SCHEMA
-- ============================================================================

CREATE TABLE IF NOT EXISTS marketing.cookie_consents (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID REFERENCES tenants(id) ON DELETE CASCADE,
  session_id VARCHAR(255),
  email VARCHAR(255),

  -- Consent flags
  ga BOOLEAN DEFAULT FALSE,
  gtm BOOLEAN DEFAULT FALSE,
  meta BOOLEAN DEFAULT FALSE,
  tiktok BOOLEAN DEFAULT FALSE,

  -- Timestamps
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  expires_at TIMESTAMP,

  -- Metadata
  ip_address VARCHAR(45),
  user_agent TEXT,

  CONSTRAINT check_at_least_one_identifier CHECK (tenant_id IS NOT NULL OR session_id IS NOT NULL OR email IS NOT NULL)
);

-- Index for quick lookups
CREATE INDEX IF NOT EXISTS idx_cookie_consents_tenant_id ON marketing.cookie_consents(tenant_id);
CREATE INDEX IF NOT EXISTS idx_cookie_consents_session_id ON marketing.cookie_consents(session_id);
CREATE INDEX IF NOT EXISTS idx_cookie_consents_email ON marketing.cookie_consents(email);
CREATE INDEX IF NOT EXISTS idx_cookie_consents_expires_at ON marketing.cookie_consents(expires_at);

-- ============================================================================
-- GRANT PERMISSIONS
-- ============================================================================

-- No direct table access: visitors' IPs and emails are personal data. Reads and writes go only through
-- the SECURITY DEFINER functions below (security review 2026-11-25).
ALTER TABLE marketing.cookie_consents ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON marketing.cookie_consents FROM anon, authenticated;

-- ============================================================================
-- RPC: SET_COOKIE_CONSENT
-- ============================================================================

CREATE OR REPLACE FUNCTION marketing.set_cookie_consent(
  p_tenant_id UUID DEFAULT NULL,
  p_session_id VARCHAR(255) DEFAULT NULL,
  p_email VARCHAR(255) DEFAULT NULL,
  p_ga BOOLEAN DEFAULT FALSE,
  p_gtm BOOLEAN DEFAULT FALSE,
  p_meta BOOLEAN DEFAULT FALSE,
  p_tiktok BOOLEAN DEFAULT FALSE,
  p_ip_address VARCHAR(45) DEFAULT NULL,
  p_user_agent TEXT DEFAULT NULL
)
RETURNS TABLE (
  success BOOLEAN,
  consent_id UUID,
  message TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_consent_id UUID;
  v_expires_at TIMESTAMP;
BEGIN
  -- Calculate expiration (1 year from now)
  v_expires_at := NOW() + INTERVAL '1 year';

  -- Validate that at least one identifier is provided
  IF p_tenant_id IS NULL AND p_session_id IS NULL AND p_email IS NULL THEN
    RETURN QUERY SELECT false, NULL::UUID, 'At least one identifier required: tenant_id, session_id, or email'::TEXT;
    RETURN;
  END IF;

  -- Try to update existing record for this session/email
  UPDATE marketing.cookie_consents
  SET
    ga = p_ga,
    gtm = p_gtm,
    meta = p_meta,
    tiktok = p_tiktok,
    updated_at = NOW(),
    expires_at = v_expires_at,
    ip_address = COALESCE(p_ip_address, ip_address),
    user_agent = COALESCE(p_user_agent, user_agent)
  WHERE
    (p_session_id IS NOT NULL AND session_id = p_session_id)
    OR (p_email IS NOT NULL AND email = p_email)
    OR (p_tenant_id IS NOT NULL AND tenant_id = p_tenant_id)
  RETURNING id INTO v_consent_id;

  -- If no existing record, insert new one
  IF v_consent_id IS NULL THEN
    INSERT INTO marketing.cookie_consents (
      tenant_id, session_id, email, ga, gtm, meta, tiktok,
      expires_at, ip_address, user_agent
    )
    VALUES (
      p_tenant_id, p_session_id, p_email, p_ga, p_gtm, p_meta, p_tiktok,
      v_expires_at, p_ip_address, p_user_agent
    )
    RETURNING id INTO v_consent_id;
  END IF;

  RETURN QUERY SELECT true, v_consent_id, 'Consent recorded successfully'::TEXT;
END;
$$;

-- ============================================================================
-- RPC: GET_COOKIE_CONSENT
-- ============================================================================

CREATE OR REPLACE FUNCTION marketing.get_cookie_consent(
  p_tenant_id UUID DEFAULT NULL,
  p_session_id VARCHAR(255) DEFAULT NULL,
  p_email VARCHAR(255) DEFAULT NULL
)
RETURNS TABLE (
  id UUID,
  ga BOOLEAN,
  gtm BOOLEAN,
  meta BOOLEAN,
  tiktok BOOLEAN,
  created_at TIMESTAMP,
  expires_at TIMESTAMP,
  is_expired BOOLEAN
)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  RETURN QUERY
  SELECT
    cc.id,
    cc.ga,
    cc.gtm,
    cc.meta,
    cc.tiktok,
    cc.created_at,
    cc.expires_at,
    (cc.expires_at IS NOT NULL AND cc.expires_at < NOW())::BOOLEAN
  FROM marketing.cookie_consents cc
  WHERE
    (p_session_id IS NOT NULL AND cc.session_id = p_session_id)
    OR (p_email IS NOT NULL AND cc.email = p_email)
    OR (p_tenant_id IS NOT NULL AND cc.tenant_id = p_tenant_id)
  ORDER BY cc.updated_at DESC
  LIMIT 1;
END;
$$;

-- ============================================================================
-- RPC: DELETE_EXPIRED_CONSENTS
-- ============================================================================

CREATE OR REPLACE FUNCTION marketing.delete_expired_consents()
RETURNS TABLE (
  deleted_count BIGINT
)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_count BIGINT;
BEGIN
  DELETE FROM marketing.cookie_consents
  WHERE expires_at IS NOT NULL AND expires_at < NOW();

  GET DIAGNOSTICS v_count = ROW_COUNT;

  RETURN QUERY SELECT v_count;
END;
$$;

-- ============================================================================
-- SCHEDULER: Clean up expired consents every day at 00:00 UTC
-- ============================================================================

SELECT cron.schedule(
  'delete-expired-cookie-consents',
  '0 0 * * *',
  'SELECT marketing.delete_expired_consents();'
) ON CONFLICT (jobname) DO UPDATE SET schedule = '0 0 * * *';
