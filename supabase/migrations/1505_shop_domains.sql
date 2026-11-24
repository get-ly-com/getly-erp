-- 1505: Shop web addresses
--  * Every online shop is at get-ly.com/store/<name> (and app.get-ly.com/shop/<name>, as before).
--  * A company can point its own domain (shop.example.com or example.com) at its shop with a CNAME or A record.
--    commerce.shop_domains keeps one domain per shop; the app's proxy maps an incoming host to the shop.

CREATE TABLE IF NOT EXISTS commerce.shop_domains (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  domain text NOT NULL UNIQUE,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'live', 'problem')),
  detail text,
  checked_at timestamptz,
  live_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE commerce.shop_domains ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON commerce.shop_domains FROM PUBLIC, anon, authenticated;

-- What the Payments-style Domain card shows
CREATE OR REPLACE FUNCTION commerce.get_shop_domain(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s commerce.settings; d commerce.shop_domains;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  SELECT * INTO s FROM commerce.settings WHERE tenant_id = p_tenant;
  SELECT * INTO d FROM commerce.shop_domains WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object('slug', s.slug, 'enabled', coalesce(s.enabled, false),
    'domain', d.domain, 'status', d.status, 'detail', d.detail, 'checked_at', d.checked_at, 'live_at', d.live_at);
END $$;

CREATE OR REPLACE FUNCTION commerce.save_shop_domain(p_tenant uuid, p_domain text)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role text; v_domain text := lower(btrim(coalesce(p_domain, '')));
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only owners and admins can change the shop domain');
  IF NOT EXISTS (SELECT 1 FROM commerce.settings WHERE tenant_id = p_tenant AND slug IS NOT NULL) THEN
    RAISE EXCEPTION 'Save your shop name and web address first';
  END IF;
  v_domain := regexp_replace(regexp_replace(v_domain, '^https?://', ''), '/.*$', '');
  IF v_domain = '' THEN
    DELETE FROM commerce.shop_domains WHERE tenant_id = p_tenant;
    RETURN commerce.get_shop_domain(p_tenant);
  END IF;
  IF v_domain !~ '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$' OR char_length(v_domain) > 253 THEN
    RAISE EXCEPTION 'Enter a domain like shop.yourbrand.com';
  END IF;
  IF v_domain ~ '(^|\.)(get-ly\.com|vercel\.app|vercel\.com|supabase\.co|localhost)$' THEN
    RAISE EXCEPTION 'Use a domain your business owns';
  END IF;
  IF EXISTS (SELECT 1 FROM commerce.shop_domains WHERE domain = v_domain AND tenant_id <> p_tenant) THEN
    RAISE EXCEPTION 'Another shop already uses that domain';
  END IF;
  INSERT INTO commerce.shop_domains (tenant_id, domain, status, detail, updated_at)
    VALUES (p_tenant, v_domain, 'pending', NULL, now())
    ON CONFLICT (tenant_id) DO UPDATE SET domain = EXCLUDED.domain,
      status = CASE WHEN commerce.shop_domains.domain = EXCLUDED.domain THEN commerce.shop_domains.status ELSE 'pending' END,
      detail = CASE WHEN commerce.shop_domains.domain = EXCLUDED.domain THEN commerce.shop_domains.detail END,
      live_at = CASE WHEN commerce.shop_domains.domain = EXCLUDED.domain THEN commerce.shop_domains.live_at END,
      updated_at = now();
  RETURN commerce.get_shop_domain(p_tenant);
END $$;

-- The DNS check result (from the app's /api/shop/domain route). Owners and admins only.
CREATE OR REPLACE FUNCTION commerce.set_shop_domain_check(p_tenant uuid, p_status text, p_detail text)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role text;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only owners and admins can change the shop domain');
  IF p_status NOT IN ('pending', 'live', 'problem') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  UPDATE commerce.shop_domains SET status = p_status, detail = left(p_detail, 300), checked_at = now(),
    live_at = CASE WHEN p_status = 'live' THEN coalesce(live_at, now()) ELSE NULL END, updated_at = now()
  WHERE tenant_id = p_tenant;
  RETURN commerce.get_shop_domain(p_tenant);
END $$;

-- Public: which shop does this host serve? Only open shops, only the slug.
CREATE OR REPLACE FUNCTION commerce.shop_by_domain(p_host text)
  RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT s.slug FROM commerce.shop_domains d JOIN commerce.settings s ON s.tenant_id = d.tenant_id
  WHERE d.domain IN (lower(btrim(p_host)), regexp_replace(lower(btrim(p_host)), '^www\.', '')) AND s.enabled
  LIMIT 1;
$$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY array['commerce.get_shop_domain(uuid)', 'commerce.save_shop_domain(uuid,text)', 'commerce.set_shop_domain_check(uuid,text,text)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION commerce.shop_by_domain(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_by_domain(text) TO anon, authenticated;
