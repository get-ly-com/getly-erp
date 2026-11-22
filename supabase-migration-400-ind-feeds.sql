-- 400: Device and provider feeds for the fishing, aquaculture and jewellery packs.
--   One token per feed (vessel tracking, water sensors, bullion rates, purity tester). A device or provider
--   POSTs readings to /rest/v1/rpc/ind_feed_push (Content-Profile: commerce) with its token; only a hash
--   of the token is stored. Each feed's handler lives with its pack (migrations 401-403).
-- Additive only.

CREATE TABLE IF NOT EXISTS commerce.ind_feed_tokens (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  feed text NOT NULL CHECK (feed IN ('vms','water','bullion','purity')),
  label text,
  token_hash text NOT NULL UNIQUE,
  last_used_at timestamptz,
  pushes int NOT NULL DEFAULT 0,
  active boolean NOT NULL DEFAULT true,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ind_feed_tokens_tenant_idx ON commerce.ind_feed_tokens (tenant_id, feed);
ALTER TABLE commerce.ind_feed_tokens ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON commerce.ind_feed_tokens FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION commerce.ind_feed_hash(p_token text) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT encode(extensions.digest(coalesce(p_token, ''), 'sha256'), 'hex')
$$;

-- Lists a tenant's feeds (no tokens; they are shown once when made)
CREATE OR REPLACE FUNCTION commerce.ind_feed_list(p_tenant uuid, p_feed text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_reader(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'feed', feed, 'label', label, 'active', active,
      'last_used_at', last_used_at, 'pushes', pushes, 'created_at', created_at) ORDER BY created_at DESC)
    FROM commerce.ind_feed_tokens WHERE tenant_id = p_tenant AND (p_feed IS NULL OR feed = p_feed)), '[]');
END $$;

-- Makes a new token. The plain token is returned once and never stored.
CREATE OR REPLACE FUNCTION commerce.ind_feed_create(p_tenant uuid, p_feed text, p_label text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE tok text := 'gf_' || encode(extensions.gen_random_bytes(24), 'hex'); v uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_feed NOT IN ('vms','water','bullion','purity') THEN RAISE EXCEPTION 'Choose which feed this is for'; END IF;
  INSERT INTO commerce.ind_feed_tokens (tenant_id, feed, label, token_hash, created_by)
    VALUES (p_tenant, p_feed, nullif(left(btrim(p_label), 80), ''), commerce.ind_feed_hash(tok), auth.uid()) RETURNING id INTO v;
  RETURN jsonb_build_object('id', v, 'token', tok);
END $$;

CREATE OR REPLACE FUNCTION commerce.ind_feed_revoke(p_tenant uuid, p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE commerce.ind_feed_tokens SET active = false WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Feed not found'; END IF;
END $$;

-- Placeholder handlers; 401-403 replace them with the real ones.
CREATE OR REPLACE FUNCTION projects.fish_vms_take(p_tenant uuid, p_rows jsonb, p_source text) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$ BEGIN RAISE EXCEPTION 'Vessel tracking is not set up'; END $$;
CREATE OR REPLACE FUNCTION projects.aqua_water_take(p_tenant uuid, p_rows jsonb, p_source text) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$ BEGIN RAISE EXCEPTION 'Water readings are not set up'; END $$;
CREATE OR REPLACE FUNCTION commerce.jw_rates_take(p_tenant uuid, p_rows jsonb, p_source text) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$ BEGIN RAISE EXCEPTION 'Rate feed is not set up'; END $$;
CREATE OR REPLACE FUNCTION commerce.jw_purity_take(p_tenant uuid, p_rows jsonb, p_source text) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$ BEGIN RAISE EXCEPTION 'Purity tests are not set up'; END $$;

-- The webhook. p_rows is an array of readings (a single object is accepted too). Returns how many were taken.
CREATE OR REPLACE FUNCTION commerce.ind_feed_push(p_token text, p_rows jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t commerce.ind_feed_tokens; n int; rws jsonb;
BEGIN
  SELECT * INTO t FROM commerce.ind_feed_tokens WHERE token_hash = commerce.ind_feed_hash(p_token) AND active;
  IF t.id IS NULL THEN RAISE EXCEPTION 'Unknown or revoked feed token'; END IF;
  rws := CASE jsonb_typeof(p_rows) WHEN 'array' THEN p_rows WHEN 'object' THEN jsonb_build_array(p_rows) ELSE NULL END;
  IF rws IS NULL OR jsonb_array_length(rws) = 0 THEN RAISE EXCEPTION 'Send at least one reading'; END IF;
  IF jsonb_array_length(rws) > 5000 THEN RAISE EXCEPTION 'Send at most 5000 readings at a time'; END IF;
  n := CASE t.feed
    WHEN 'vms' THEN projects.fish_vms_take(t.tenant_id, rws, 'feed')
    WHEN 'water' THEN projects.aqua_water_take(t.tenant_id, rws, 'feed')
    WHEN 'bullion' THEN commerce.jw_rates_take(t.tenant_id, rws, 'feed')
    WHEN 'purity' THEN commerce.jw_purity_take(t.tenant_id, rws, 'feed') END;
  UPDATE commerce.ind_feed_tokens SET last_used_at = now(), pushes = pushes + 1 WHERE id = t.id;
  RETURN jsonb_build_object('taken', n);
END $$;

REVOKE ALL ON FUNCTION commerce.ind_feed_hash(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.ind_feed_list(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.ind_feed_create(uuid, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.ind_feed_revoke(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.ind_feed_list(uuid, text), commerce.ind_feed_create(uuid, text, text), commerce.ind_feed_revoke(uuid, uuid) TO authenticated;
REVOKE ALL ON FUNCTION projects.fish_vms_take(uuid, jsonb, text), projects.aqua_water_take(uuid, jsonb, text),
  commerce.jw_rates_take(uuid, jsonb, text), commerce.jw_purity_take(uuid, jsonb, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.ind_feed_push(text, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.ind_feed_push(text, jsonb) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
