-- Run after supabase-migration-136. API / AI-agent access: the existing company API keys (gk_...) are the "agent"
-- identity, so this extends them instead of adding a second token system.
--
--   - Per-key resource limit: a key can be limited to some of contacts, invoices, items, deals, leads
--     (empty = all, as before). Enforced in api_list, api_get and api_create.
--   - Per-key expiry: an expired key is refused like a revoked one.
--   - Freeze: when an owner freezes the company's access (Access page), every API key stops working too.
--   - Access page "Agents" tab: list keys with scope, limits, last use and 7-day requests; change the resource limit and
--     expiry; revoke. Every change goes in the access log.
-- Creating keys stays on the Developer API page. A key still only works while the person who made it is an owner or admin.

ALTER TABLE integrations.api_keys ADD COLUMN IF NOT EXISTS resources text[];
ALTER TABLE integrations.api_keys ADD COLUMN IF NOT EXISTS expires_at timestamptz;

CREATE OR REPLACE FUNCTION integrations.key_resource_check(p_key text, p_resource text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_res text[];
BEGIN
  SELECT k.resources INTO v_res FROM integrations.api_keys k WHERE k.key_hash = encode(extensions.digest(p_key, 'sha256'), 'hex');
  IF v_res IS NOT NULL AND cardinality(v_res) > 0 AND (p_resource IS NULL OR NOT (p_resource = ANY (v_res))) THEN
    RAISE EXCEPTION 'This API key is not allowed to use %. It can use: %.', coalesce(p_resource, 'that'), array_to_string(v_res, ', ') USING ERRCODE = 'PT403';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION integrations.key_resource_check(text, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION integrations.key_tenant(p_key text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE found_key RECORD;
BEGIN
  IF p_key IS NULL OR p_key !~ '^gk_[0-9a-f]{48}$' THEN
    RAISE EXCEPTION 'Invalid API key' USING ERRCODE = 'PT401';
  END IF;
  UPDATE integrations.api_keys k SET
    last_used_at = now(),
    window_start = CASE WHEN k.window_start IS NULL OR k.window_start < now() - interval '1 minute' THEN now() ELSE k.window_start END,
    window_count = CASE WHEN k.window_start IS NULL OR k.window_start < now() - interval '1 minute' THEN 1 ELSE k.window_count + 1 END
  WHERE k.key_hash = encode(extensions.digest(p_key, 'sha256'), 'hex')
    AND k.revoked_at IS NULL
    AND (k.expires_at IS NULL OR k.expires_at > now())
    AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = k.tenant_id AND m.user_id = k.created_by AND m.role IN ('owner', 'admin'))
    AND EXISTS (SELECT 1 FROM public.tenants t WHERE t.id = k.tenant_id AND t.is_active IS NOT FALSE)
    AND NOT EXISTS (SELECT 1 FROM access.policy p WHERE p.tenant_id = k.tenant_id AND p.frozen)
  RETURNING k.tenant_id, k.window_count INTO found_key;
  IF found_key.tenant_id IS NULL THEN
    RAISE EXCEPTION 'Invalid API key' USING ERRCODE = 'PT401';
  END IF;
  IF found_key.window_count > (integrations.limits()->>'api_requests_per_minute')::int THEN
    RAISE EXCEPTION 'Too many requests. Wait a minute and try again.' USING ERRCODE = 'PT429';
  END IF;
  RETURN found_key.tenant_id;
END;
$$;

CREATE OR REPLACE FUNCTION integrations.api_get(p_key text, p_resource text, p_id uuid) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE company UUID := integrations.key_tenant(p_key); found JSON;
BEGIN
  PERFORM integrations.key_resource_check(p_key, p_resource);
  found := integrations.api_rows(company, p_resource, p_id, 1, 0);
  IF p_id IS NULL OR json_array_length(found) = 0 THEN
    RAISE EXCEPTION 'Not found' USING ERRCODE = 'PT404';
  END IF;
  RETURN found->0;
END;
$$;

CREATE OR REPLACE FUNCTION integrations.api_list(p_key text, p_resource text, p_limit integer DEFAULT 25, p_offset integer DEFAULT 0, p_query text DEFAULT NULL, p_newest boolean DEFAULT false) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  company UUID := integrations.key_tenant(p_key);
  page_size INT := least(greatest(coalesce(p_limit, 25), 1), (integrations.limits()->>'api_page_max')::int);
  start_at INT := least(greatest(coalesce(p_offset, 0), 0), 1000000);
  found JSON;
  more BOOLEAN;
BEGIN
  PERFORM integrations.key_resource_check(p_key, p_resource);
  found := integrations.api_rows(company, p_resource, NULL, page_size + 1, start_at, p_query, p_newest);
  more := json_array_length(found) > page_size;
  IF more THEN
    SELECT json_agg(e) INTO found FROM (SELECT e FROM json_array_elements(found) WITH ORDINALITY AS x(e, n) WHERE n <= page_size ORDER BY n) y;
  END IF;
  RETURN json_build_object('object', 'list', 'resource', p_resource, 'data', found,
    'limit', page_size, 'offset', start_at, 'has_more', more,
    'next_offset', CASE WHEN more THEN start_at + page_size END);
END;
$$;

CREATE OR REPLACE FUNCTION integrations.api_create(p_key text, p_resource text, p_data jsonb) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  company UUID := integrations.key_tenant(p_key);
  k integrations.api_keys;
  person JSONB;
  problem TEXT;
  used INT;
  cap INT := (integrations.limits()->>'api_writes_per_day')::int;
  made JSONB;
BEGIN
  PERFORM integrations.key_resource_check(p_key, p_resource);
  SELECT * INTO k FROM integrations.api_keys x WHERE x.key_hash = encode(extensions.digest(p_key, 'sha256'), 'hex');
  IF k.scope IS DISTINCT FROM 'write' THEN
    RAISE EXCEPTION 'This API key can only read. Make a key that can read and write.' USING ERRCODE = 'PT403';
  END IF;
  IF p_resource IS NULL OR p_resource NOT IN ('contacts', 'leads') THEN
    RAISE EXCEPTION 'You can add contacts and leads' USING ERRCODE = 'PT405';
  END IF;
  IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION 'Send the fields as a JSON object' USING ERRCODE = 'PT422';
  END IF;

  person := integrations.person_fields(p_data);
  problem := integrations.person_problem(person, p_resource = 'leads');
  IF problem IS NOT NULL THEN
    RAISE EXCEPTION '%', problem USING ERRCODE = 'PT422';
  END IF;

  UPDATE integrations.api_keys SET
    write_count = CASE WHEN write_day = current_date THEN write_count + 1 ELSE 1 END,
    write_day = current_date
    WHERE id = k.id;
  SELECT coalesce(sum(x.write_count), 0) INTO used FROM integrations.api_keys x WHERE x.tenant_id = company AND x.write_day = current_date;
  IF used > cap THEN
    RAISE EXCEPTION 'This company has added % records through the API today, the most allowed. Try again tomorrow (UTC).', cap
      USING ERRCODE = 'PT429';
  END IF;

  IF p_resource = 'leads' THEN
    made := integrations.add_lead(company, person, 'API', 'Sent again through the API');
  ELSE
    made := integrations.add_contact(company, person, 'API');
  END IF;
  RETURN json_build_object('created', (made->>'created')::boolean,
    'data', integrations.api_rows(company, p_resource, (made->>'id')::uuid, 1, 0)->0);
END;
$$;

-- ------------------------------------------------------------------ Access page: Agents tab
CREATE OR REPLACE FUNCTION public.access_api_keys(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.require_manager(p_tenant);
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'id', k.id, 'name', k.name, 'prefix', k.prefix, 'scope', k.scope, 'resources', coalesce(to_jsonb(k.resources), '[]'::jsonb),
      'expires_at', k.expires_at, 'last_used_at', k.last_used_at, 'revoked_at', k.revoked_at, 'created_at', k.created_at,
      'created_by', u.email,
      'creator_ok', EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = k.tenant_id AND m.user_id = k.created_by AND m.role IN ('owner', 'admin')),
      'requests_7d', (SELECT count(*) FROM integrations.api_requests r WHERE r.key_id = k.id AND r.at > now() - interval '7 days'))
      ORDER BY k.revoked_at NULLS FIRST, k.created_at DESC)
    FROM integrations.api_keys k LEFT JOIN auth.users u ON u.id = k.created_by WHERE k.tenant_id = p_tenant), '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION public.access_api_key_update(p_tenant uuid, p_key uuid, p_resources text[], p_expires timestamptz, p_revoke boolean DEFAULT false) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_name text;
