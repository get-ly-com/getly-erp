-- SUPERSEDED: do not apply. Replaced by supabase-migration-1574-cookie-consent-newsletter-safe.sql (security review 2026-11-25).
-- Newsletter signup table for shop homepage sections (migration 1555)

-- Table to store newsletter signups per shop/tenant
CREATE TABLE marketing.newsletter_signups (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  email TEXT NOT NULL,
  name TEXT,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  unsubscribed_at TIMESTAMP WITH TIME ZONE,

  UNIQUE(tenant_id, email),
  CHECK (email ~ '^[^\s@]+@[^\s@]+\.[^\s@]+$')
);

CREATE INDEX idx_newsletter_signups_tenant ON marketing.newsletter_signups(tenant_id);
CREATE INDEX idx_newsletter_signups_created ON marketing.newsletter_signups(created_at DESC);
CREATE INDEX idx_newsletter_signups_unsubscribed ON marketing.newsletter_signups(unsubscribed_at) WHERE unsubscribed_at IS NULL;

-- RPC to handle newsletter signups: stores email, deduplicates, sends welcome email
CREATE OR REPLACE FUNCTION marketing.newsletter_signup(
  p_tenant_id UUID,
  p_email TEXT,
  p_name TEXT DEFAULT NULL
)
RETURNS JSON AS $$
DECLARE
  v_result JSON;
  v_is_new BOOLEAN;
BEGIN
  -- Validate email
  IF p_email !~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' THEN
    RETURN JSON_BUILD_OBJECT('error', 'Invalid email address');
  END IF;

  -- Insert or update (upsert by tenant + email)
  INSERT INTO marketing.newsletter_signups (tenant_id, email, name, unsubscribed_at)
  VALUES (p_tenant_id, LOWER(p_email), p_name, NULL)
  ON CONFLICT (tenant_id, email) DO UPDATE
  SET
    name = COALESCE(EXCLUDED.name, marketing.newsletter_signups.name),
    unsubscribed_at = NULL,
    created_at = CASE
      WHEN marketing.newsletter_signups.unsubscribed_at IS NOT NULL THEN NOW()
      ELSE marketing.newsletter_signups.created_at
    END
  RETURNING (xmax = 0) INTO v_is_new;

  -- Queue welcome email via pg_net if first signup (optional, can be async)
  -- This would call a webhook or trigger to send via Resend
  -- For now, we just return success

  RETURN JSON_BUILD_OBJECT(
    'success', TRUE,
    'message', CASE WHEN v_is_new THEN 'Welcome to our list!' ELSE 'Email updated' END,
    'email', LOWER(p_email)
  );
EXCEPTION WHEN OTHERS THEN
  RETURN JSON_BUILD_OBJECT('error', SQLERRM);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Grant to authenticated users (shop owners via tenant)
GRANT EXECUTE ON FUNCTION marketing.newsletter_signup(UUID, TEXT, TEXT) TO authenticated;

-- Allow public access via API (shops collect from shoppers)
GRANT EXECUTE ON FUNCTION marketing.newsletter_signup(UUID, TEXT, TEXT) TO anon;
