-- 1574 Cookie consent + shop newsletter, done safely (replaces the never-applied 1546 and 1555 files).
-- Security review 2026-11-25 found in those drafts: anon read/write on visitors' IPs and emails, any caller
-- able to overwrite another visitor's consent by email or company id, a reference to a missing
-- auth.tenants table, no search_path, raw SQL errors returned to visitors, and an invalid cron statement.
-- Here: no direct table access at all (RLS on, no grants), consent is keyed by the browser session only,
-- newsletter sign-ups only for real active companies, and both functions answer in plain English.

CREATE TABLE IF NOT EXISTS marketing.cookie_consents (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  session_id TEXT NOT NULL UNIQUE CHECK (session_id ~ '^[A-Za-z0-9_\-:.]{8,255}$'),
  ga BOOLEAN NOT NULL DEFAULT false,
  gtm BOOLEAN NOT NULL DEFAULT false,
  meta BOOLEAN NOT NULL DEFAULT false,
  tiktok BOOLEAN NOT NULL DEFAULT false,
  ip_address TEXT CHECK (char_length(ip_address) <= 45),
  user_agent TEXT CHECK (char_length(user_agent) <= 500),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at TIMESTAMPTZ NOT NULL DEFAULT now() + interval '1 year'
);
CREATE INDEX IF NOT EXISTS cookie_consents_expires ON marketing.cookie_consents (expires_at);
ALTER TABLE marketing.cookie_consents ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON marketing.cookie_consents FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION marketing.set_cookie_consent(p_session_id TEXT, p_ga BOOLEAN, p_gtm BOOLEAN, p_meta BOOLEAN, p_tiktok BOOLEAN,
  p_ip_address TEXT DEFAULT NULL, p_user_agent TEXT DEFAULT NULL)
RETURNS TABLE (success BOOLEAN, consent_id UUID)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID;
BEGIN
  IF coalesce(p_session_id, '') !~ '^[A-Za-z0-9_\-:.]{8,255}$' THEN RETURN QUERY SELECT false, NULL::uuid; RETURN; END IF;
  INSERT INTO marketing.cookie_consents (session_id, ga, gtm, meta, tiktok, ip_address, user_agent)
    VALUES (p_session_id, coalesce(p_ga, false), coalesce(p_gtm, false), coalesce(p_meta, false), coalesce(p_tiktok, false),
      left(p_ip_address, 45), left(p_user_agent, 500))
    ON CONFLICT (session_id) DO UPDATE SET ga = excluded.ga, gtm = excluded.gtm, meta = excluded.meta, tiktok = excluded.tiktok,
      ip_address = excluded.ip_address, user_agent = excluded.user_agent, updated_at = now(), expires_at = now() + interval '1 year'
    RETURNING id INTO v_id;
  RETURN QUERY SELECT true, v_id;
END $$;

CREATE OR REPLACE FUNCTION marketing.delete_expired_consents()
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  WITH d AS (DELETE FROM marketing.cookie_consents WHERE expires_at < now() RETURNING 1) SELECT count(*) FROM d
$$;

CREATE TABLE IF NOT EXISTS marketing.newsletter_signups (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  email TEXT NOT NULL CHECK (char_length(email) <= 254 AND email ~ '^[^\s@]+@[^\s@]+\.[^\s@]+$'),
  name TEXT CHECK (char_length(name) <= 120),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  unsubscribed_at TIMESTAMPTZ,
  UNIQUE (tenant_id, email)
);
CREATE INDEX IF NOT EXISTS newsletter_signups_tenant ON marketing.newsletter_signups (tenant_id, created_at DESC);
ALTER TABLE marketing.newsletter_signups ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON marketing.newsletter_signups FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION marketing.newsletter_signup(p_tenant_id UUID, p_email TEXT, p_name TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_email TEXT := lower(btrim(coalesce(p_email, '')));
BEGIN
  IF v_email !~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' OR char_length(v_email) > 254 THEN RETURN jsonb_build_object('error', 'Enter a valid email address'); END IF;
  IF NOT EXISTS (SELECT 1 FROM public.tenants t WHERE t.id = p_tenant_id AND t.is_active IS NOT FALSE) THEN
    RETURN jsonb_build_object('error', 'This shop isn''t taking sign-ups');
  END IF;
  INSERT INTO marketing.newsletter_signups (tenant_id, email, name)
    VALUES (p_tenant_id, v_email, nullif(left(btrim(coalesce(p_name, '')), 120), ''))
    ON CONFLICT (tenant_id, email) DO UPDATE SET name = coalesce(excluded.name, marketing.newsletter_signups.name), unsubscribed_at = NULL;
  RETURN jsonb_build_object('success', true);
END $$;

-- Shop owners see their own list
CREATE OR REPLACE FUNCTION marketing.newsletter_list(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('email', s.email, 'name', s.name, 'created_at', s.created_at, 'unsubscribed_at', s.unsubscribed_at)
    ORDER BY s.created_at DESC) FROM marketing.newsletter_signups s WHERE s.tenant_id = p_tenant), '[]'::jsonb);
END $$;

REVOKE ALL ON FUNCTION marketing.set_cookie_consent(TEXT, BOOLEAN, BOOLEAN, BOOLEAN, BOOLEAN, TEXT, TEXT),
  marketing.newsletter_signup(UUID, TEXT, TEXT), marketing.delete_expired_consents(), marketing.newsletter_list(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION marketing.set_cookie_consent(TEXT, BOOLEAN, BOOLEAN, BOOLEAN, BOOLEAN, TEXT, TEXT),
  marketing.newsletter_signup(UUID, TEXT, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION marketing.newsletter_list(UUID) TO authenticated;

DO $$ BEGIN
  PERFORM cron.unschedule('delete-expired-cookie-consents') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'delete-expired-cookie-consents');
  PERFORM cron.schedule('delete-expired-cookie-consents', '0 0 * * *', 'SELECT marketing.delete_expired_consents()');
END $$;
