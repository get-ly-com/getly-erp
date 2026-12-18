-- 8615 Short links and QR codes with tracking (flyers, shop windows, receipts, social bios).
--  A marketer makes a short link: where it goes (http/https only), an optional campaign tag (utm_campaign),
--  an optional end date and an optional fallback address used when the link is paused or ended.
--  The public address is https://app.erpjoy.com/go/<code>; the QR code points at the same address with ?q=1.
--  Each visit keeps: time, device type (mobile/tablet/desktop/bot), country (2 letters, from the host's header),
--  the referring site's host name only, whether it came from the QR, and a daily visitor hash made by the server
--  from address + browser with a secret salt that changes every day. No IP address is ever stored.
--  marketing.clicks is not reused: every row there belongs to one email send (send_id NOT NULL).
-- Writes need a manager (accounting.require_manager, same as 6960). Reads need a member (marketing.is_member).
-- The public lookup is public.short_link_hit, reached only through the /go page with the server key (like 8452).
-- Rules only, no AI. Additive only.
-- Undo: drop function public.short_link_hit(text, text, jsonb), marketing.short_links_overview(uuid, int),
--       marketing.short_link_save(uuid, jsonb), marketing.short_link_pause(uuid, uuid, boolean),
--       marketing.g8615_clean_url(text, text), marketing.g8615_new_code(), marketing.g8615_target(text, text, boolean);
--       drop table marketing.short_link_scans, marketing.short_links.

CREATE TABLE IF NOT EXISTS marketing.short_links (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id    UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code         TEXT NOT NULL UNIQUE CHECK (code ~ '^[0-9A-Za-z]{7}$'),
  name         TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  url          TEXT NOT NULL CHECK (url ~* '^https?://[^[:space:]]+$' AND length(url) <= 2000),
  fallback_url TEXT CHECK (fallback_url IS NULL OR (fallback_url ~* '^https?://[^[:space:]]+$' AND length(fallback_url) <= 2000)),
  utm_campaign TEXT CHECK (utm_campaign IS NULL OR length(utm_campaign) <= 100),
  expires_at   TIMESTAMPTZ,
  paused       BOOLEAN NOT NULL DEFAULT false,
  created_by   UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_short_links_tenant ON marketing.short_links (tenant_id, created_at DESC);
ALTER TABLE marketing.short_links ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS marketing.short_link_scans (
  id        BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  link_id   UUID NOT NULL REFERENCES marketing.short_links(id) ON DELETE CASCADE,
  at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  device    TEXT NOT NULL DEFAULT 'other' CHECK (device IN ('mobile', 'tablet', 'desktop', 'bot', 'other')),
  country   TEXT CHECK (country IS NULL OR country ~ '^[A-Z]{2}$'),
  referrer  TEXT CHECK (referrer IS NULL OR length(referrer) <= 253),
  via_qr    BOOLEAN NOT NULL DEFAULT false,
  visitor   TEXT CHECK (visitor IS NULL OR visitor ~ '^[0-9a-f]{16}$')
);
CREATE INDEX IF NOT EXISTS idx_short_link_scans_link ON marketing.short_link_scans (link_id, at DESC);
CREATE INDEX IF NOT EXISTS idx_short_link_scans_tenant ON marketing.short_link_scans (tenant_id, at DESC);
ALTER TABLE marketing.short_link_scans ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS tenant_rows ON marketing.short_links;
CREATE POLICY tenant_rows ON marketing.short_links FOR SELECT TO authenticated USING (marketing.is_member(tenant_id));
DROP POLICY IF EXISTS tenant_rows ON marketing.short_link_scans;
CREATE POLICY tenant_rows ON marketing.short_link_scans FOR SELECT TO authenticated USING (marketing.is_member(tenant_id));
REVOKE ALL ON marketing.short_links, marketing.short_link_scans FROM anon;
REVOKE INSERT, UPDATE, DELETE ON marketing.short_links, marketing.short_link_scans FROM authenticated;

-- An http/https address or an error. Refuses javascript:, data:, file: and anything with spaces or control characters.
CREATE OR REPLACE FUNCTION marketing.g8615_clean_url(p_url TEXT, p_label TEXT)
RETURNS TEXT
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE v TEXT := btrim(coalesce(p_url, ''));
BEGIN
  IF v = '' THEN RETURN NULL; END IF;
  IF length(v) > 2000 THEN RAISE EXCEPTION '% is too long (2000 characters at most)', p_label; END IF;
  IF v ~ '[[:space:][:cntrl:]]' THEN RAISE EXCEPTION '% can''t contain spaces', p_label; END IF;
  IF v !~* '^https?://[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]{1,5})?([/?#].*)?$' THEN
    RAISE EXCEPTION '% must be a web address starting with https:// or http://', p_label;
  END IF;
  RETURN v;
END;
$$;

-- 7 random characters from 0-9 A-Z a-z (62^7, about 3.5 trillion), unused so far.
CREATE OR REPLACE FUNCTION marketing.g8615_new_code()
RETURNS TEXT
LANGUAGE plpgsql VOLATILE SET search_path = ''
AS $$
DECLARE
  chars CONSTANT TEXT := '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';
  b BYTEA; v TEXT; i INT; n INT; tries INT := 0;
BEGIN
  LOOP
    v := '';
    WHILE length(v) < 7 LOOP
      b := extensions.gen_random_bytes(16);
      FOR i IN 0..15 LOOP
        n := get_byte(b, i);
        IF n < 248 AND length(v) < 7 THEN v := v || substr(chars, (n % 62) + 1, 1); END IF; -- 248 = 4*62, no bias
      END LOOP;
    END LOOP;
    IF NOT EXISTS (SELECT 1 FROM marketing.short_links WHERE code = v) THEN RETURN v; END IF;
    tries := tries + 1;
    IF tries > 10 THEN RAISE EXCEPTION 'Couldn''t make a new short code. Try again.'; END IF;
  END LOOP;
END;
$$;

-- The address a visitor is sent to: the stored one plus utm tags for the campaign, unless the address already has them.
CREATE OR REPLACE FUNCTION marketing.g8615_target(p_url TEXT, p_campaign TEXT, p_qr BOOLEAN)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE
    WHEN p_campaign IS NULL OR p_url ~* '[?&]utm_campaign=' THEN p_url
    ELSE regexp_replace(p_url, '#.*$', '')
      || CASE WHEN regexp_replace(p_url, '#.*$', '') LIKE '%?%' THEN '&' ELSE '?' END
      || 'utm_source=' || CASE WHEN p_qr THEN 'qr' ELSE 'short-link' END
      || '&utm_medium=' || CASE WHEN p_qr THEN 'qr' ELSE 'link' END
      || '&utm_campaign=' || p_campaign
      || coalesce(substring(p_url FROM '#.*$'), '')
  END;
$$;

-- SERVER KEY: one visit to /go/<code>. p_meta = device, country, referrer (host), qr (boolean), visitor (16 hex),
-- all set by the page on the server. Returns { url } to send the visitor to, or NULL (show "not found").
-- A paused or ended link sends people to its fallback address (and the visit is not counted) or returns NULL.
-- Side effects are bounded: at most one row per call, and repeat visits by the same visitor within 30 seconds are not
-- counted again. The page also rate-limits per caller address.
CREATE OR REPLACE FUNCTION public.short_link_hit(p_server_key TEXT, p_code TEXT, p_meta JSONB DEFAULT '{}'::jsonb)
RETURNS JSONB
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  l marketing.short_links;
  v_qr BOOLEAN := coalesce((p_meta->>'qr') = 'true', false);
  v_device TEXT := CASE WHEN p_meta->>'device' IN ('mobile', 'tablet', 'desktop', 'bot') THEN p_meta->>'device' ELSE 'other' END;
  v_country TEXT := CASE WHEN upper(coalesce(p_meta->>'country', '')) ~ '^[A-Z]{2}$' AND upper(p_meta->>'country') <> 'XX'
                         THEN upper(p_meta->>'country') END;
  v_ref TEXT := nullif(lower(left(coalesce(p_meta->>'referrer', ''), 253)), '');
  v_visitor TEXT := CASE WHEN coalesce(p_meta->>'visitor', '') ~ '^[0-9a-f]{16}$' THEN p_meta->>'visitor' END;
BEGIN
  PERFORM analytics.check_key(p_server_key);
  IF p_code IS NULL OR p_code !~ '^[0-9A-Za-z]{7}$' THEN RETURN NULL; END IF;
  SELECT * INTO l FROM marketing.short_links s WHERE s.code = p_code;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF l.paused OR (l.expires_at IS NOT NULL AND l.expires_at <= now()) THEN
    RETURN CASE WHEN l.fallback_url IS NULL THEN NULL ELSE jsonb_build_object('url', l.fallback_url, 'live', false) END;
  END IF;
  IF v_ref IS NOT NULL AND v_ref !~ '^[a-z0-9.-]+$' THEN v_ref := NULL; END IF;
  IF v_visitor IS NULL OR NOT EXISTS (SELECT 1 FROM marketing.short_link_scans x
      WHERE x.link_id = l.id AND x.at > now() - interval '30 seconds' AND x.visitor = v_visitor) THEN
    INSERT INTO marketing.short_link_scans (tenant_id, link_id, device, country, referrer, via_qr, visitor)
    VALUES (l.tenant_id, l.id, v_device, v_country, v_ref, v_qr, v_visitor);
  END IF;
  RETURN jsonb_build_object('url', marketing.g8615_target(l.url, l.utm_campaign, v_qr), 'live', true);
END;
$$;

-- MEMBER: every link with its visits, plus visits by day for the last p_days days.
CREATE OR REPLACE FUNCTION marketing.short_links_overview(p_tenant UUID, p_days INT DEFAULT 30)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_days INT := least(greatest(coalesce(p_days, 30), 7), 365);
  v_from DATE := current_date - (v_days - 1);
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'days', v_days,
    'links', (SELECT coalesce(json_agg(x ORDER BY x.created_at DESC), '[]'::json) FROM (
      SELECT l.id, l.code, l.name, l.url, l.fallback_url, l.utm_campaign, l.expires_at, l.paused, l.created_at,
        CASE WHEN l.paused THEN 'paused' WHEN l.expires_at IS NOT NULL AND l.expires_at <= now() THEN 'ended' ELSE 'live' END AS state,
        coalesce(s.total, 0) AS scans, coalesce(s.qr, 0) AS qr_scans, coalesce(s.uniq, 0) AS visitors,
        coalesce(s.recent, 0) AS recent, s.last_at
      FROM marketing.short_links l
      LEFT JOIN LATERAL (SELECT count(*) AS total, count(*) FILTER (WHERE via_qr) AS qr,
          count(DISTINCT (visitor, (at AT TIME ZONE 'UTC')::date)) FILTER (WHERE visitor IS NOT NULL AND device <> 'bot') AS uniq,
          count(*) FILTER (WHERE at::date >= v_from) AS recent, max(at) AS last_at
        FROM marketing.short_link_scans WHERE link_id = l.id) s ON true
      WHERE l.tenant_id = p_tenant ORDER BY l.created_at DESC LIMIT 500) x),
    'by_day', (SELECT coalesce(json_agg(json_build_object('day', d.day::date, 'scans', coalesce(c.n, 0), 'qr', coalesce(c.qr, 0)) ORDER BY d.day), '[]'::json)
      FROM generate_series(v_from, current_date, interval '1 day') AS d(day)
      LEFT JOIN (SELECT at::date AS day, count(*) AS n, count(*) FILTER (WHERE via_qr) AS qr FROM marketing.short_link_scans
        WHERE tenant_id = p_tenant AND at >= v_from GROUP BY 1) c ON c.day = d.day::date),
    'link_days', (SELECT coalesce(json_object_agg(t.link_id, t.days), '{}'::json) FROM (
      SELECT link_id, json_agg(json_build_object('day', day, 'scans', n) ORDER BY day) AS days FROM (
        SELECT link_id, at::date AS day, count(*) AS n FROM marketing.short_link_scans
        WHERE tenant_id = p_tenant AND at >= v_from GROUP BY 1, 2) q GROUP BY link_id) t),
    'devices', (SELECT coalesce(json_object_agg(device, n), '{}'::json) FROM (SELECT device, count(*) AS n FROM marketing.short_link_scans
      WHERE tenant_id = p_tenant AND at >= v_from GROUP BY 1) d),
    'countries', (SELECT coalesce(json_agg(json_build_object('country', country, 'scans', n) ORDER BY n DESC), '[]'::json) FROM (
      SELECT country, count(*) AS n FROM marketing.short_link_scans WHERE tenant_id = p_tenant AND at >= v_from AND country IS NOT NULL
      GROUP BY 1 ORDER BY 2 DESC LIMIT 8) c),
    'referrers', (SELECT coalesce(json_agg(json_build_object('host', referrer, 'scans', n) ORDER BY n DESC), '[]'::json) FROM (
      SELECT referrer, count(*) AS n FROM marketing.short_link_scans WHERE tenant_id = p_tenant AND at >= v_from AND referrer IS NOT NULL
      GROUP BY 1 ORDER BY 2 DESC LIMIT 8) r),
    'tags', (SELECT coalesce(json_agg(DISTINCT t), '[]'::json) FROM (
      SELECT utm_campaign AS t FROM marketing.short_links WHERE tenant_id = p_tenant AND utm_campaign IS NOT NULL
      ) tg),
    'can_manage', marketing.caller_manages(p_tenant));
END;
$$;

-- MANAGER: add or change a link. The code is made here and never changes, so printed QR codes keep working.
CREATE OR REPLACE FUNCTION marketing.short_link_save(p_tenant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID := nullif(p_data->>'id', '')::uuid;
  v_name TEXT := nullif(btrim(coalesce(p_data->>'name', '')), '');
  v_url TEXT := marketing.g8615_clean_url(p_data->>'url', 'The address');
  v_fallback TEXT := marketing.g8615_clean_url(p_data->>'fallback_url', 'The fallback address');
  v_tag TEXT := marketing.utm_key(p_data->>'utm_campaign');
  v_expires TIMESTAMPTZ := nullif(p_data->>'expires_at', '')::timestamptz;
  v_code TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_url IS NULL THEN RAISE EXCEPTION 'Enter the address the link goes to'; END IF;
  v_name := coalesce(v_name, left(regexp_replace(v_url, '^https?://', '', 'i'), 120));
  IF length(v_name) > 120 THEN RAISE EXCEPTION 'Keep the name under 120 characters'; END IF;
  IF v_expires IS NOT NULL AND v_id IS NULL AND v_expires <= now() THEN RAISE EXCEPTION 'Choose an end date in the future'; END IF;
  IF v_id IS NULL THEN
    v_code := marketing.g8615_new_code();
    INSERT INTO marketing.short_links (tenant_id, code, name, url, fallback_url, utm_campaign, expires_at, created_by)
    VALUES (p_tenant, v_code, v_name, v_url, v_fallback, v_tag, v_expires, auth.uid()) RETURNING id INTO v_id;
  ELSE
    UPDATE marketing.short_links SET name = v_name, url = v_url, fallback_url = v_fallback, utm_campaign = v_tag,
      expires_at = v_expires, updated_at = now()
    WHERE id = v_id AND tenant_id = p_tenant RETURNING code INTO v_code;
    IF NOT FOUND THEN RAISE EXCEPTION 'Link not found'; END IF;
  END IF;
  RETURN json_build_object('id', v_id, 'code', v_code);
END;
$$;

-- MANAGER: pause or restart a link. A paused link sends visitors to its fallback address, or shows "not found".
CREATE OR REPLACE FUNCTION marketing.short_link_pause(p_tenant UUID, p_id UUID, p_paused BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE marketing.short_links SET paused = coalesce(p_paused, true), updated_at = now() WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Link not found'; END IF;
END;
$$;

REVOKE ALL ON FUNCTION marketing.g8615_clean_url(TEXT, TEXT), marketing.g8615_new_code(), marketing.g8615_target(TEXT, TEXT, BOOLEAN)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.short_link_hit(TEXT, TEXT, JSONB) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.short_link_hit(TEXT, TEXT, JSONB) TO anon;
REVOKE ALL ON FUNCTION marketing.short_links_overview(UUID, INT), marketing.short_link_save(UUID, JSONB),
  marketing.short_link_pause(UUID, UUID, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.short_links_overview(UUID, INT), marketing.short_link_save(UUID, JSONB),
  marketing.short_link_pause(UUID, UUID, BOOLEAN) TO authenticated;
