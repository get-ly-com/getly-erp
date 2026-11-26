-- 1550: Shop growth pack. Features shops usually buy as separate plug-ins, built into the Get-ly shop:
--   chat (WhatsApp button, rule-based FAQ bot, live chat inbox), welcome offer for first orders, spin-the-wheel,
--   recent-sales popups, share buttons and share-to-unlock, Instagram posts, analytics tags (GA4, GTM, Meta, TikTok),
--   SEO (hreflang, keyword tracker, keyword ideas from real data), search rules (synonyms, redirects, search log),
--   geo rules (hide products / show a message / send to another site by country), "bought together" suggestions
--   from real orders, colour swatches, an image per variant, personalisation fields, and extra coupon rules
--   (first order only, minimum items, named customers, maximum discount).
-- Rules only, no AI. Everything public goes through SECURITY DEFINER functions keyed by the shop slug.

-- ---------------------------------------------------------------------------------------------- tables

CREATE TABLE IF NOT EXISTS commerce.shop_growth (
  tenant_id UUID PRIMARY KEY,
  config JSONB NOT NULL DEFAULT '{}'::jsonb,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS commerce.geo_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  name TEXT NOT NULL,
  countries TEXT[] NOT NULL,
  mode TEXT NOT NULL DEFAULT 'only' CHECK (mode IN ('only', 'except')),
  action TEXT NOT NULL CHECK (action IN ('hide_items', 'message', 'redirect')),
  item_ids UUID[] NOT NULL DEFAULT '{}',
  message TEXT,
  redirect_url TEXT,
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS geo_rules_tenant ON commerce.geo_rules (tenant_id);

CREATE TABLE IF NOT EXISTS commerce.search_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  term TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('synonym', 'redirect')),
  words TEXT[] NOT NULL DEFAULT '{}',
  url TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, term, kind)
);

CREATE TABLE IF NOT EXISTS commerce.search_terms (
  tenant_id UUID NOT NULL,
  term TEXT NOT NULL,
  searches INT NOT NULL DEFAULT 0,
  no_results INT NOT NULL DEFAULT 0,
  last_results INT,
  last_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, term)
);

CREATE TABLE IF NOT EXISTS commerce.seo_keywords (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  keyword TEXT NOT NULL,
  target_url TEXT,
  positions JSONB NOT NULL DEFAULT '[]'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, keyword)
);