BEGIN
  PERFORM access.require_manager(p_tenant);
  IF EXISTS (SELECT 1 FROM unnest(coalesce(p_resources, '{}')) r WHERE r NOT IN ('contacts', 'invoices', 'items', 'deals', 'leads')) THEN
    RAISE EXCEPTION 'Choose from contacts, invoices, items, deals and leads';
  END IF;
  IF p_revoke THEN
    UPDATE integrations.api_keys SET revoked_at = now() WHERE id = p_key AND tenant_id = p_tenant AND revoked_at IS NULL RETURNING name INTO v_name;
  ELSE
    UPDATE integrations.api_keys SET resources = CASE WHEN cardinality(coalesce(p_resources, '{}')) = 0 THEN NULL ELSE p_resources END, expires_at = p_expires
    WHERE id = p_key AND tenant_id = p_tenant AND revoked_at IS NULL RETURNING name INTO v_name;
  END IF;
  IF v_name IS NULL THEN RAISE EXCEPTION 'API key not found'; END IF;
  PERFORM access.log(p_tenant, CASE WHEN p_revoke THEN 'api_key_revoked' ELSE 'api_key_limited' END, NULL, NULL,
    jsonb_build_object('key', v_name, 'resources', p_resources, 'expires_at', p_expires));
END;
$$;

REVOKE ALL ON FUNCTION public.access_api_keys(uuid), public.access_api_key_update(uuid, uuid, text[], timestamptz, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.access_api_keys(uuid), public.access_api_key_update(uuid, uuid, text[], timestamptz, boolean) TO authenticated;