CREATE TABLE IF NOT EXISTS commerce.chat_threads (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  token TEXT NOT NULL UNIQUE,
  name TEXT,
  email TEXT,
  page TEXT,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  needs_reply BOOLEAN NOT NULL DEFAULT true,
  last_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS chat_threads_tenant ON commerce.chat_threads (tenant_id, last_at DESC);

CREATE TABLE IF NOT EXISTS commerce.chat_messages (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL,
  thread_id UUID NOT NULL REFERENCES commerce.chat_threads (id) ON DELETE CASCADE,
  sender TEXT NOT NULL CHECK (sender IN ('shopper', 'staff', 'bot')),
  body TEXT NOT NULL,
  staff_id UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS chat_messages_thread ON commerce.chat_messages (thread_id, id);

CREATE TABLE IF NOT EXISTS commerce.popup_leads (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  email TEXT NOT NULL,
  source TEXT NOT NULL CHECK (source IN ('welcome', 'wheel')),
  prize TEXT,
  code TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS popup_leads_once ON commerce.popup_leads (tenant_id, lower(email), source);

ALTER TABLE commerce.products ADD COLUMN IF NOT EXISTS swatches JSONB;
ALTER TABLE commerce.products ADD COLUMN IF NOT EXISTS custom_fields JSONB;
ALTER TABLE commerce.product_variants ADD COLUMN IF NOT EXISTS image_url TEXT;
ALTER TABLE commerce.orders ADD COLUMN IF NOT EXISTS personal JSONB;
ALTER TABLE commerce.discount_codes ADD COLUMN IF NOT EXISTS first_order_only BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE commerce.discount_codes ADD COLUMN IF NOT EXISTS min_items INT;
ALTER TABLE commerce.discount_codes ADD COLUMN IF NOT EXISTS emails TEXT[];
ALTER TABLE commerce.discount_codes ADD COLUMN IF NOT EXISTS max_discount NUMERIC;

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['shop_growth', 'geo_rules', 'search_rules', 'search_terms', 'seo_keywords', 'chat_threads', 'chat_messages', 'popup_leads'] LOOP
    EXECUTE format('ALTER TABLE commerce.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON commerce.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

-- ---------------------------------------------------------------------------------------------- helpers

CREATE OR REPLACE FUNCTION commerce.growth_shop(p_slug TEXT)
RETURNS commerce.settings LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings;
BEGIN
  IF p_slug IS NULL OR lower(p_slug) !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(p_slug) AND enabled;
  IF NOT FOUND THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  RETURN s;
END $$;

CREATE OR REPLACE FUNCTION commerce.growth_config(p_tenant UUID)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce((SELECT config FROM commerce.shop_growth WHERE tenant_id = p_tenant), '{}'::jsonb);
$$;

CREATE OR REPLACE FUNCTION commerce.growth_https(p_url TEXT)
RETURNS BOOLEAN LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT p_url ~ '^https://[A-Za-z0-9.-]+\.[A-Za-z]{2,}(:[0-9]{2,5})?(/[^\s"<>]*)?$' AND char_length(p_url) <= 500;
$$;

CREATE OR REPLACE FUNCTION commerce.growth_code_ok(p_tenant UUID, p_code TEXT)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM commerce.discount_codes WHERE tenant_id = p_tenant AND code = upper(btrim(p_code)) AND active);
$$;

-- ---------------------------------------------------------------------------------------------- settings

CREATE OR REPLACE FUNCTION commerce.shop_growth_get(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings := commerce.settings_or_default(p_tenant);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'config', commerce.growth_config(p_tenant),
    'shop', jsonb_build_object('name', s.shop_name, 'slug', s.slug, 'enabled', s.enabled, 'currency', s.currency),
    'codes', coalesce((SELECT jsonb_agg(jsonb_build_object('code', d.code, 'kind', d.kind, 'value', d.value) ORDER BY d.code)
      FROM commerce.discount_codes d WHERE d.tenant_id = p_tenant AND d.active AND (d.ends_at IS NULL OR d.ends_at > now())), '[]'::jsonb),
    'leads', coalesce((SELECT jsonb_agg(jsonb_build_object('email', l.email, 'source', l.source, 'prize', l.prize, 'code', l.code, 'created_at', l.created_at) ORDER BY l.created_at DESC)
      FROM (SELECT * FROM commerce.popup_leads WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 200) l), '[]'::jsonb),
    'lead_count', (SELECT count(*) FROM commerce.popup_leads WHERE tenant_id = p_tenant),
    'chat_waiting', (SELECT count(*) FROM commerce.chat_threads WHERE tenant_id = p_tenant AND status = 'open' AND needs_reply)
  );
END $$;

-- Saves one or more sections of the growth settings. Each section is checked before it is stored.
CREATE OR REPLACE FUNCTION commerce.shop_growth_save(p_tenant UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  d JSONB := coalesce(p_data, '{}'::jsonb);
  cfg JSONB := commerce.growth_config(p_tenant);
  k TEXT;
  x JSONB;
  e JSONB;
  v TEXT;
  n INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF jsonb_typeof(d) <> 'object' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  FOR k IN SELECT jsonb_object_keys(d) LOOP
    IF k NOT IN ('chat', 'welcome', 'wheel', 'proof', 'share', 'instagram', 'tracking', 'seo', 'recs') THEN
      RAISE EXCEPTION 'Unknown setting %', k;
    END IF;
    x := d->k;
    IF jsonb_typeof(x) <> 'object' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
    IF char_length(x::text) > 30000 THEN RAISE EXCEPTION 'That is too much text for one setting'; END IF;

    IF k = 'chat' THEN
      v := regexp_replace(coalesce(x->>'whatsapp', ''), '[^0-9]', '', 'g');
      IF v <> '' AND char_length(v) NOT BETWEEN 7 AND 15 THEN RAISE EXCEPTION 'Enter the WhatsApp number with the country code, like 971501234567'; END IF;
      x := jsonb_set(x, '{whatsapp}', to_jsonb(v));
      IF char_length(coalesce(x->>'whatsapp_message', '')) > 300 THEN RAISE EXCEPTION 'Keep the WhatsApp opening message under 300 characters'; END IF;
      IF char_length(coalesce(x->>'greeting', '')) > 300 THEN RAISE EXCEPTION 'Keep the greeting under 300 characters'; END IF;
      IF char_length(coalesce(x->>'away', '')) > 300 THEN RAISE EXCEPTION 'Keep the away message under 300 characters'; END IF;
      IF jsonb_typeof(coalesce(x->'faqs', '[]'::jsonb)) <> 'array' OR jsonb_array_length(coalesce(x->'faqs', '[]'::jsonb)) > 40 THEN
        RAISE EXCEPTION 'Add up to 40 questions';
      END IF;
      FOR e IN SELECT * FROM jsonb_array_elements(coalesce(x->'faqs', '[]'::jsonb)) LOOP
        IF btrim(coalesce(e->>'q', '')) = '' OR btrim(coalesce(e->>'a', '')) = '' THEN RAISE EXCEPTION 'Each question needs an answer'; END IF;
        IF char_length(e->>'q') > 200 OR char_length(e->>'a') > 1000 OR char_length(coalesce(e->>'keywords', '')) > 300 THEN
          RAISE EXCEPTION 'Keep questions under 200 characters and answers under 1000';
        END IF;
      END LOOP;
    ELSIF k = 'welcome' THEN
      IF coalesce((x->>'on')::boolean, false) AND NOT commerce.growth_code_ok(p_tenant, x->>'code') THEN
        RAISE EXCEPTION 'Pick an active discount code for the welcome offer (Shop > Discounts)';
      END IF;
      IF char_length(coalesce(x->>'headline', '')) > 120 OR char_length(coalesce(x->>'line', '')) > 300 THEN RAISE EXCEPTION 'Keep the headline under 120 characters and the line under 300'; END IF;
      IF coalesce(x->>'delay', '8') !~ '^[0-9]{1,3}$' THEN RAISE EXCEPTION 'Show it after 0 to 999 seconds'; END IF;
    ELSIF k = 'wheel' THEN
      IF jsonb_typeof(coalesce(x->'segments', '[]'::jsonb)) <> 'array' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
      n := jsonb_array_length(coalesce(x->'segments', '[]'::jsonb));
      IF coalesce((x->>'on')::boolean, false) AND n NOT BETWEEN 2 AND 8 THEN RAISE EXCEPTION 'The wheel needs 2 to 8 slices'; END IF;
      FOR e IN SELECT * FROM jsonb_array_elements(coalesce(x->'segments', '[]'::jsonb)) LOOP
        IF btrim(coalesce(e->>'label', '')) = '' OR char_length(e->>'label') > 30 THEN RAISE EXCEPTION 'Each slice needs a label of up to 30 characters'; END IF;
        IF coalesce(e->>'weight', '1') !~ '^[0-9]{1,3}$' THEN RAISE EXCEPTION 'Chance must be a whole number from 0 to 999'; END IF;
        IF coalesce(e->>'code', '') <> '' AND NOT commerce.growth_code_ok(p_tenant, e->>'code') THEN
          RAISE EXCEPTION 'The code % is not an active discount code', e->>'code';
        END IF;
      END LOOP;
      IF coalesce((x->>'on')::boolean, false) AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(x->'segments') e2 WHERE coalesce(e2->>'code', '') <> '' AND coalesce(e2->>'weight', '1') <> '0') THEN
        RAISE EXCEPTION 'At least one slice needs a prize code and a chance above 0';
      END IF;
      IF char_length(coalesce(x->>'title', '')) > 120 THEN RAISE EXCEPTION 'Keep the title under 120 characters'; END IF;
      IF coalesce(x->>'delay', '15') !~ '^[0-9]{1,3}$' THEN RAISE EXCEPTION 'Show the wheel after 0 to 999 seconds'; END IF;
      IF coalesce(x->>'trigger', 'delay') NOT IN ('delay', 'exit') THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
    ELSIF k = 'proof' THEN
      IF coalesce(x->>'delay', '10') !~ '^[0-9]{1,3}$' THEN RAISE EXCEPTION 'Show the first sale after 3 to 999 seconds'; END IF;
      IF coalesce(x->>'hours', '48') !~ '^[0-9]{1,3}$' OR coalesce(x->>'hours', '48')::int NOT BETWEEN 1 AND 720 THEN RAISE EXCEPTION 'Show sales from the last 1 to 720 hours'; END IF;
    ELSIF k = 'share' THEN
      IF coalesce((x->>'unlock_on')::boolean, false) AND NOT commerce.growth_code_ok(p_tenant, x->>'unlock_code') THEN
        RAISE EXCEPTION 'Pick an active discount code to unlock when someone shares';
      END IF;
    ELSIF k = 'instagram' THEN
      IF coalesce(x->>'handle', '') <> '' AND x->>'handle' !~ '^@?[A-Za-z0-9._]{1,30}$' THEN RAISE EXCEPTION 'Enter the Instagram name without spaces, like @myshop'; END IF;
      IF jsonb_typeof(coalesce(x->'posts', '[]'::jsonb)) <> 'array' OR jsonb_array_length(coalesce(x->'posts', '[]'::jsonb)) > 12 THEN RAISE EXCEPTION 'Add up to 12 posts'; END IF;
      FOR e IN SELECT * FROM jsonb_array_elements(coalesce(x->'posts', '[]'::jsonb)) LOOP
        IF e #>> '{}' !~ '^https://(www\.)?instagram\.com/(p|reel)/[A-Za-z0-9_-]{5,40}/?$' THEN
          RAISE EXCEPTION 'Paste post links like https://www.instagram.com/p/ABC123/';
        END IF;
      END LOOP;
    ELSIF k = 'tracking' THEN
      IF coalesce(x->>'ga4', '') <> '' AND x->>'ga4' !~ '^G-[A-Z0-9]{4,14}$' THEN RAISE EXCEPTION 'The Google Analytics ID looks like G-ABC123XYZ'; END IF;
      IF coalesce(x->>'gtm', '') <> '' AND x->>'gtm' !~ '^GTM-[A-Z0-9]{4,10}$' THEN RAISE EXCEPTION 'The Tag Manager ID looks like GTM-ABC1234'; END IF;
      IF coalesce(x->>'meta_pixel', '') <> '' AND x->>'meta_pixel' !~ '^[0-9]{8,20}$' THEN RAISE EXCEPTION 'The Meta pixel ID is a number of 8 to 20 digits'; END IF;
      IF coalesce(x->>'tiktok_pixel', '') <> '' AND x->>'tiktok_pixel' !~ '^[A-Z0-9]{10,30}$' THEN RAISE EXCEPTION 'The TikTok pixel ID is 10 to 30 capital letters and digits'; END IF;
    ELSIF k = 'seo' THEN
      IF jsonb_typeof(coalesce(x->'hreflang', '[]'::jsonb)) <> 'array' OR jsonb_array_length(coalesce(x->'hreflang', '[]'::jsonb)) > 30 THEN RAISE EXCEPTION 'Add up to 30 country links'; END IF;
      FOR e IN SELECT * FROM jsonb_array_elements(coalesce(x->'hreflang', '[]'::jsonb)) LOOP
        IF coalesce(e->>'lang', '') !~ '^([a-z]{2}(-[A-Z]{2})?|x-default)$' THEN RAISE EXCEPTION 'Language codes look like en, en-GB or x-default'; END IF;
        IF NOT commerce.growth_https(e->>'url') THEN RAISE EXCEPTION 'Country links must start with https://'; END IF;
      END LOOP;
    ELSIF k = 'recs' THEN
      IF char_length(coalesce(x->>'title', '')) > 60 THEN RAISE EXCEPTION 'Keep the title under 60 characters'; END IF;
    END IF;
    cfg := jsonb_set(cfg, ARRAY[k], x, true);
  END LOOP;

  INSERT INTO commerce.shop_growth (tenant_id, config, updated_by, updated_at) VALUES (p_tenant, cfg, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET config = EXCLUDED.config, updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN commerce.shop_growth_get(p_tenant);
END $$;

-- ---------------------------------------------------------------------------------------------- public: what the storefront needs

-- Growth settings minus anything secret (prize codes stay on the server), product extras, search rules and,
-- when the visitor's country is known, the geo rules that apply to it.
CREATE OR REPLACE FUNCTION commerce.shop_growth_public(p_slug TEXT, p_country TEXT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s commerce.settings := commerce.growth_shop(p_slug);
  cfg JSONB := commerce.growth_config(s.tenant_id);
  cc TEXT := upper(nullif(btrim(coalesce(p_country, '')), ''));
  geo JSONB := '{}'::jsonb;
BEGIN
  IF cc IS NOT NULL AND cc !~ '^[A-Z]{2}$' THEN cc := NULL; END IF;
  IF cc IS NOT NULL THEN
    SELECT jsonb_build_object(
      'hide', coalesce((SELECT jsonb_agg(DISTINCT x) FROM commerce.geo_rules r, unnest(r.item_ids) x
        WHERE r.tenant_id = s.tenant_id AND r.active AND r.action = 'hide_items'
          AND ((r.mode = 'only' AND cc = ANY (r.countries)) OR (r.mode = 'except' AND NOT cc = ANY (r.countries)))), '[]'::jsonb),
      'message', (SELECT r.message FROM commerce.geo_rules r WHERE r.tenant_id = s.tenant_id AND r.active AND r.action = 'message'
          AND ((r.mode = 'only' AND cc = ANY (r.countries)) OR (r.mode = 'except' AND NOT cc = ANY (r.countries))) ORDER BY r.created_at LIMIT 1),
      'redirect', (SELECT r.redirect_url FROM commerce.geo_rules r WHERE r.tenant_id = s.tenant_id AND r.active AND r.action = 'redirect'
          AND ((r.mode = 'only' AND cc = ANY (r.countries)) OR (r.mode = 'except' AND NOT cc = ANY (r.countries))) ORDER BY r.created_at LIMIT 1)
    ) INTO geo;
  END IF;

  RETURN jsonb_build_object(
    'country', cc,
    'chat', CASE WHEN cfg ? 'chat' THEN jsonb_build_object(
      'whatsapp', cfg#>>'{chat,whatsapp}', 'whatsapp_message', cfg#>>'{chat,whatsapp_message}',
      'live_on', coalesce((cfg#>>'{chat,live_on}')::boolean, false), 'bot_on', coalesce((cfg#>>'{chat,bot_on}')::boolean, false),
      'greeting', cfg#>>'{chat,greeting}', 'side', coalesce(cfg#>>'{chat,side}', 'right'),
      'questions', coalesce((SELECT jsonb_agg(e->>'q') FROM jsonb_array_elements(coalesce(cfg#>'{chat,faqs}', '[]'::jsonb)) e), '[]'::jsonb)) END,
    'welcome', CASE WHEN coalesce((cfg#>>'{welcome,on}')::boolean, false) THEN jsonb_build_object(
      'headline', coalesce(cfg#>>'{welcome,headline}', 'Welcome! Here is something for your first order'),
      'line', cfg#>>'{welcome,line}', 'delay', coalesce((cfg#>>'{welcome,delay}')::int, 8),
      'offer', (SELECT CASE d.kind WHEN 'percent' THEN trim(to_char(d.value, 'FM999990.##')) || '% off'
                               WHEN 'fixed' THEN s.currency || ' ' || trim(to_char(d.value, 'FM999999990.00')) || ' off'
                               ELSE 'Free shipping' END
                FROM commerce.discount_codes d WHERE d.tenant_id = s.tenant_id AND d.code = upper(cfg#>>'{welcome,code}') AND d.active)) END,
    'wheel', CASE WHEN coalesce((cfg#>>'{wheel,on}')::boolean, false) THEN jsonb_build_object(
      'title', coalesce(cfg#>>'{wheel,title}', 'Spin to win a discount'),
      'trigger', coalesce(cfg#>>'{wheel,trigger}', 'delay'), 'delay', coalesce((cfg#>>'{wheel,delay}')::int, 15),
      'slices', (SELECT jsonb_agg(e->>'label') FROM jsonb_array_elements(cfg#>'{wheel,segments}') e)) END,
    'proof', CASE WHEN coalesce((cfg#>>'{proof,on}')::boolean, false) THEN jsonb_build_object('delay', coalesce((cfg#>>'{proof,delay}')::int, 10)) END,
    'share', CASE WHEN coalesce((cfg#>>'{share,on}')::boolean, false) THEN jsonb_build_object(
      'networks', coalesce(cfg#>'{share,networks}', '["whatsapp","facebook","x","pinterest","email","copy"]'::jsonb),
      'unlock', coalesce((cfg#>>'{share,unlock_on}')::boolean, false), 'unlock_line', cfg#>>'{share,unlock_line}') END,
    'instagram', CASE WHEN coalesce((cfg#>>'{instagram,on}')::boolean, false) THEN jsonb_build_object(
      'handle', cfg#>>'{instagram,handle}', 'posts', coalesce(cfg#>'{instagram,posts}', '[]'::jsonb)) END,
    'tracking', cfg->'tracking',
    'hreflang', coalesce(cfg#>'{seo,hreflang}', '[]'::jsonb),
    'recs', jsonb_build_object('on', coalesce((cfg#>>'{recs,on}')::boolean, true), 'title', coalesce(cfg#>>'{recs,title}', 'Often bought together')),
    'geo', geo,
    'search', jsonb_build_object(
      'synonyms', coalesce((SELECT jsonb_object_agg(r.term, to_jsonb(r.words)) FROM commerce.search_rules r WHERE r.tenant_id = s.tenant_id AND r.kind = 'synonym'), '{}'::jsonb),
      'redirects', coalesce((SELECT jsonb_object_agg(r.term, r.url) FROM commerce.search_rules r WHERE r.tenant_id = s.tenant_id AND r.kind = 'redirect'), '{}'::jsonb)),
    'products', coalesce((SELECT jsonb_object_agg(p.item_id, jsonb_strip_nulls(jsonb_build_object(
        'swatches', p.swatches, 'fields', p.custom_fields,
        'variant_images', (SELECT jsonb_object_agg(v.item_id, v.image_url) FROM commerce.product_variants v
                           WHERE v.product_item_id = p.item_id AND v.tenant_id = s.tenant_id AND v.active AND v.image_url IS NOT NULL))))
      FROM commerce.products p WHERE p.tenant_id = s.tenant_id AND p.online
        AND (p.swatches IS NOT NULL OR p.custom_fields IS NOT NULL
             OR EXISTS (SELECT 1 FROM commerce.product_variants v WHERE v.product_item_id = p.item_id AND v.image_url IS NOT NULL))), '{}'::jsonb)
  );
END $$;

-- "Often bought together": items that share orders with the given ones over the last year, then the same
-- collection, then best sellers. Variants count as their product.
CREATE OR REPLACE FUNCTION commerce.shop_recommend(p_slug TEXT, p_items UUID[])
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s commerce.settings := commerce.growth_shop(p_slug);
  base UUID[];
  v_out JSONB;
BEGIN
  IF p_items IS NULL OR cardinality(p_items) = 0 OR cardinality(p_items) > 30 THEN RETURN '[]'::jsonb; END IF;
  SELECT array_agg(DISTINCT coalesce(commerce.variant_parent(x), x)) INTO base FROM unnest(p_items) x;

  WITH lines AS (
    SELECT l.order_id, coalesce(v.product_item_id, l.item_id) AS item
    FROM commerce.order_lines l
    JOIN commerce.orders o ON o.id = l.order_id AND o.tenant_id = s.tenant_id
    LEFT JOIN commerce.product_variants v ON v.item_id = l.item_id AND v.tenant_id = s.tenant_id
    WHERE l.tenant_id = s.tenant_id AND l.item_id IS NOT NULL AND o.status <> 'cancelled' AND o.created_at > now() - interval '365 days'
  ),
  together AS (
    SELECT b.item, count(DISTINCT b.order_id) AS n, 'together' AS why
    FROM lines a JOIN lines b ON b.order_id = a.order_id AND b.item <> a.item
    WHERE a.item = ANY (base) AND NOT b.item = ANY (base)
    GROUP BY b.item
  ),
  same_collection AS (
    SELECT DISTINCT ci2.item_id AS item, 0 AS n, 'collection' AS why
    FROM commerce.collection_items ci JOIN commerce.collection_items ci2 ON ci2.collection_id = ci.collection_id AND ci2.item_id <> ci.item_id
    WHERE ci.tenant_id = s.tenant_id AND ci.item_id = ANY (base) AND NOT ci2.item_id = ANY (base)
  ),
  best AS (
    SELECT item, count(DISTINCT order_id) AS n, 'popular' AS why FROM lines WHERE NOT item = ANY (base) GROUP BY item
  ),
  ranked AS (
    SELECT item, n, why, row_number() OVER (PARTITION BY item ORDER BY CASE why WHEN 'together' THEN 1 WHEN 'collection' THEN 2 ELSE 3 END) AS r,
      CASE why WHEN 'together' THEN 1 WHEN 'collection' THEN 2 ELSE 3 END AS tier
    FROM (SELECT * FROM together UNION ALL SELECT * FROM same_collection UNION ALL SELECT * FROM best) u
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', r.item, 'why', r.why, 'orders', r.n) ORDER BY r.tier, r.n DESC), '[]'::jsonb) INTO v_out
  FROM (SELECT ranked.* FROM ranked JOIN commerce.products p ON p.item_id = ranked.item AND p.tenant_id = s.tenant_id AND p.online
        WHERE ranked.r = 1 ORDER BY tier, n DESC LIMIT 8) r;
  RETURN v_out;
END $$;

-- Recent real sales for the "someone just bought" popup: product, town and when. No names, no fakes.
CREATE OR REPLACE FUNCTION commerce.shop_recent_sales(p_slug TEXT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s commerce.settings := commerce.growth_shop(p_slug);
  cfg JSONB := commerce.growth_config(s.tenant_id);
  hrs INT := coalesce((cfg#>>'{proof,hours}')::int, 48);
BEGIN
  IF NOT coalesce((cfg#>>'{proof,on}')::boolean, false) THEN RETURN '[]'::jsonb; END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object('product', x.name, 'item_id', x.item, 'city', x.city, 'at', x.created_at) ORDER BY x.created_at DESC)
    FROM (
      SELECT DISTINCT ON (o.id) o.id, o.created_at, nullif(initcap(btrim(o.city)), '') AS city,
        regexp_replace(l.name, '\s+-\s+.*$', '') AS name, coalesce(v.product_item_id, l.item_id) AS item
      FROM commerce.orders o
      JOIN commerce.order_lines l ON l.order_id = o.id
      LEFT JOIN commerce.product_variants v ON v.item_id = l.item_id
      WHERE o.tenant_id = s.tenant_id AND o.status <> 'cancelled' AND o.created_at > now() - make_interval(hours => hrs)
        AND (NOT coalesce((cfg#>>'{proof,online_only}')::boolean, false) OR o.channel = 'online')
      ORDER BY o.id, l.position
    ) x ORDER BY x.created_at DESC LIMIT 12), '[]'::jsonb);
END $$;

-- Welcome offer: a first-time visitor leaves an email and gets the welcome code. One per email.
CREATE OR REPLACE FUNCTION commerce.shop_claim_welcome(p_slug TEXT, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s commerce.settings := commerce.growth_shop(p_slug);
  cfg JSONB := commerce.growth_config(s.tenant_id);
  em TEXT := lower(btrim(coalesce(p_data->>'email', '')));
  c TEXT := upper(cfg#>>'{welcome,code}');
BEGIN
  IF coalesce(p_data->>'website', '') <> '' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  IF NOT coalesce((cfg#>>'{welcome,on}')::boolean, false) OR NOT commerce.growth_code_ok(s.tenant_id, c) THEN RAISE EXCEPTION 'This offer has ended'; END IF;
  IF em !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR char_length(em) > 200 THEN RAISE EXCEPTION 'Please enter a valid email'; END IF;
  IF EXISTS (SELECT 1 FROM commerce.orders WHERE tenant_id = s.tenant_id AND lower(email) = em AND status <> 'cancelled') THEN
    RAISE EXCEPTION 'This offer is for your first order, and you have ordered with us before. Thank you for coming back!';
  END IF;
  INSERT INTO commerce.popup_leads (tenant_id, email, source, prize, code) VALUES (s.tenant_id, em, 'welcome', 'Welcome offer', c)
  ON CONFLICT (tenant_id, lower(email), source) DO NOTHING;
  RETURN jsonb_build_object('code', c);
END $$;

-- Spin the wheel: the server picks the slice by its chance, once per email.
CREATE OR REPLACE FUNCTION commerce.shop_spin_wheel(p_slug TEXT, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s commerce.settings := commerce.growth_shop(p_slug);
  cfg JSONB := commerce.growth_config(s.tenant_id);
  em TEXT := lower(btrim(coalesce(p_data->>'email', '')));
  segs JSONB := coalesce(cfg#>'{wheel,segments}', '[]'::jsonb);
  total INT;
  pick INT;
  acc INT := 0;
  i INT := 0;
  e JSONB;
  hit INT;
  prev commerce.popup_leads;
BEGIN
  IF coalesce(p_data->>'website', '') <> '' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  IF NOT coalesce((cfg#>>'{wheel,on}')::boolean, false) THEN RAISE EXCEPTION 'The wheel is not on right now'; END IF;
  IF em !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR char_length(em) > 200 THEN RAISE EXCEPTION 'Please enter a valid email'; END IF;
  SELECT * INTO prev FROM commerce.popup_leads WHERE tenant_id = s.tenant_id AND lower(email) = em AND source = 'wheel';
  IF FOUND THEN
    RETURN jsonb_build_object('again', true, 'prize', prev.prize, 'code', prev.code,
      'slice', (SELECT n - 1 FROM jsonb_array_elements(segs) WITH ORDINALITY x(e2, n) WHERE e2->>'label' = prev.prize LIMIT 1));
  END IF;
  SELECT sum(coalesce((e2->>'weight')::int, 1)) INTO total FROM jsonb_array_elements(segs) e2
    WHERE coalesce(e2->>'code', '') = '' OR commerce.growth_code_ok(s.tenant_id, e2->>'code');
  IF coalesce(total, 0) <= 0 THEN RAISE EXCEPTION 'The wheel is not on right now'; END IF;
  pick := floor(random() * total)::int;
  FOR e IN SELECT * FROM jsonb_array_elements(segs) LOOP
    IF coalesce(e->>'code', '') = '' OR commerce.growth_code_ok(s.tenant_id, e->>'code') THEN
      acc := acc + coalesce((e->>'weight')::int, 1);
      IF hit IS NULL AND pick < acc THEN hit := i; END IF;
    END IF;
    i := i + 1;
  END LOOP;
  e := segs->hit;
  INSERT INTO commerce.popup_leads (tenant_id, email, source, prize, code)
  VALUES (s.tenant_id, em, 'wheel', e->>'label', nullif(upper(coalesce(e->>'code', '')), ''));
  RETURN jsonb_build_object('slice', hit, 'prize', e->>'label', 'code', nullif(upper(coalesce(e->>'code', '')), ''));
END $$;

-- Share to unlock: shown after the shopper opens a share link.
CREATE OR REPLACE FUNCTION commerce.shop_share_unlock(p_slug TEXT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings := commerce.growth_shop(p_slug); cfg JSONB := commerce.growth_config(s.tenant_id);
BEGIN
  IF NOT coalesce((cfg#>>'{share,on}')::boolean, false) OR NOT coalesce((cfg#>>'{share,unlock_on}')::boolean, false)
     OR NOT commerce.growth_code_ok(s.tenant_id, cfg#>>'{share,unlock_code}') THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('code', upper(cfg#>>'{share,unlock_code}'));
END $$;

-- What shoppers search for. Capped so a flood of made-up words cannot grow the table without end.
CREATE OR REPLACE FUNCTION commerce.shop_log_search(p_slug TEXT, p_term TEXT, p_results INT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings := commerce.growth_shop(p_slug); t TEXT := lower(regexp_replace(btrim(coalesce(p_term, '')), '\s+', ' ', 'g'));
BEGIN
  IF char_length(t) < 2 OR char_length(t) > 60 THEN RETURN; END IF;
  IF NOT EXISTS (SELECT 1 FROM commerce.search_terms WHERE tenant_id = s.tenant_id AND term = t)
     AND (SELECT count(*) FROM commerce.search_terms WHERE tenant_id = s.tenant_id) >= 5000 THEN RETURN; END IF;
  INSERT INTO commerce.search_terms (tenant_id, term, searches, no_results, last_results, last_at)
  VALUES (s.tenant_id, t, 1, CASE WHEN coalesce(p_results, 0) = 0 THEN 1 ELSE 0 END, greatest(coalesce(p_results, 0), 0), now())
  ON CONFLICT (tenant_id, term) DO UPDATE SET searches = commerce.search_terms.searches + 1,
    no_results = commerce.search_terms.no_results + CASE WHEN coalesce(p_results, 0) = 0 THEN 1 ELSE 0 END,
    last_results = EXCLUDED.last_results, last_at = now();
END $$;

-- Personalisation typed on the product page, saved on the order just placed (same email, within the hour).
CREATE OR REPLACE FUNCTION commerce.shop_attach_personal(p_slug TEXT, p_data JSONB)
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings := commerce.growth_shop(p_slug); o commerce.orders; lines JSONB := p_data->'lines';
BEGIN
  IF jsonb_typeof(lines) <> 'array' OR jsonb_array_length(lines) = 0 OR jsonb_array_length(lines) > 50 OR char_length(lines::text) > 20000 THEN RETURN false; END IF;
  SELECT * INTO o FROM commerce.orders WHERE tenant_id = s.tenant_id AND number::text = btrim(coalesce(p_data->>'number', ''))
    AND lower(email) = lower(btrim(coalesce(p_data->>'email', ''))) AND created_at > now() - interval '1 hour' AND personal IS NULL;
  IF NOT FOUND THEN RETURN false; END IF;
  UPDATE commerce.orders SET personal = (
    SELECT jsonb_agg(jsonb_build_object('item_id', l->>'item_id', 'name', left(coalesce(l->>'name', ''), 200), 'values', l->'values'))
    FROM jsonb_array_elements(lines) l
    WHERE EXISTS (SELECT 1 FROM commerce.order_lines ol WHERE ol.order_id = o.id AND ol.item_id::text = l->>'item_id')
      AND jsonb_typeof(l->'values') = 'object')
  WHERE id = o.id;
  RETURN true;
END $$;

-- ---------------------------------------------------------------------------------------------- live chat

CREATE OR REPLACE FUNCTION commerce.chat_messages_json(p_thread UUID)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'sender', m.sender, 'body', m.body, 'at', m.created_at) ORDER BY m.id), '[]'::jsonb)
  FROM (SELECT * FROM commerce.chat_messages WHERE thread_id = p_thread ORDER BY id DESC LIMIT 200) m;
$$;

-- Best FAQ answer for a message: counts shared words with the question and its keywords.
CREATE OR REPLACE FUNCTION commerce.chat_bot_answer(p_faqs JSONB, p_text TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  WITH said AS (SELECT DISTINCT w FROM regexp_split_to_table(lower(p_text), '[^a-z0-9]+') w WHERE char_length(w) > 2
                  AND w NOT IN ('the', 'and', 'you', 'your', 'for', 'are', 'can', 'how', 'what', 'when', 'where', 'does', 'have', 'with', 'this', 'that', 'there', 'please', 'hello', 'thanks')),
  scored AS (
    SELECT f->>'a' AS a, (SELECT count(*) FROM said WHERE said.w IN (
        SELECT k FROM regexp_split_to_table(lower(coalesce(f->>'q', '') || ' ' || coalesce(f->>'keywords', '')), '[^a-z0-9]+') k WHERE char_length(k) > 2)) AS score
    FROM jsonb_array_elements(coalesce(p_faqs, '[]'::jsonb)) f
  )
  SELECT a FROM scored WHERE score > 0 ORDER BY score DESC LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION commerce.shop_chat_send(p_slug TEXT, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s commerce.settings := commerce.growth_shop(p_slug);
  cfg JSONB := commerce.growth_config(s.tenant_id);
  tok TEXT := coalesce(p_data->>'token', '');
  body TEXT := btrim(coalesce(p_data->>'body', ''));
  th commerce.chat_threads;
  answer TEXT;
BEGIN
  IF coalesce(p_data->>'website', '') <> '' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  IF NOT (coalesce((cfg#>>'{chat,live_on}')::boolean, false) OR coalesce((cfg#>>'{chat,bot_on}')::boolean, false)) THEN RAISE EXCEPTION 'Chat is not on right now'; END IF;
  IF body = '' OR char_length(body) > 1000 THEN RAISE EXCEPTION 'Write a message of up to 1000 characters'; END IF;
  IF tok ~ '^[0-9a-f]{32}$' THEN SELECT * INTO th FROM commerce.chat_threads WHERE token = tok AND tenant_id = s.tenant_id; END IF;
  IF th.id IS NULL THEN
    IF (SELECT count(*) FROM commerce.chat_threads WHERE tenant_id = s.tenant_id AND created_at > now() - interval '1 hour') >= 200 THEN
      RAISE EXCEPTION 'Chat is busy right now. Please try again in a little while.';
    END IF;
    INSERT INTO commerce.chat_threads (tenant_id, token, name, email, page)
    VALUES (s.tenant_id, replace(gen_random_uuid()::text, '-', ''), left(nullif(btrim(coalesce(p_data->>'name', '')), ''), 80),
      CASE WHEN lower(btrim(coalesce(p_data->>'email', ''))) ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN left(lower(btrim(p_data->>'email')), 200) END,
      left(p_data->>'page', 300))
    RETURNING * INTO th;
  ELSE
    IF (SELECT count(*) FROM commerce.chat_messages WHERE thread_id = th.id AND sender = 'shopper' AND created_at > now() - interval '1 hour') >= 40 THEN
      RAISE EXCEPTION 'That is a lot of messages. Please wait a little before sending more.';
    END IF;
    IF th.email IS NULL AND lower(btrim(coalesce(p_data->>'email', ''))) ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
      UPDATE commerce.chat_threads SET email = left(lower(btrim(p_data->>'email')), 200) WHERE id = th.id;
    END IF;
  END IF;
  INSERT INTO commerce.chat_messages (tenant_id, thread_id, sender, body) VALUES (s.tenant_id, th.id, 'shopper', body);
  UPDATE commerce.chat_threads SET status = 'open', needs_reply = true, last_at = now() WHERE id = th.id;

  IF coalesce((cfg#>>'{chat,bot_on}')::boolean, false) THEN
    answer := commerce.chat_bot_answer(cfg#>'{chat,faqs}', body);
    IF answer IS NULL AND NOT coalesce((cfg#>>'{chat,live_on}')::boolean, false) THEN
      answer := coalesce(nullif(cfg#>>'{chat,away}', ''), 'Thanks for your message. We will get back to you soon' || CASE WHEN s.contact_email IS NOT NULL THEN ', or write to ' || s.contact_email ELSE '' END || '.');
    END IF;
    IF answer IS NOT NULL THEN
      INSERT INTO commerce.chat_messages (tenant_id, thread_id, sender, body) VALUES (s.tenant_id, th.id, 'bot', answer);
    END IF;
  END IF;
  RETURN jsonb_build_object('token', th.token, 'messages', commerce.chat_messages_json(th.id));
END $$;

CREATE OR REPLACE FUNCTION commerce.shop_chat_poll(p_slug TEXT, p_token TEXT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings := commerce.growth_shop(p_slug); th commerce.chat_threads;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{32}$' THEN RETURN NULL; END IF;
  SELECT * INTO th FROM commerce.chat_threads WHERE token = p_token AND tenant_id = s.tenant_id;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('token', th.token, 'status', th.status, 'messages', commerce.chat_messages_json(th.id));
END $$;

CREATE OR REPLACE FUNCTION commerce.chat_inbox(p_tenant UUID, p_status TEXT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'live_on', coalesce((commerce.growth_config(p_tenant)#>>'{chat,live_on}')::boolean, false),
    'bot_on', coalesce((commerce.growth_config(p_tenant)#>>'{chat,bot_on}')::boolean, false),
    'threads', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'email', t.email, 'page', t.page, 'status', t.status,
        'needs_reply', t.needs_reply, 'last_at', t.last_at, 'created_at', t.created_at,
        'last', (SELECT m.body FROM commerce.chat_messages m WHERE m.thread_id = t.id ORDER BY m.id DESC LIMIT 1),
        'count', (SELECT count(*) FROM commerce.chat_messages m WHERE m.thread_id = t.id)) ORDER BY t.needs_reply DESC, t.last_at DESC)
      FROM (SELECT * FROM commerce.chat_threads WHERE tenant_id = p_tenant AND (p_status IS NULL OR status = p_status) ORDER BY last_at DESC LIMIT 200) t), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION commerce.chat_thread(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE th commerce.chat_threads;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO th FROM commerce.chat_threads WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That chat is gone'; END IF;
  RETURN jsonb_build_object('id', th.id, 'name', th.name, 'email', th.email, 'page', th.page, 'status', th.status, 'messages', commerce.chat_messages_json(th.id));
END $$;

CREATE OR REPLACE FUNCTION commerce.chat_reply(p_tenant UUID, p_id UUID, p_body TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b TEXT := btrim(coalesce(p_body, ''));
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF b = '' OR char_length(b) > 2000 THEN RAISE EXCEPTION 'Write a reply of up to 2000 characters'; END IF;
  IF NOT EXISTS (SELECT 1 FROM commerce.chat_threads WHERE id = p_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'That chat is gone'; END IF;
  INSERT INTO commerce.chat_messages (tenant_id, thread_id, sender, body, staff_id) VALUES (p_tenant, p_id, 'staff', b, auth.uid());
  UPDATE commerce.chat_threads SET needs_reply = false, last_at = now(), status = 'open' WHERE id = p_id;
  RETURN commerce.chat_thread(p_tenant, p_id);
END $$;

CREATE OR REPLACE FUNCTION commerce.chat_set_status(p_tenant UUID, p_id UUID, p_status TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_status NOT IN ('open', 'closed') THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  UPDATE commerce.chat_threads SET status = p_status, needs_reply = CASE WHEN p_status = 'closed' THEN false ELSE needs_reply END
  WHERE id = p_id AND tenant_id = p_tenant;
END $$;

-- ---------------------------------------------------------------------------------------------- geo rules

CREATE OR REPLACE FUNCTION commerce.geo_rules_list(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'rules', coalesce((SELECT jsonb_agg(to_jsonb(r) - 'tenant_id' ORDER BY r.created_at) FROM commerce.geo_rules r WHERE r.tenant_id = p_tenant), '[]'::jsonb),
    'products', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name) ORDER BY i.name)
      FROM commerce.products p JOIN inventory.items i ON i.id = p.item_id WHERE p.tenant_id = p_tenant AND p.online
        AND NOT EXISTS (SELECT 1 FROM commerce.product_variants v WHERE v.item_id = i.id AND v.active)), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION commerce.geo_rule_save(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_countries TEXT[];
  v_items UUID[];
  v_action TEXT := coalesce(p_data->>'action', '');
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT array_agg(DISTINCT upper(btrim(x))) INTO v_countries FROM jsonb_array_elements_text(coalesce(p_data->'countries', '[]'::jsonb)) x WHERE btrim(x) <> '';
  IF v_countries IS NULL OR EXISTS (SELECT 1 FROM unnest(v_countries) c WHERE c !~ '^[A-Z]{2}$') THEN RAISE EXCEPTION 'Pick countries by their two-letter code, like AE, GB or US'; END IF;
  IF btrim(coalesce(p_data->>'name', '')) = '' OR char_length(p_data->>'name') > 80 THEN RAISE EXCEPTION 'Give the rule a name of up to 80 characters'; END IF;
  IF coalesce(p_data->>'mode', 'only') NOT IN ('only', 'except') OR v_action NOT IN ('hide_items', 'message', 'redirect') THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  SELECT array_agg(DISTINCT x::uuid) INTO v_items FROM jsonb_array_elements_text(coalesce(p_data->'item_ids', '[]'::jsonb)) x;
  IF v_action = 'hide_items' AND (v_items IS NULL OR EXISTS (SELECT 1 FROM unnest(v_items) i WHERE NOT EXISTS (SELECT 1 FROM commerce.products p WHERE p.item_id = i AND p.tenant_id = p_tenant))) THEN
    RAISE EXCEPTION 'Pick the products to hide';
  END IF;
  IF v_action = 'message' AND (btrim(coalesce(p_data->>'message', '')) = '' OR char_length(p_data->>'message') > 300) THEN RAISE EXCEPTION 'Write a message of up to 300 characters'; END IF;
  IF v_action = 'redirect' AND NOT commerce.growth_https(p_data->>'redirect_url') THEN RAISE EXCEPTION 'The address must start with https://'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO commerce.geo_rules (tenant_id, name, countries, mode, action, item_ids, message, redirect_url, active)
    VALUES (p_tenant, btrim(p_data->>'name'), v_countries, coalesce(p_data->>'mode', 'only'), v_action, coalesce(v_items, '{}'),
      CASE WHEN v_action = 'message' THEN btrim(p_data->>'message') END, CASE WHEN v_action = 'redirect' THEN p_data->>'redirect_url' END,
      coalesce((p_data->>'active')::boolean, true))
    RETURNING id INTO v_id;
  ELSE
    UPDATE commerce.geo_rules SET name = btrim(p_data->>'name'), countries = v_countries, mode = coalesce(p_data->>'mode', 'only'), action = v_action,
      item_ids = coalesce(v_items, '{}'), message = CASE WHEN v_action = 'message' THEN btrim(p_data->>'message') END,
      redirect_url = CASE WHEN v_action = 'redirect' THEN p_data->>'redirect_url' END, active = coalesce((p_data->>'active')::boolean, true)
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'That rule is gone'; END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION commerce.geo_rule_delete(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM commerce.geo_rules WHERE id = p_id AND tenant_id = p_tenant;
END $$;

-- ---------------------------------------------------------------------------------------------- search

CREATE OR REPLACE FUNCTION commerce.search_overview(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'rules', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'term', r.term, 'kind', r.kind, 'words', r.words, 'url', r.url) ORDER BY r.term)
      FROM commerce.search_rules r WHERE r.tenant_id = p_tenant), '[]'::jsonb),
    'top', coalesce((SELECT jsonb_agg(to_jsonb(t) - 'tenant_id') FROM (SELECT * FROM commerce.search_terms WHERE tenant_id = p_tenant ORDER BY searches DESC, last_at DESC LIMIT 50) t), '[]'::jsonb),
    'missing', coalesce((SELECT jsonb_agg(to_jsonb(t) - 'tenant_id') FROM (SELECT * FROM commerce.search_terms WHERE tenant_id = p_tenant AND no_results > 0 AND coalesce(last_results, 0) = 0
      AND NOT EXISTS (SELECT 1 FROM commerce.search_rules r WHERE r.tenant_id = p_tenant AND r.term = search_terms.term)
      ORDER BY no_results DESC, last_at DESC LIMIT 50) t), '[]'::jsonb),
    'total', (SELECT coalesce(sum(searches), 0) FROM commerce.search_terms WHERE tenant_id = p_tenant));
END $$;

CREATE OR REPLACE FUNCTION commerce.search_rule_save(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t TEXT := lower(regexp_replace(btrim(coalesce(p_data->>'term', '')), '\s+', ' ', 'g'));
  k TEXT := coalesce(p_data->>'kind', '');
  w TEXT[];
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF char_length(t) NOT BETWEEN 2 AND 60 THEN RAISE EXCEPTION 'The search word must be 2 to 60 characters'; END IF;
  IF k NOT IN ('synonym', 'redirect') THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  IF k = 'synonym' THEN
    SELECT array_agg(DISTINCT lower(btrim(x))) INTO w FROM jsonb_array_elements_text(coalesce(p_data->'words', '[]'::jsonb)) x WHERE btrim(x) <> '' AND char_length(btrim(x)) <= 60;
    IF w IS NULL OR cardinality(w) > 20 THEN RAISE EXCEPTION 'Add 1 to 20 words that mean the same'; END IF;
  ELSIF NOT (commerce.growth_https(p_data->>'url') OR coalesce(p_data->>'url', '') ~ '^/[A-Za-z0-9/_.?=&-]{0,300}$') THEN
    RAISE EXCEPTION 'Send shoppers to an address starting with https:// or /';
  END IF;
  INSERT INTO commerce.search_rules (tenant_id, term, kind, words, url) VALUES (p_tenant, t, k, coalesce(w, '{}'), CASE WHEN k = 'redirect' THEN p_data->>'url' END)
  ON CONFLICT (tenant_id, term, kind) DO UPDATE SET words = EXCLUDED.words, url = EXCLUDED.url
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION commerce.search_rule_delete(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM commerce.search_rules WHERE id = p_id AND tenant_id = p_tenant;
END $$;

-- ---------------------------------------------------------------------------------------------- SEO

CREATE OR REPLACE FUNCTION commerce.seo_overview(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings := commerce.settings_or_default(p_tenant);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'shop', jsonb_build_object('name', s.shop_name, 'slug', s.slug, 'about', s.about),
    'hreflang', coalesce(commerce.growth_config(p_tenant)#>'{seo,hreflang}', '[]'::jsonb),
    'products', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'key', coalesce(p.slug, i.id::text),
        'seo_title', p.seo_title, 'seo_description', p.seo_description, 'description', left(p.description, 400), 'photo', p.photo_url,
        'alts', p.photo_alts IS NOT NULL) ORDER BY p.sort, i.name)
      FROM commerce.products p JOIN inventory.items i ON i.id = p.item_id
      WHERE p.tenant_id = p_tenant AND p.online AND NOT EXISTS (SELECT 1 FROM commerce.product_variants v WHERE v.item_id = i.id AND v.active)), '[]'::jsonb),
    'keywords', coalesce((SELECT jsonb_agg(jsonb_build_object('id', k.id, 'keyword', k.keyword, 'target_url', k.target_url, 'positions', k.positions,
        'on_page', (SELECT count(*) FROM commerce.products p JOIN inventory.items i ON i.id = p.item_id
          WHERE p.tenant_id = p_tenant AND p.online AND (lower(i.name || ' ' || coalesce(p.seo_title, '') || ' ' || coalesce(p.description, '')) LIKE '%' || lower(k.keyword) || '%'))) ORDER BY k.keyword)
      FROM commerce.seo_keywords k WHERE k.tenant_id = p_tenant), '[]'::jsonb),
    -- Keyword ideas from what the shop really sells and what shoppers really type
    'ideas', coalesce((SELECT jsonb_agg(x ORDER BY (x->>'score')::int DESC) FROM (SELECT x FROM (
      SELECT jsonb_build_object('keyword', term, 'source', 'Shoppers searched this ' || searches || CASE WHEN searches = 1 THEN ' time' ELSE ' times' END, 'score', searches * 3) x
      FROM commerce.search_terms WHERE tenant_id = p_tenant AND NOT EXISTS (SELECT 1 FROM commerce.seo_keywords k WHERE k.tenant_id = p_tenant AND k.keyword = term)
      UNION ALL
      SELECT jsonb_build_object('keyword', lower(c.name), 'source', 'Collection', 'score', 5) FROM commerce.collections c
      WHERE c.tenant_id = p_tenant AND c.online AND NOT EXISTS (SELECT 1 FROM commerce.seo_keywords k WHERE k.tenant_id = p_tenant AND k.keyword = lower(c.name))
      UNION ALL
      SELECT jsonb_build_object('keyword', w.phrase, 'source', 'In ' || w.n || ' product names', 'score', w.n * 2)
      FROM (SELECT lower(a || ' ' || b) AS phrase, count(*) AS n FROM (
          SELECT words[g] AS a, words[g + 1] AS b FROM (
            SELECT regexp_split_to_array(lower(regexp_replace(i.name, '[^A-Za-z0-9 ]', ' ', 'g')), '\s+') AS words
            FROM commerce.products p JOIN inventory.items i ON i.id = p.item_id WHERE p.tenant_id = p_tenant AND p.online) z,
            generate_series(1, greatest(cardinality(words) - 1, 0)) g) pairs
        WHERE char_length(a) > 2 AND char_length(b) > 2 GROUP BY 1 HAVING count(*) >= 2) w
      WHERE NOT EXISTS (SELECT 1 FROM commerce.seo_keywords k WHERE k.tenant_id = p_tenant AND k.keyword = w.phrase)
      ) u ORDER BY (x->>'score')::int DESC LIMIT 60) q), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION commerce.seo_product_save(p_tenant UUID, p_item UUID, p_title TEXT, p_description TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF char_length(coalesce(p_title, '')) > 70 THEN RAISE EXCEPTION 'Keep the search title to 70 characters'; END IF;
  IF char_length(coalesce(p_description, '')) > 320 THEN RAISE EXCEPTION 'Keep the search description to 320 characters'; END IF;
  UPDATE commerce.products SET seo_title = nullif(btrim(coalesce(p_title, '')), ''), seo_description = nullif(btrim(coalesce(p_description, '')), ''), updated_at = now()
  WHERE tenant_id = p_tenant AND item_id = p_item;
  IF NOT FOUND THEN RAISE EXCEPTION 'That product is not on the shop'; END IF;
END $$;

CREATE OR REPLACE FUNCTION commerce.seo_keyword_save(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k TEXT := lower(regexp_replace(btrim(coalesce(p_data->>'keyword', '')), '\s+', ' ', 'g')); v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF char_length(k) NOT BETWEEN 2 AND 80 THEN RAISE EXCEPTION 'The keyword must be 2 to 80 characters'; END IF;
  IF coalesce(p_data->>'target_url', '') <> '' AND NOT commerce.growth_https(p_data->>'target_url') THEN RAISE EXCEPTION 'The page address must start with https://'; END IF;
  IF (SELECT count(*) FROM commerce.seo_keywords WHERE tenant_id = p_tenant) >= 300 THEN RAISE EXCEPTION 'You can track up to 300 keywords'; END IF;
  INSERT INTO commerce.seo_keywords (tenant_id, keyword, target_url) VALUES (p_tenant, k, nullif(p_data->>'target_url', ''))
  ON CONFLICT (tenant_id, keyword) DO UPDATE SET target_url = EXCLUDED.target_url RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- Log where the shop ranked for a keyword on a day (from Google Search Console or a manual search).
CREATE OR REPLACE FUNCTION commerce.seo_position_log(p_tenant UUID, p_id UUID, p_position INT, p_on DATE)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d DATE := coalesce(p_on, current_date);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_position IS NOT NULL AND p_position NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Position must be 1 to 500, or empty for not found'; END IF;
  IF d > current_date + 1 OR d < current_date - 3650 THEN RAISE EXCEPTION 'Pick a date in the last ten years'; END IF;
  UPDATE commerce.seo_keywords SET positions = (
    SELECT coalesce(jsonb_agg(e ORDER BY e->>'on'), '[]'::jsonb) FROM (
      SELECT e FROM jsonb_array_elements(positions) e WHERE e->>'on' <> d::text
      UNION ALL SELECT jsonb_build_object('on', d, 'position', p_position)) z
  ) WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That keyword is gone'; END IF;
END $$;

CREATE OR REPLACE FUNCTION commerce.seo_keyword_delete(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM commerce.seo_keywords WHERE id = p_id AND tenant_id = p_tenant;
END $$;

-- ---------------------------------------------------------------------------------------------- product extras

CREATE OR REPLACE FUNCTION commerce.product_extras(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'photo', p.photo_url, 'images', coalesce(to_jsonb(p.images), '[]'::jsonb),
      'swatches', p.swatches, 'fields', p.custom_fields,
      'options', (SELECT jsonb_agg(jsonb_build_object('name', o.name, 'values', o."values") ORDER BY o.position) FROM commerce.product_options o WHERE o.item_id = i.id AND o.tenant_id = p_tenant),
      'variants', (SELECT jsonb_agg(jsonb_build_object('id', v.item_id, 'title', v.title, 'image_url', v.image_url) ORDER BY v.position)
                   FROM commerce.product_variants v WHERE v.product_item_id = i.id AND v.tenant_id = p_tenant AND v.active)) ORDER BY p.sort, i.name)
    FROM commerce.products p JOIN inventory.items i ON i.id = p.item_id
    WHERE p.tenant_id = p_tenant AND p.online AND NOT EXISTS (SELECT 1 FROM commerce.product_variants cv WHERE cv.item_id = i.id AND cv.active)), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION commerce.product_extras_save(p_tenant UUID, p_item UUID, p_data JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sw JSONB := p_data->'swatches';
  fl JSONB := p_data->'fields';
  vi JSONB := coalesce(p_data->'variant_images', '{}'::jsonb);
  e JSONB;
  k TEXT;
  v TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM commerce.products WHERE tenant_id = p_tenant AND item_id = p_item) THEN RAISE EXCEPTION 'That product is not on the shop'; END IF;
  -- swatches: {"Colour": {"Red": "#d33", "Blue": "https://.../blue.jpg"}}
  IF sw IS NOT NULL AND jsonb_typeof(sw) = 'object' THEN
    IF char_length(sw::text) > 10000 THEN RAISE EXCEPTION 'Too many swatches'; END IF;
    FOR k, e IN SELECT * FROM jsonb_each(sw) LOOP
      IF jsonb_typeof(e) <> 'object' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
      FOR v IN SELECT value FROM jsonb_each_text(e) LOOP
        IF v !~ '^#[0-9A-Fa-f]{3,8}$' AND NOT commerce.growth_https(v) THEN RAISE EXCEPTION 'A swatch is a colour like #1a73e8 or a picture address starting with https://'; END IF;
      END LOOP;
    END LOOP;
    IF sw = '{}'::jsonb THEN sw := NULL; END IF;
  ELSE sw := NULL;
  END IF;
  -- personalisation fields: [{"label":"Name on the cup","kind":"text","max":20,"required":true,"choices":[], "preview":true}]
  IF fl IS NOT NULL AND jsonb_typeof(fl) = 'array' THEN
    IF jsonb_array_length(fl) > 8 THEN RAISE EXCEPTION 'Add up to 8 personalisation fields'; END IF;
    FOR e IN SELECT * FROM jsonb_array_elements(fl) LOOP
      IF btrim(coalesce(e->>'label', '')) = '' OR char_length(e->>'label') > 60 THEN RAISE EXCEPTION 'Each field needs a label of up to 60 characters'; END IF;
      IF coalesce(e->>'kind', 'text') NOT IN ('text', 'choice', 'colour') THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
      IF coalesce(e->>'max', '40') !~ '^[0-9]{1,3}$' THEN RAISE EXCEPTION 'Maximum length must be a number'; END IF;
      IF e->>'kind' = 'choice' AND (jsonb_typeof(e->'choices') <> 'array' OR jsonb_array_length(e->'choices') NOT BETWEEN 2 AND 30) THEN
        RAISE EXCEPTION 'A choice field needs 2 to 30 choices';
      END IF;
    END LOOP;
    IF jsonb_array_length(fl) = 0 THEN fl := NULL; END IF;
  ELSE fl := NULL;
  END IF;
  UPDATE commerce.products SET swatches = sw, custom_fields = fl, updated_at = now() WHERE tenant_id = p_tenant AND item_id = p_item;
  IF jsonb_typeof(vi) = 'object' THEN
    FOR k, v IN SELECT * FROM jsonb_each_text(vi) LOOP
      IF coalesce(v, '') <> '' AND NOT commerce.growth_https(v) THEN RAISE EXCEPTION 'Variant pictures must start with https://'; END IF;
      UPDATE commerce.product_variants SET image_url = nullif(v, '') WHERE tenant_id = p_tenant AND product_item_id = p_item AND item_id::text = k;
    END LOOP;
  END IF;
END $$;

-- ---------------------------------------------------------------------------------------------- coupon rules

CREATE OR REPLACE FUNCTION commerce.coupon_rules_list(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'code', d.code, 'kind', d.kind, 'value', d.value, 'active', d.active,
      'first_order_only', d.first_order_only, 'min_items', d.min_items, 'emails', coalesce(to_jsonb(d.emails), '[]'::jsonb), 'max_discount', d.max_discount) ORDER BY d.active DESC, d.code)
    FROM commerce.discount_codes d WHERE d.tenant_id = p_tenant), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION commerce.coupon_rules_save(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE em TEXT[]; mi INT; mx NUMERIC;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT array_agg(DISTINCT lower(btrim(x))) INTO em FROM jsonb_array_elements_text(coalesce(p_data->'emails', '[]'::jsonb)) x WHERE btrim(x) <> '';
  IF em IS NOT NULL AND (cardinality(em) > 500 OR EXISTS (SELECT 1 FROM unnest(em) e WHERE e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$')) THEN
    RAISE EXCEPTION 'Customer list must be up to 500 valid emails';
  END IF;
  IF coalesce(p_data->>'min_items', '') <> '' THEN
    IF p_data->>'min_items' !~ '^[0-9]{1,3}$' THEN RAISE EXCEPTION 'Minimum items must be a whole number'; END IF;
    mi := nullif((p_data->>'min_items')::int, 0);
  END IF;
  IF coalesce(p_data->>'max_discount', '') <> '' THEN
    IF p_data->>'max_discount' !~ '^[0-9]{1,9}(\.[0-9]{1,2})?$' THEN RAISE EXCEPTION 'Maximum discount must be an amount'; END IF;
    mx := nullif((p_data->>'max_discount')::numeric, 0);
  END IF;
  UPDATE commerce.discount_codes SET first_order_only = coalesce((p_data->>'first_order_only')::boolean, false), min_items = mi, emails = em, max_discount = mx, updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That code is gone'; END IF;
END $$;

-- Extra coupon checks, run after the standard ones. Without an email yet (checking a code before typing it),
-- email-based rules wait until checkout, where the email is known.
CREATE OR REPLACE FUNCTION commerce.discount_rules_check(d commerce.discount_codes, p_tenant UUID, p_email TEXT, p_lines JSONB, p_amount NUMERIC, p_lock BOOLEAN)
RETURNS NUMERIC LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE em TEXT := lower(btrim(coalesce(p_email, ''))); qty INT;
BEGIN
  IF d.min_items IS NOT NULL THEN
    SELECT coalesce(sum((l->>'quantity')::numeric), 0) INTO qty FROM jsonb_array_elements(p_lines) l;
    IF qty < d.min_items THEN RAISE EXCEPTION 'Add % or more items to use this code', d.min_items; END IF;
  END IF;
  IF d.first_order_only THEN
    IF em = '' AND p_lock THEN RAISE EXCEPTION 'This code is for first orders. Please enter your email.'; END IF;
    IF em <> '' AND EXISTS (SELECT 1 FROM commerce.orders WHERE tenant_id = p_tenant AND lower(email) = em AND status <> 'cancelled') THEN
      RAISE EXCEPTION 'This code is for first orders only';
    END IF;
  END IF;
  IF d.emails IS NOT NULL AND cardinality(d.emails) > 0 THEN
    IF em = '' AND p_lock THEN RAISE EXCEPTION 'Please enter your email to use this code'; END IF;
    IF em <> '' AND NOT em = ANY (d.emails) THEN RAISE EXCEPTION 'That code isn''t valid for this email'; END IF;
  END IF;
  IF d.max_discount IS NOT NULL THEN RETURN least(p_amount, d.max_discount); END IF;
  RETURN p_amount;
END $$;

-- online_totals as before (783/913), with the extra coupon checks and the maximum discount added.
CREATE OR REPLACE FUNCTION commerce.online_totals(p_tenant uuid, p_lines jsonb, p_code text, p_email text, p_lock boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  s commerce.settings := commerce.settings_or_default(p_tenant);
  v_lines JSONB;
  d commerce.discount_codes;
  v_code TEXT := upper(btrim(coalesce(p_code, '')));
  v_subtotal NUMERIC;
  v_eligible NUMERIC;
  v_used INT;
  v_cust INT;
  v_verdict JSONB;
  v_tax NUMERIC;
  v_shipping NUMERIC;
  v_free BOOLEAN := false;
  v_disc NUMERIC := 0;
  v_saved NUMERIC := 0;
BEGIN
  v_lines := commerce.price_lines(p_tenant, p_lines, true);
  SELECT sum((l->>'net')::numeric) INTO v_subtotal FROM jsonb_array_elements(v_lines) l;

  IF v_code <> '' THEN
    IF v_code !~ '^[A-Z0-9][A-Z0-9_-]{1,31}$' THEN RAISE EXCEPTION 'That code isn''t valid'; END IF;
    IF p_lock THEN
      SELECT * INTO d FROM commerce.discount_codes WHERE tenant_id = p_tenant AND code = v_code FOR UPDATE;
    ELSE
      SELECT * INTO d FROM commerce.discount_codes WHERE tenant_id = p_tenant AND code = v_code;
    END IF;
    IF NOT FOUND THEN RAISE EXCEPTION 'That code isn''t valid'; END IF;

    v_lines := (SELECT jsonb_agg(l || jsonb_build_object('eligible', d.applies_to = 'all'
        OR (l->>'item_id')::uuid = ANY (d.item_ids)
        OR coalesce(commerce.variant_parent((l->>'item_id')::uuid) = ANY (d.item_ids), false)) ORDER BY n)
      FROM jsonb_array_elements(v_lines) WITH ORDINALITY x(l, n));
    SELECT coalesce(sum((l->>'net')::numeric), 0) INTO v_eligible FROM jsonb_array_elements(v_lines) l WHERE (l->>'eligible')::boolean;

    SELECT count(*) INTO v_used FROM commerce.discount_redemptions r JOIN commerce.orders o ON o.id = r.order_id
      WHERE r.code_id = d.id AND o.status <> 'cancelled';
    SELECT count(*) INTO v_cust FROM commerce.discount_redemptions r JOIN commerce.orders o ON o.id = r.order_id
      WHERE r.code_id = d.id AND o.status <> 'cancelled' AND lower(r.email) = lower(btrim(coalesce(p_email, '')));

    v_verdict := commerce.discount_verdict(d, v_subtotal, v_eligible, v_used, v_cust, now(), s.currency);
    IF NOT (v_verdict->>'ok')::boolean THEN RAISE EXCEPTION '%', v_verdict->>'message'; END IF;
    v_disc := (v_verdict->>'amount')::numeric;
    v_disc := commerce.discount_rules_check(d, p_tenant, p_email, v_lines, v_disc, p_lock);
    v_free := (v_verdict->>'free_shipping')::boolean;
    v_lines := commerce.spread_discount(v_lines, v_disc);
    v_lines := (SELECT jsonb_agg(l - 'eligible' ORDER BY n) FROM jsonb_array_elements(v_lines) WITH ORDINALITY x(l, n));
  END IF;

  SELECT sum((l->>'tax')::numeric) INTO v_tax FROM jsonb_array_elements(v_lines) l;
  v_shipping := CASE WHEN s.free_shipping_over IS NOT NULL AND v_subtotal >= s.free_shipping_over THEN 0 ELSE s.shipping_fee END;
  IF v_free THEN v_saved := v_shipping; v_shipping := 0; END IF;

  RETURN jsonb_build_object('lines', v_lines, 'subtotal', v_subtotal, 'discount', v_disc, 'tax', v_tax,
    'shipping', v_shipping, 'shipping_saved', v_saved, 'total', v_subtotal - v_disc + v_tax + v_shipping,
    'code', CASE WHEN d.id IS NOT NULL THEN d.code END, 'code_id', d.id, 'kind', d.kind, 'currency', s.currency);
END;
$function$;

-- ---------------------------------------------------------------------------------------------- grants

DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'growth_shop(text)', 'growth_config(uuid)', 'growth_https(text)', 'growth_code_ok(uuid, text)', 'chat_messages_json(uuid)',
    'chat_bot_answer(jsonb, text)', 'discount_rules_check(commerce.discount_codes, uuid, text, jsonb, numeric, boolean)',
    'shop_growth_get(uuid)', 'shop_growth_save(uuid, jsonb)', 'shop_growth_public(text, text)', 'shop_recommend(text, uuid[])',
    'shop_recent_sales(text)', 'shop_claim_welcome(text, jsonb)', 'shop_spin_wheel(text, jsonb)', 'shop_share_unlock(text)',
    'shop_log_search(text, text, integer)', 'shop_attach_personal(text, jsonb)', 'shop_chat_send(text, jsonb)', 'shop_chat_poll(text, text)',
    'chat_inbox(uuid, text)', 'chat_thread(uuid, uuid)', 'chat_reply(uuid, uuid, text)', 'chat_set_status(uuid, uuid, text)',
    'geo_rules_list(uuid)', 'geo_rule_save(uuid, uuid, jsonb)', 'geo_rule_delete(uuid, uuid)',
    'search_overview(uuid)', 'search_rule_save(uuid, jsonb)', 'search_rule_delete(uuid, uuid)',
    'seo_overview(uuid)', 'seo_product_save(uuid, uuid, text, text)', 'seo_keyword_save(uuid, jsonb)', 'seo_position_log(uuid, uuid, integer, date)', 'seo_keyword_delete(uuid, uuid)',
    'product_extras(uuid)', 'product_extras_save(uuid, uuid, jsonb)', 'coupon_rules_list(uuid)', 'coupon_rules_save(uuid, uuid, jsonb)'
  ] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION commerce.%s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
  -- the shop's own visitors
  FOREACH f IN ARRAY ARRAY['shop_growth_public(text, text)', 'shop_recommend(text, uuid[])', 'shop_recent_sales(text)', 'shop_claim_welcome(text, jsonb)',
    'shop_spin_wheel(text, jsonb)', 'shop_share_unlock(text)', 'shop_log_search(text, text, integer)', 'shop_attach_personal(text, jsonb)',
    'shop_chat_send(text, jsonb)', 'shop_chat_poll(text, text)'] LOOP
    EXECUTE format('GRANT EXECUTE ON FUNCTION commerce.%s TO anon, authenticated', f);
  END LOOP;
  -- signed-in staff (each function checks the company itself)
  FOREACH f IN ARRAY ARRAY['shop_growth_get(uuid)', 'shop_growth_save(uuid, jsonb)', 'chat_inbox(uuid, text)', 'chat_thread(uuid, uuid)', 'chat_reply(uuid, uuid, text)',
    'chat_set_status(uuid, uuid, text)', 'geo_rules_list(uuid)', 'geo_rule_save(uuid, uuid, jsonb)', 'geo_rule_delete(uuid, uuid)',
    'search_overview(uuid)', 'search_rule_save(uuid, jsonb)', 'search_rule_delete(uuid, uuid)', 'seo_overview(uuid)', 'seo_product_save(uuid, uuid, text, text)',
    'seo_keyword_save(uuid, jsonb)', 'seo_position_log(uuid, uuid, integer, date)', 'seo_keyword_delete(uuid, uuid)', 'product_extras(uuid)',
    'product_extras_save(uuid, uuid, jsonb)', 'coupon_rules_list(uuid)', 'coupon_rules_save(uuid, uuid, jsonb)'] LOOP
    EXECUTE format('GRANT EXECUTE ON FUNCTION commerce.%s TO authenticated', f);
  END LOOP;
END $$;
