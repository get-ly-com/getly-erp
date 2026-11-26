-- Run after supabase-migration-140.
-- Shop and marketing growth tools:
--   1. Abandoned carts. The online shop saves a cart once the shopper types an email and ticks
--      "remind me". After N hours a reminder email with a link that restores the cart is queued on the
--      existing marketing email queue (marketing.sends, sent by marketing.send_queue through Resend).
--      An online order from the same email marks the cart recovered (only counted as recovered when a
--      reminder went out first).
--   2. Product reviews. After an online order a review request with a one-time token link is queued
--      (after N days). Buyers rate what they bought; staff approve or hide, and can add reviews by hand.
--      Published reviews and average ratings show on the storefront.
--   3. Email A/B tests. A campaign can have a variant B (subject and/or content). A test group (a
--      percentage of the audience) is split half A, half B; after N hours the variant with the better
--      open or click rate goes to everyone else.
--   4. SMS through the company's own Twilio account (bring your own key, pay Twilio per message).
--      Account SID in the table, auth token in Vault, read only by server functions that need the
--      server key. Campaigns go only to opted-in numbers; STOP replies opt out. Test mode by default.
--
-- Nothing existing is replaced: new tables, new functions, one new trigger on commerce.orders, and
-- two new cron jobs.

-- =====================================================================================================
-- 1 + 2. Shop: settings, abandoned carts, reviews
-- =====================================================================================================

CREATE TABLE IF NOT EXISTS commerce.growth_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  abandoned_on BOOLEAN NOT NULL DEFAULT true,
  abandoned_hours INT NOT NULL DEFAULT 4 CHECK (abandoned_hours BETWEEN 1 AND 72),
  abandoned_subject TEXT CHECK (char_length(abandoned_subject) <= 150),
  abandoned_message TEXT CHECK (char_length(abandoned_message) <= 1000),
  reviews_on BOOLEAN NOT NULL DEFAULT true,
  review_days INT NOT NULL DEFAULT 7 CHECK (review_days BETWEEN 0 AND 60),
  review_auto_publish BOOLEAN NOT NULL DEFAULT false,
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS commerce.abandoned_carts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  token TEXT NOT NULL UNIQUE DEFAULT encode(extensions.gen_random_bytes(16), 'hex'),
  email TEXT NOT NULL CHECK (char_length(email) <= 254),
  name TEXT CHECK (char_length(name) <= 120),
  lines JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(lines) = 'array'),
  summary TEXT CHECK (char_length(summary) <= 2000),
  items INT NOT NULL DEFAULT 0,
  currency TEXT,
  subtotal NUMERIC(14, 2) NOT NULL DEFAULT 0,
  total NUMERIC(14, 2) NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'emailed', 'recovered', 'completed', 'expired')),
  send_id BIGINT,
  emailed_at TIMESTAMPTZ,
  clicked_at TIMESTAMPTZ,
  order_id UUID REFERENCES commerce.orders(id) ON DELETE SET NULL,
  order_number INT,
  order_total NUMERIC(14, 2),
  closed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_abandoned_carts_tenant ON commerce.abandoned_carts (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_abandoned_carts_open ON commerce.abandoned_carts (updated_at) WHERE status IN ('open', 'emailed');
CREATE INDEX IF NOT EXISTS idx_abandoned_carts_email ON commerce.abandoned_carts (tenant_id, lower(email)) WHERE status IN ('open', 'emailed');

CREATE TABLE IF NOT EXISTS commerce.review_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id UUID NOT NULL UNIQUE REFERENCES commerce.orders(id) ON DELETE CASCADE,
  token TEXT NOT NULL UNIQUE DEFAULT encode(extensions.gen_random_bytes(16), 'hex'),
  email TEXT NOT NULL CHECK (char_length(email) <= 254),
  name TEXT CHECK (char_length(name) <= 120),
  send_after TIMESTAMPTZ NOT NULL DEFAULT now(),
  send_id BIGINT,
  sent_at TIMESTAMPTZ,
  skipped TEXT CHECK (char_length(skipped) <= 200),
  answered_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_review_requests_due ON commerce.review_requests (send_after) WHERE send_id IS NULL AND skipped IS NULL;
CREATE INDEX IF NOT EXISTS idx_review_requests_tenant ON commerce.review_requests (tenant_id, created_at DESC);

CREATE TABLE IF NOT EXISTS commerce.reviews (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  request_id UUID REFERENCES commerce.review_requests(id) ON DELETE SET NULL,
  order_id UUID REFERENCES commerce.orders(id) ON DELETE SET NULL,
  rating INT NOT NULL CHECK (rating BETWEEN 1 AND 5),
  title TEXT CHECK (char_length(title) <= 120),
  body TEXT CHECK (char_length(body) <= 3000),
  author_name TEXT NOT NULL CHECK (char_length(author_name) BETWEEN 1 AND 80),
  email TEXT CHECK (char_length(email) <= 254),
  verified BOOLEAN NOT NULL DEFAULT false,
  source TEXT NOT NULL DEFAULT 'buyer' CHECK (source IN ('buyer', 'staff')),
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'published', 'hidden')),
  reply TEXT CHECK (char_length(reply) <= 1500),
  moderated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  moderated_at TIMESTAMPTZ,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_reviews_request_item ON commerce.reviews (request_id, item_id) WHERE request_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_reviews_tenant ON commerce.reviews (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_reviews_published ON commerce.reviews (tenant_id, item_id) WHERE status = 'published';

ALTER TABLE commerce.growth_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.abandoned_carts ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.review_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.reviews ENABLE ROW LEVEL SECURITY;
-- No policies: everything goes through the functions below
REVOKE ALL ON commerce.growth_settings, commerce.abandoned_carts, commerce.review_requests, commerce.reviews FROM PUBLIC, anon, authenticated;

-- The product a line belongs to: a variant counts for its parent product
CREATE OR REPLACE FUNCTION commerce.review_item(p_item UUID)
RETURNS UUID LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT coalesce((SELECT product_item_id FROM commerce.product_variants WHERE item_id = p_item LIMIT 1), p_item) $$;

CREATE OR REPLACE FUNCTION commerce.growth_row(p_tenant UUID)
RETURNS commerce.growth_settings LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce((SELECT g FROM commerce.growth_settings g WHERE g.tenant_id = p_tenant),
    ROW(p_tenant, true, 4, NULL, NULL, true, 7, false, NULL, now())::commerce.growth_settings)
$$;

-- A short, safe email around a message and one button. The {{...}} parts are filled in by
-- marketing.send_queue for each person (open pixel, tracked link 0, unsubscribe link).
CREATE OR REPLACE FUNCTION commerce.growth_email(p_tenant UUID, p_heading TEXT, p_message TEXT, p_rows TEXT, p_button TEXT)
RETURNS TEXT LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  st marketing.settings;
  color TEXT;
  font TEXT := 'font-family:-apple-system,BlinkMacSystemFont,''Segoe UI'',Roboto,Helvetica,Arial,sans-serif;';
  company TEXT := marketing.company_name(p_tenant);
  para TEXT;
  body TEXT := '';
BEGIN
  SELECT * INTO st FROM marketing.settings WHERE tenant_id = p_tenant;
  color := coalesce(st.button_color, '#16140f');
  IF color !~ '^#[0-9a-fA-F]{6}$' THEN color := '#16140f'; END IF;
  FOR para IN SELECT p FROM regexp_split_to_table(coalesce(p_message, ''), '\n\s*\n') p WHERE btrim(p) <> '' LOOP
    body := body || '<p style="margin:0 0 16px;">' || replace(marketing.esc(btrim(para)), E'\n', '<br>') || '</p>';
  END LOOP;
  RETURN '<!doctype html><html><body style="margin:0;padding:0;background:#f4f4f6;">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f4f4f6;"><tr><td align="center" style="padding:24px 12px;">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:560px;background:#ffffff;border-radius:12px;' || font || 'font-size:16px;line-height:1.55;color:#33333a;">'
    || '<tr><td style="padding:28px 28px 8px;"><h2 style="margin:0 0 12px;font-size:22px;line-height:1.3;color:#17171c;">' || marketing.esc(p_heading) || '</h2>'
    || body || coalesce(p_rows, '')
    || '<p style="margin:20px 0 8px;"><a href="{{link:0}}" style="display:inline-block;background:' || color || ';color:#ffffff;text-decoration:none;padding:12px 22px;border-radius:8px;font-weight:600;">'
    || marketing.esc(p_button) || '</a></p></td></tr>'
    || '<tr><td style="padding:16px 28px 24px;font-size:12px;line-height:1.5;color:#8a8a94;">' || marketing.esc(company)
    || coalesce('<br>' || marketing.esc(nullif(btrim(st.physical_address), '')), '')
    || '<br><a href="{{unsubscribe}}" style="color:#8a8a94;">Unsubscribe</a></td></tr></table>'
    || '<img src="{{open}}" width="1" height="1" alt="" style="display:block;border:0;"></td></tr></table></body></html>';
END;
$$;

-- ---------------------------------------------------------------- Public: the storefront

-- Saves (or updates) the shopper's cart once they give an email and agree to a reminder.
-- p_data: { token?, email, name?, consent, lines: [{item_id, quantity}] }. Returns { token } or { token: null }.
CREATE OR REPLACE FUNCTION commerce.shop_save_cart(p_slug TEXT, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s commerce.settings;
  g commerce.growth_settings;
  v_token TEXT := nullif(p_data->>'token', '');
  v_email TEXT := lower(commerce.clean(p_data->>'email', 255));
  v_name TEXT := commerce.clean(p_data->>'name', 121);
  v_consent BOOLEAN := coalesce((p_data->>'consent')::boolean, false);
  v_lines JSONB;
  v_totals JSONB;
  v_summary TEXT;
  v_items INT;
  cart commerce.abandoned_carts;
BEGIN
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RETURN json_build_object('token', NULL); END IF;
  IF p_slug IS NULL OR lower(p_slug) !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(p_slug) AND enabled;
  IF NOT FOUND THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  IF v_token IS NOT NULL AND v_token !~ '^[0-9a-f]{32}$' THEN v_token := NULL; END IF;
  IF v_token IS NOT NULL THEN
    SELECT * INTO cart FROM commerce.abandoned_carts WHERE token = v_token AND tenant_id = s.tenant_id AND status IN ('open', 'emailed') FOR UPDATE;
  END IF;

  -- Said no, or took the tick away: the saved cart is closed and never emailed
  IF NOT v_consent THEN
    IF cart.id IS NOT NULL THEN
      UPDATE commerce.abandoned_carts SET status = 'expired', closed_at = now(), updated_at = now() WHERE id = cart.id;
    END IF;
    RETURN json_build_object('token', NULL);
  END IF;

  g := commerce.growth_row(s.tenant_id);
  IF NOT g.abandoned_on OR v_email IS NULL OR char_length(v_email) > 254 OR v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'
     OR marketing.suppressed(s.tenant_id, v_email) THEN
    RETURN json_build_object('token', NULL);
  END IF;

  -- Priced at today's price, which is what checkout expects
  SELECT coalesce(jsonb_agg(jsonb_build_object('item_id', i.id, 'quantity', least((l->>'quantity')::int, 99), 'price', round(i.price, 2)) ORDER BY x.n), '[]'::jsonb) INTO v_lines
  FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_data->'lines') = 'array' THEN p_data->'lines' ELSE '[]'::jsonb END) WITH ORDINALITY AS x(l, n)
  JOIN inventory.items i ON i.tenant_id = s.tenant_id
    AND i.id::text = lower(CASE WHEN l->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN l->>'item_id' END)
  WHERE x.n <= 50 AND l->>'quantity' ~ '^[0-9]{1,4}$' AND (l->>'quantity')::int > 0;
  IF jsonb_array_length(v_lines) = 0 THEN RETURN json_build_object('token', cart.token); END IF;

  BEGIN
    v_totals := commerce.online_totals(s.tenant_id, v_lines, NULL, v_email, false);
  EXCEPTION WHEN others THEN
    -- Something in the cart is no longer for sale; checkout will tell the shopper
    RETURN json_build_object('token', cart.token);
  END;
  SELECT string_agg((l->>'quantity') || ' x ' || (l->>'name'), E'\n' ORDER BY n), sum((l->>'quantity')::int) INTO v_summary, v_items
  FROM jsonb_array_elements(v_totals->'lines') WITH ORDINALITY AS x(l, n);

  IF cart.id IS NULL THEN
    -- One open cart per email: reuse it, so a shopper never gets two reminders
    SELECT * INTO cart FROM commerce.abandoned_carts
    WHERE tenant_id = s.tenant_id AND lower(email) = v_email AND status = 'open' ORDER BY updated_at DESC LIMIT 1 FOR UPDATE;
  END IF;
  IF cart.id IS NULL THEN
    IF (SELECT count(*) FROM commerce.abandoned_carts WHERE tenant_id = s.tenant_id AND created_at > now() - interval '1 hour') >= 300 THEN
      RETURN json_build_object('token', NULL);
    END IF;
    INSERT INTO commerce.abandoned_carts (tenant_id, email, name, lines, summary, items, currency, subtotal, total)
    VALUES (s.tenant_id, v_email, v_name, v_lines, left(v_summary, 2000), coalesce(v_items, 0), s.currency,
      (v_totals->>'subtotal')::numeric, (v_totals->>'total')::numeric)
    RETURNING * INTO cart;
  ELSE
    UPDATE commerce.abandoned_carts SET email = v_email, name = coalesce(v_name, name), lines = v_lines, summary = left(v_summary, 2000),
      items = coalesce(v_items, 0), currency = s.currency, subtotal = (v_totals->>'subtotal')::numeric, total = (v_totals->>'total')::numeric,
      updated_at = now()
    WHERE id = cart.id RETURNING * INTO cart;
  END IF;
  RETURN json_build_object('token', cart.token);
END;
$$;

-- The recovery link: what was in the cart, so the shop can put it back
CREATE OR REPLACE FUNCTION commerce.shop_restore_cart(p_slug TEXT, p_token TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s commerce.settings; cart commerce.abandoned_carts;
BEGIN
  IF p_slug IS NULL OR lower(p_slug) !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(p_slug) AND enabled;
  IF NOT FOUND THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  IF coalesce(p_token, '') !~ '^[0-9a-f]{32}$' THEN RETURN NULL; END IF;
  SELECT * INTO cart FROM commerce.abandoned_carts WHERE token = p_token AND tenant_id = s.tenant_id;
  IF NOT FOUND OR cart.status NOT IN ('open', 'emailed') OR cart.created_at < now() - interval '30 days' THEN RETURN NULL; END IF;
  UPDATE commerce.abandoned_carts SET clicked_at = coalesce(clicked_at, now()) WHERE id = cart.id;
  RETURN json_build_object('token', cart.token, 'email', cart.email, 'name', cart.name, 'lines', cart.lines);
END;
$$;

-- Published reviews and average ratings for the storefront
CREATE OR REPLACE FUNCTION commerce.shop_reviews(p_slug TEXT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s commerce.settings;
BEGIN
  IF p_slug IS NULL OR lower(p_slug) !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(p_slug) AND enabled;
  IF NOT FOUND THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  RETURN json_build_object(
    'summary', coalesce((SELECT json_object_agg(item_id, json_build_object('average', avg_rating, 'count', n)) FROM (
      SELECT r.item_id, round(avg(r.rating), 1) AS avg_rating, count(*) AS n FROM commerce.reviews r
      WHERE r.tenant_id = s.tenant_id AND r.status = 'published' GROUP BY r.item_id) a), '{}'::json),
    'reviews', coalesce((SELECT json_agg(json_build_object('id', x.id, 'item_id', x.item_id, 'rating', x.rating, 'title', x.title, 'body', x.body,
        'author', x.author, 'verified', x.verified, 'reply', x.reply, 'created_at', x.created_at) ORDER BY x.item_id, x.created_at DESC) FROM (
      SELECT r.*, row_number() OVER (PARTITION BY r.item_id ORDER BY r.created_at DESC) AS n,
        -- First name and initial only
        btrim(split_part(btrim(r.author_name), ' ', 1) || coalesce(' ' || nullif(left(split_part(btrim(r.author_name), ' ', 2), 1), '') || '.', '')) AS author
      FROM commerce.reviews r WHERE r.tenant_id = s.tenant_id AND r.status = 'published') x WHERE x.n <= 30), '[]'::json));
END;
$$;

-- The review page behind the link in the email
CREATE OR REPLACE FUNCTION commerce.review_form(p_token TEXT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE q commerce.review_requests; o commerce.orders; s commerce.settings;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{32}$' THEN RAISE EXCEPTION 'This review link isn’t valid'; END IF;
  SELECT * INTO q FROM commerce.review_requests WHERE token = p_token;
  IF NOT FOUND OR q.created_at < now() - interval '180 days' THEN RAISE EXCEPTION 'This review link isn’t valid any more'; END IF;
  SELECT * INTO o FROM commerce.orders WHERE id = q.order_id;
  SELECT * INTO s FROM commerce.settings WHERE tenant_id = q.tenant_id;
  RETURN json_build_object('shop', coalesce(s.shop_name, marketing.company_name(q.tenant_id)), 'slug', CASE WHEN s.enabled THEN s.slug END,
    'order_number', o.number, 'name', q.name, 'answered', q.answered_at IS NOT NULL,
    'items', coalesce((SELECT json_agg(json_build_object('item_id', x.item_id, 'name', x.name, 'photo_url', x.photo_url,
        'rating', rv.rating, 'title', rv.title, 'body', rv.body) ORDER BY x.pos) FROM (
      SELECT g.item_id, g.pos,
        (SELECT i.name FROM inventory.items i WHERE i.id = g.item_id) AS name,
        (SELECT p.photo_url FROM commerce.products p WHERE p.item_id = g.item_id) AS photo_url
      FROM (SELECT commerce.review_item(l.item_id) AS item_id, min(l.position) AS pos
            FROM commerce.order_lines l WHERE l.order_id = o.id AND l.item_id IS NOT NULL GROUP BY 1) g) x
      LEFT JOIN commerce.reviews rv ON rv.request_id = q.id AND rv.item_id = x.item_id), '[]'::json));
END;
$$;

-- p_data: { name, reviews: [{item_id, rating, title, body}] }. A buyer can change their answers.
CREATE OR REPLACE FUNCTION commerce.review_submit(p_token TEXT, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  q commerce.review_requests;
  g commerce.growth_settings;
  r JSONB;
  v_item UUID;
  v_rating INT;
  v_name TEXT := commerce.clean(p_data->>'name', 81);
  n INT := 0;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{32}$' THEN RAISE EXCEPTION 'This review link isn’t valid'; END IF;
  SELECT * INTO q FROM commerce.review_requests WHERE token = p_token FOR UPDATE;
  IF NOT FOUND OR q.created_at < now() - interval '180 days' THEN RAISE EXCEPTION 'This review link isn’t valid any more'; END IF;
  IF jsonb_typeof(p_data->'reviews') IS DISTINCT FROM 'array' OR jsonb_array_length(p_data->'reviews') > 50 THEN RAISE EXCEPTION 'Rate at least one product'; END IF;
  v_name := coalesce(v_name, commerce.clean(q.name, 81), 'A customer');
  IF char_length(v_name) > 80 THEN RAISE EXCEPTION 'Keep your name under 80 characters'; END IF;
  g := commerce.growth_row(q.tenant_id);
  FOR r IN SELECT * FROM jsonb_array_elements(p_data->'reviews') LOOP
    CONTINUE WHEN coalesce(r->>'rating', '') !~ '^[1-5]$' OR coalesce(r->>'item_id', '') !~* '^[0-9a-f-]{36}$';
    v_item := (r->>'item_id')::uuid;
    v_rating := (r->>'rating')::int;
    -- Only products that were in this order
    CONTINUE WHEN NOT EXISTS (SELECT 1 FROM commerce.order_lines l WHERE l.order_id = q.order_id AND commerce.review_item(l.item_id) = v_item);
    IF char_length(r->>'title') > 120 OR char_length(r->>'body') > 3000 THEN RAISE EXCEPTION 'Keep the title under 120 and the review under 3000 characters'; END IF;
    INSERT INTO commerce.reviews (tenant_id, item_id, request_id, order_id, rating, title, body, author_name, email, verified, source, status)
    VALUES (q.tenant_id, v_item, q.id, q.order_id, v_rating, nullif(btrim(r->>'title'), ''), nullif(btrim(r->>'body'), ''), v_name, q.email, true, 'buyer',
      CASE WHEN g.review_auto_publish THEN 'published' ELSE 'pending' END)
    ON CONFLICT (request_id, item_id) WHERE request_id IS NOT NULL DO UPDATE SET rating = EXCLUDED.rating, title = EXCLUDED.title, body = EXCLUDED.body,
      author_name = EXCLUDED.author_name,
      -- A changed review goes back for approval unless reviews publish on their own; hidden stays hidden
      status = CASE WHEN commerce.reviews.status = 'hidden' THEN 'hidden' ELSE EXCLUDED.status END, updated_at = now();
    n := n + 1;
  END LOOP;
  IF n = 0 THEN RAISE EXCEPTION 'Pick a star rating for at least one product'; END IF;
  UPDATE commerce.review_requests SET answered_at = now() WHERE id = q.id;
  RETURN json_build_object('saved', n, 'published', g.review_auto_publish);
END;
$$;

-- ---------------------------------------------------------------- Orders: recovered carts and review requests

CREATE OR REPLACE FUNCTION commerce.growth_on_order() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE g commerce.growth_settings;
BEGIN
  IF NEW.channel <> 'online' OR NEW.email IS NULL THEN RETURN NEW; END IF;
  -- Never let these extras stop an order going through
  BEGIN
    UPDATE commerce.abandoned_carts SET
      status = CASE WHEN emailed_at IS NOT NULL THEN 'recovered' ELSE 'completed' END,
      order_id = NEW.id, order_number = NEW.number, order_total = NEW.total, closed_at = now(), updated_at = now()
    WHERE tenant_id = NEW.tenant_id AND lower(email) = lower(NEW.email) AND status IN ('open', 'emailed') AND created_at > now() - interval '30 days';

    g := commerce.growth_row(NEW.tenant_id);
    IF g.reviews_on THEN
      INSERT INTO commerce.review_requests (tenant_id, order_id, email, name, send_after)
      VALUES (NEW.tenant_id, NEW.id, lower(NEW.email), left(NEW.customer_name, 120), now() + g.review_days * interval '1 day')
      ON CONFLICT (order_id) DO NOTHING;
    END IF;
  EXCEPTION WHEN others THEN
    RAISE WARNING 'Shop growth extras for order % skipped: %', NEW.id, SQLERRM;
  END;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS growth_on_order ON commerce.orders;
CREATE TRIGGER growth_on_order AFTER INSERT ON commerce.orders FOR EACH ROW EXECUTE FUNCTION commerce.growth_on_order();

-- ---------------------------------------------------------------- Cron: reminders and review requests

-- Queues one review request email. Shared by the cron job and the "send now" button.
CREATE OR REPLACE FUNCTION commerce.queue_review_email(p_request UUID)
RETURNS BIGINT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE q commerce.review_requests; o commerce.orders; s commerce.settings; v_send BIGINT; v_url TEXT; v_rows TEXT; v_shop TEXT;
BEGIN
  SELECT * INTO q FROM commerce.review_requests WHERE id = p_request FOR UPDATE;
  IF NOT FOUND OR q.send_id IS NOT NULL THEN RETURN NULL; END IF;
  SELECT * INTO o FROM commerce.orders WHERE id = q.order_id;
  SELECT * INTO s FROM commerce.settings WHERE tenant_id = q.tenant_id;
  v_shop := coalesce(s.shop_name, marketing.company_name(q.tenant_id));
  v_url := accounting.app_url() || '/shop/review/' || q.token;
  SELECT '<p style="margin:0 0 16px;color:#55555e;">' || string_agg(marketing.esc(n), '<br>') || '</p>' INTO v_rows
  FROM (SELECT DISTINCT i.name AS n FROM commerce.order_lines l JOIN inventory.items i ON i.id = commerce.review_item(l.item_id) WHERE l.order_id = o.id LIMIT 10) x;
  INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, html, text_body, links, created_by)
  VALUES (q.tenant_id, 'campaign', 'email', q.email, q.name,
    left('How was your order from ' || v_shop || '?', 200),
    commerce.growth_email(q.tenant_id, 'How did we do?', 'Hi {{first_name}},' || E'\n\n' || 'Thank you for your order #' || o.number || ' from ' || v_shop
      || '. Would you take a minute to rate what you bought? It helps other shoppers and helps us get better.', v_rows, 'Write a review'),
    'Hi {{first_name}},' || E'\n\n' || 'Thank you for your order #' || o.number || ' from ' || v_shop || '. Would you take a minute to rate what you bought?'
      || E'\n\n' || 'Write a review: {{link:0}}' || E'\n\n' || 'Unsubscribe: {{unsubscribe}}',
    jsonb_build_array(jsonb_build_object('url', v_url, 'label', 'Write a review')), NULL)
  RETURNING id INTO v_send;
  UPDATE commerce.review_requests SET send_id = v_send, sent_at = now() WHERE id = q.id;
  RETURN v_send;
END;
$$;

CREATE OR REPLACE FUNCTION commerce.growth_tick()
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  cart RECORD;
  q RECORD;
  v_send BIGINT;
  v_url TEXT;
  v_rows TEXT;
  v_subject TEXT;
  v_message TEXT;
  n_carts INT := 0;
  n_reviews INT := 0;
BEGIN
  -- Old carts close
  UPDATE commerce.abandoned_carts SET status = 'expired', closed_at = now() WHERE status IN ('open', 'emailed') AND created_at < now() - interval '30 days';
  -- Nothing can go out until email sending is connected; carts and requests simply wait
  IF NOT accounting.email_connected() THEN RETURN json_build_object('carts', 0, 'reviews', 0, 'connected', false); END IF;

  FOR cart IN
    SELECT c.*, g.abandoned_subject, g.abandoned_message, s.slug, coalesce(s.shop_name, marketing.company_name(c.tenant_id)) AS shop
    FROM commerce.abandoned_carts c
    JOIN commerce.settings s ON s.tenant_id = c.tenant_id AND s.enabled
    LEFT JOIN commerce.growth_settings g ON g.tenant_id = c.tenant_id
    WHERE c.status = 'open' AND c.items > 0 AND coalesce(g.abandoned_on, true)
      AND c.updated_at <= now() - coalesce(g.abandoned_hours, 4) * interval '1 hour'
      AND c.updated_at > now() - interval '7 days'
    ORDER BY c.updated_at LIMIT 200
    FOR UPDATE OF c SKIP LOCKED
  LOOP
    BEGIN
      IF coalesce(demo.is_demo_tenant(cart.tenant_id), false) OR marketing.suppressed(cart.tenant_id, cart.email) THEN
        UPDATE commerce.abandoned_carts SET status = 'expired', closed_at = now() WHERE id = cart.id;
        CONTINUE;
      END IF;
      v_url := accounting.app_url() || '/shop/' || cart.slug || '?cart=' || cart.token;
      v_subject := coalesce(nullif(btrim(cart.abandoned_subject), ''), 'You left something in your cart at ' || cart.shop);
      v_message := coalesce(nullif(btrim(cart.abandoned_message), ''),
        'Hi {{first_name}},' || E'\n\n' || 'You were checking out at ' || cart.shop || ' and didn’t quite finish. We saved your cart, so you can pick up right where you left off.');
      v_rows := '<p style="margin:0 0 16px;padding:12px 14px;background:#f6f6f8;border-radius:8px;color:#33333a;">'
        || replace(marketing.esc(coalesce(cart.summary, '')), E'\n', '<br>') || '<br><strong>Total ' || cart.currency || ' ' || to_char(cart.total, 'FM999999990.00') || '</strong></p>';
      INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, html, text_body, links, created_by)
      VALUES (cart.tenant_id, 'campaign', 'email', cart.email, cart.name, left(v_subject, 200),
        commerce.growth_email(cart.tenant_id, 'Your cart is waiting', v_message, v_rows, 'Return to your cart'),
        v_message || E'\n\n' || coalesce(cart.summary, '') || E'\n\n' || 'Return to your cart: {{link:0}}' || E'\n\n' || 'Unsubscribe: {{unsubscribe}}',
        jsonb_build_array(jsonb_build_object('url', v_url, 'label', 'Return to your cart')), NULL)
      RETURNING id INTO v_send;
      UPDATE commerce.abandoned_carts SET status = 'emailed', send_id = v_send, emailed_at = now() WHERE id = cart.id;
      n_carts := n_carts + 1;
    EXCEPTION WHEN others THEN
      RAISE WARNING 'Cart reminder % skipped: %', cart.id, SQLERRM;
    END;
  END LOOP;

  FOR q IN
    SELECT r.id, r.tenant_id, r.email, o.status AS order_status
    FROM commerce.review_requests r JOIN commerce.orders o ON o.id = r.order_id
    LEFT JOIN commerce.growth_settings g ON g.tenant_id = r.tenant_id
    WHERE r.send_id IS NULL AND r.skipped IS NULL AND r.send_after <= now() AND coalesce(g.reviews_on, true)
    ORDER BY r.send_after LIMIT 200
    FOR UPDATE OF r SKIP LOCKED
  LOOP
    BEGIN
      IF q.order_status IN ('cancelled', 'refunded') THEN
        UPDATE commerce.review_requests SET skipped = 'The order was cancelled or refunded' WHERE id = q.id; CONTINUE;
      ELSIF coalesce(demo.is_demo_tenant(q.tenant_id), false) THEN
        UPDATE commerce.review_requests SET skipped = 'Demo companies never send email' WHERE id = q.id; CONTINUE;
      ELSIF marketing.suppressed(q.tenant_id, q.email) THEN
        UPDATE commerce.review_requests SET skipped = 'This shopper unsubscribed' WHERE id = q.id; CONTINUE;
      END IF;
      PERFORM commerce.queue_review_email(q.id);
      n_reviews := n_reviews + 1;
    EXCEPTION WHEN others THEN
      RAISE WARNING 'Review request % skipped: %', q.id, SQLERRM;
    END;
  END LOOP;
  RETURN json_build_object('carts', n_carts, 'reviews', n_reviews, 'connected', true);
END;
$$;

-- ---------------------------------------------------------------- Staff pages

CREATE OR REPLACE FUNCTION commerce.growth_settings_json(p_tenant UUID)
RETURNS JSON LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT json_build_object('abandoned_on', g.abandoned_on, 'abandoned_hours', g.abandoned_hours, 'abandoned_subject', g.abandoned_subject,
    'abandoned_message', g.abandoned_message, 'reviews_on', g.reviews_on, 'review_days', g.review_days, 'review_auto_publish', g.review_auto_publish)
  FROM commerce.growth_row(p_tenant) g
$$;

CREATE OR REPLACE FUNCTION commerce.save_growth_settings(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE g commerce.growth_settings := commerce.growth_row(p_tenant); d JSONB := coalesce(p_data, '{}'::jsonb);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF d ? 'abandoned_hours' AND (coalesce(d->>'abandoned_hours', '') !~ '^[0-9]{1,2}$' OR (d->>'abandoned_hours')::int NOT BETWEEN 1 AND 72) THEN
    RAISE EXCEPTION 'Send the reminder between 1 and 72 hours after the cart is left';
  END IF;
  IF d ? 'review_days' AND (coalesce(d->>'review_days', '') !~ '^[0-9]{1,2}$' OR (d->>'review_days')::int NOT BETWEEN 0 AND 60) THEN
    RAISE EXCEPTION 'Ask for a review between 0 and 60 days after the order';
  END IF;
  IF char_length(d->>'abandoned_subject') > 150 THEN RAISE EXCEPTION 'Keep the subject under 150 characters'; END IF;
  IF char_length(d->>'abandoned_message') > 1000 THEN RAISE EXCEPTION 'Keep the message under 1000 characters'; END IF;
  INSERT INTO commerce.growth_settings (tenant_id, abandoned_on, abandoned_hours, abandoned_subject, abandoned_message, reviews_on, review_days, review_auto_publish, updated_by, updated_at)
  VALUES (p_tenant,
    CASE WHEN d ? 'abandoned_on' THEN (d->>'abandoned_on')::boolean ELSE g.abandoned_on END,
    CASE WHEN d ? 'abandoned_hours' THEN (d->>'abandoned_hours')::int ELSE g.abandoned_hours END,
    CASE WHEN d ? 'abandoned_subject' THEN nullif(btrim(d->>'abandoned_subject'), '') ELSE g.abandoned_subject END,
    CASE WHEN d ? 'abandoned_message' THEN nullif(btrim(d->>'abandoned_message'), '') ELSE g.abandoned_message END,
    CASE WHEN d ? 'reviews_on' THEN (d->>'reviews_on')::boolean ELSE g.reviews_on END,
    CASE WHEN d ? 'review_days' THEN (d->>'review_days')::int ELSE g.review_days END,
    CASE WHEN d ? 'review_auto_publish' THEN (d->>'review_auto_publish')::boolean ELSE g.review_auto_publish END,
    auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET abandoned_on = EXCLUDED.abandoned_on, abandoned_hours = EXCLUDED.abandoned_hours,
    abandoned_subject = EXCLUDED.abandoned_subject, abandoned_message = EXCLUDED.abandoned_message, reviews_on = EXCLUDED.reviews_on,
    review_days = EXCLUDED.review_days, review_auto_publish = EXCLUDED.review_auto_publish, updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN commerce.growth_settings_json(p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION commerce.abandoned_overview(p_tenant UUID, p_status TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN json_build_object(
    'settings', commerce.growth_settings_json(p_tenant),
    'currency', (SELECT currency FROM commerce.settings WHERE tenant_id = p_tenant),
    'email_connected', accounting.email_connected(),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'stats', (SELECT json_build_object(
        'carts', count(*), 'open', count(*) FILTER (WHERE status = 'open'),
        'emailed', count(*) FILTER (WHERE emailed_at IS NOT NULL),
        'clicked', count(*) FILTER (WHERE emailed_at IS NOT NULL AND clicked_at IS NOT NULL),
        'recovered', count(*) FILTER (WHERE status = 'recovered'),
        'recovered_revenue', coalesce(sum(order_total) FILTER (WHERE status = 'recovered'), 0),
        'abandoned_value', coalesce(sum(total) FILTER (WHERE status IN ('open', 'emailed', 'expired')), 0),
        'completed', count(*) FILTER (WHERE status = 'completed'))
      FROM commerce.abandoned_carts WHERE tenant_id = p_tenant AND created_at > now() - interval '90 days'),
    'carts', coalesce((SELECT json_agg(json_build_object('id', c.id, 'email', c.email, 'name', c.name, 'summary', c.summary, 'items', c.items,
        'currency', c.currency, 'total', c.total, 'status', c.status, 'emailed_at', c.emailed_at, 'clicked_at', c.clicked_at,
        'order_number', c.order_number, 'order_total', c.order_total, 'closed_at', c.closed_at, 'created_at', c.created_at, 'updated_at', c.updated_at,
        'email_status', ms.status, 'opened_at', ms.opened_at, 'email_error', ms.last_error) ORDER BY c.updated_at DESC)
      FROM (SELECT * FROM commerce.abandoned_carts WHERE tenant_id = p_tenant AND (p_status IS NULL OR status = p_status)
            ORDER BY updated_at DESC LIMIT 300) c
      LEFT JOIN marketing.sends ms ON ms.id = c.send_id), '[]'::json));
END;
$$;

CREATE OR REPLACE FUNCTION commerce.list_reviews(p_tenant UUID, p_status TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN json_build_object(
    'settings', commerce.growth_settings_json(p_tenant),
    'counts', (SELECT json_build_object('pending', count(*) FILTER (WHERE status = 'pending'), 'published', count(*) FILTER (WHERE status = 'published'),
        'hidden', count(*) FILTER (WHERE status = 'hidden'), 'average', round(avg(rating) FILTER (WHERE status = 'published'), 1))
      FROM commerce.reviews WHERE tenant_id = p_tenant),
    'requests', (SELECT json_build_object('waiting', count(*) FILTER (WHERE send_id IS NULL AND skipped IS NULL), 'sent', count(*) FILTER (WHERE send_id IS NOT NULL),
        'answered', count(*) FILTER (WHERE answered_at IS NOT NULL))
      FROM commerce.review_requests WHERE tenant_id = p_tenant),
    'reviews', coalesce((SELECT json_agg(json_build_object('id', r.id, 'item_id', r.item_id, 'product', i.name, 'rating', r.rating, 'title', r.title,
        'body', r.body, 'author_name', r.author_name, 'email', r.email, 'verified', r.verified, 'source', r.source, 'status', r.status,
        'reply', r.reply, 'order_number', o.number, 'created_at', r.created_at, 'updated_at', r.updated_at) ORDER BY r.created_at DESC)
      FROM (SELECT * FROM commerce.reviews WHERE tenant_id = p_tenant AND (p_status IS NULL OR status = p_status) ORDER BY created_at DESC LIMIT 500) r
      JOIN inventory.items i ON i.id = r.item_id
      LEFT JOIN commerce.orders o ON o.id = r.order_id), '[]'::json),
    'products', coalesce((SELECT json_agg(json_build_object('item_id', i.id, 'name', i.name) ORDER BY i.name)
      FROM commerce.products p JOIN inventory.items i ON i.id = p.item_id
      WHERE p.tenant_id = p_tenant AND NOT EXISTS (SELECT 1 FROM commerce.product_variants v WHERE v.item_id = i.id)), '[]'::json));
END;
$$;

-- Approve, hide or put back for review; optionally a public reply
CREATE OR REPLACE FUNCTION commerce.moderate_review(p_tenant UUID, p_id UUID, p_status TEXT, p_reply TEXT DEFAULT NULL)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_status NOT IN ('pending', 'published', 'hidden') THEN RAISE EXCEPTION 'Choose publish or hide'; END IF;
  IF char_length(p_reply) > 1500 THEN RAISE EXCEPTION 'Keep the reply under 1500 characters'; END IF;
  UPDATE commerce.reviews SET status = p_status, reply = CASE WHEN p_reply IS NULL THEN reply ELSE nullif(btrim(p_reply), '') END,
    moderated_by = auth.uid(), moderated_at = now(), updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Review not found'; END IF;
END;
$$;

-- A review typed in by staff (from a phone call, a card in the box...). Verified only when an order
-- number is given and that order contains the product.
CREATE OR REPLACE FUNCTION commerce.add_review(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_item UUID := commerce.review_item(nullif(p_data->>'item_id', '')::uuid);
  v_rating INT;
  v_name TEXT := commerce.clean(p_data->>'author_name', 81);
  v_order commerce.orders;
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_item IS NULL OR NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = v_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the product'; END IF;
  IF coalesce(p_data->>'rating', '') !~ '^[1-5]$' THEN RAISE EXCEPTION 'Pick a rating from 1 to 5 stars'; END IF;
  v_rating := (p_data->>'rating')::int;
  IF v_name IS NULL OR char_length(v_name) > 80 THEN RAISE EXCEPTION 'Enter who wrote it (up to 80 characters)'; END IF;
  IF char_length(p_data->>'title') > 120 OR char_length(p_data->>'body') > 3000 THEN RAISE EXCEPTION 'Keep the title under 120 and the review under 3000 characters'; END IF;
  IF coalesce(p_data->>'order_number', '') <> '' THEN
    IF p_data->>'order_number' !~ '^[0-9]{1,9}$' THEN RAISE EXCEPTION 'The order number is digits only'; END IF;
    SELECT * INTO v_order FROM commerce.orders WHERE tenant_id = p_tenant AND number = (p_data->>'order_number')::int;
    IF NOT FOUND THEN RAISE EXCEPTION 'No order with that number'; END IF;
  END IF;
  INSERT INTO commerce.reviews (tenant_id, item_id, order_id, rating, title, body, author_name, email, verified, source, status, created_by, moderated_by, moderated_at)
  VALUES (p_tenant, v_item, v_order.id, v_rating, nullif(btrim(p_data->>'title'), ''), nullif(btrim(p_data->>'body'), ''), v_name, v_order.email,
    v_order.id IS NOT NULL AND EXISTS (SELECT 1 FROM commerce.order_lines l WHERE l.order_id = v_order.id AND commerce.review_item(l.item_id) = v_item),
    'staff', 'published', auth.uid(), auth.uid(), now())
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

-- "Ask for a review now" for one order number (any channel, as long as there is an email)
CREATE OR REPLACE FUNCTION commerce.request_review_now(p_tenant UUID, p_order_number INT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE o commerce.orders; q commerce.review_requests;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO o FROM commerce.orders WHERE tenant_id = p_tenant AND number = p_order_number;
  IF NOT FOUND THEN RAISE EXCEPTION 'No order with that number'; END IF;
  IF o.email IS NULL OR o.email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'This order has no email address'; END IF;
  IF o.status IN ('cancelled', 'refunded') THEN RAISE EXCEPTION 'This order was cancelled or refunded'; END IF;
  IF coalesce(demo.is_demo_tenant(p_tenant), false) THEN RAISE EXCEPTION 'Demo companies never send email'; END IF;
  IF marketing.suppressed(p_tenant, o.email) THEN RAISE EXCEPTION 'This shopper unsubscribed from your emails'; END IF;
  INSERT INTO commerce.review_requests (tenant_id, order_id, email, name, send_after)
  VALUES (p_tenant, o.id, lower(o.email), left(o.customer_name, 120), now())
  ON CONFLICT (order_id) DO UPDATE SET send_after = now(), skipped = NULL
  RETURNING * INTO q;
  IF q.send_id IS NOT NULL THEN RAISE EXCEPTION 'A review request already went to this order'; END IF;
  PERFORM commerce.queue_review_email(q.id);
  RETURN json_build_object('email', o.email, 'link', accounting.app_url() || '/shop/review/' || q.token);
END;
$$;

-- =====================================================================================================
-- 3. Email A/B tests
-- =====================================================================================================

CREATE TABLE IF NOT EXISTS marketing.ab_tests (
  campaign_id UUID PRIMARY KEY REFERENCES marketing.campaigns(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  enabled BOOLEAN NOT NULL DEFAULT false,
  subject_b TEXT CHECK (char_length(subject_b) <= 200),
  preheader_b TEXT CHECK (char_length(preheader_b) <= 200),
  blocks_b JSONB CHECK (blocks_b IS NULL OR jsonb_typeof(blocks_b) = 'array'),
  test_percent INT NOT NULL DEFAULT 20 CHECK (test_percent BETWEEN 2 AND 100),
  wait_hours INT NOT NULL DEFAULT 4 CHECK (wait_hours BETWEEN 1 AND 72),
  metric TEXT NOT NULL DEFAULT 'open' CHECK (metric IN ('open', 'click')),
  stage TEXT NOT NULL DEFAULT 'ready' CHECK (stage IN ('ready', 'waiting', 'testing', 'done')),
  start_at TIMESTAMPTZ,
  decide_at TIMESTAMPTZ,
  decided_at TIMESTAMPTZ,
  winner TEXT CHECK (winner IN ('a', 'b')),
  test_size INT,
  rest_size INT,
  result JSONB,
  problem TEXT CHECK (char_length(problem) <= 300),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_ab_tests_due ON marketing.ab_tests (stage) WHERE stage IN ('waiting', 'testing');
ALTER TABLE marketing.ab_tests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON marketing.ab_tests FROM PUBLIC, anon, authenticated;

-- Opens and clicks per variant for the test group (sends made before the winner went out)
CREATE OR REPLACE FUNCTION marketing.ab_variant_stats(p_campaign UUID, p_before TIMESTAMPTZ)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(jsonb_object_agg(v, jsonb_build_object('people', people, 'sent', sent, 'opened', opened, 'clicked', clicked,
      'open_rate', CASE WHEN sent > 0 THEN round(opened * 100.0 / sent, 1) ELSE 0 END,
      'click_rate', CASE WHEN sent > 0 THEN round(clicked * 100.0 / sent, 1) ELSE 0 END)), '{}'::jsonb)
  FROM (SELECT s.variant AS v, count(*) AS people,
      count(*) FILTER (WHERE s.status IN ('sent', 'bounced')) AS sent,
      count(*) FILTER (WHERE s.opened_at IS NOT NULL) AS opened,
      count(*) FILTER (WHERE s.clicked_at IS NOT NULL) AS clicked
    FROM marketing.sends s
    WHERE s.campaign_id = p_campaign AND s.kind = 'campaign' AND s.variant IS NOT NULL AND (p_before IS NULL OR s.created_at < p_before)
    GROUP BY s.variant) x
$$;

CREATE OR REPLACE FUNCTION marketing.ab_get(p_tenant UUID, p_campaign UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE t marketing.ab_tests; c marketing.campaigns;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO c FROM marketing.campaigns WHERE id = p_campaign AND tenant_id = p_tenant AND channel = 'email';
  IF NOT FOUND THEN RAISE EXCEPTION 'Campaign not found'; END IF;
  SELECT * INTO t FROM marketing.ab_tests WHERE campaign_id = p_campaign;
  RETURN jsonb_build_object(
    'enabled', coalesce(t.enabled, false), 'subject_b', t.subject_b, 'preheader_b', t.preheader_b, 'blocks_b', t.blocks_b,
    'test_percent', coalesce(t.test_percent, 20), 'wait_hours', coalesce(t.wait_hours, 4), 'metric', coalesce(t.metric, 'open'),
    'stage', coalesce(t.stage, 'ready'), 'start_at', t.start_at, 'decide_at', t.decide_at, 'decided_at', t.decided_at, 'winner', t.winner,
    'test_size', t.test_size, 'rest_size', t.rest_size, 'problem', t.problem, 'campaign_status', c.status,
    'stats', coalesce(t.result, marketing.ab_variant_stats(p_campaign, coalesce(t.decided_at, now() + interval '1 second'))),
    'all', marketing.ab_variant_stats(p_campaign, NULL));
END;
$$;

-- p_data: { enabled, subject_b, preheader_b, blocks_b (null = same content as A), test_percent, wait_hours, metric }
CREATE OR REPLACE FUNCTION marketing.ab_save(p_tenant UUID, p_campaign UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c marketing.campaigns;
  t marketing.ab_tests;
  d JSONB := coalesce(p_data, '{}'::jsonb);
  v_blocks JSONB := CASE WHEN jsonb_typeof(d->'blocks_b') = 'array' THEN d->'blocks_b' END;
  v_subject TEXT := nullif(btrim(coalesce(d->>'subject_b', '')), '');
  v_pre TEXT := nullif(btrim(coalesce(d->>'preheader_b', '')), '');
  v_pct INT;
  v_hours INT;
  v_metric TEXT := coalesce(d->>'metric', 'open');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM marketing.campaigns WHERE id = p_campaign AND tenant_id = p_tenant AND channel = 'email' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Campaign not found'; END IF;
  SELECT * INTO t FROM marketing.ab_tests WHERE campaign_id = p_campaign;
  IF c.status <> 'draft' OR coalesce(t.stage, 'ready') NOT IN ('ready', 'waiting') THEN RAISE EXCEPTION 'The test has already started, so it can’t be changed'; END IF;
  IF coalesce(d->>'test_percent', '20') !~ '^[0-9]{1,3}$' OR coalesce(d->>'wait_hours', '4') !~ '^[0-9]{1,2}$' THEN RAISE EXCEPTION 'Enter whole numbers for the test size and wait'; END IF;
  v_pct := coalesce((d->>'test_percent')::int, 20);
  v_hours := coalesce((d->>'wait_hours')::int, 4);
  IF v_pct NOT BETWEEN 2 AND 100 THEN RAISE EXCEPTION 'The test group is 2 to 100 percent of the audience'; END IF;
  IF v_hours NOT BETWEEN 1 AND 72 THEN RAISE EXCEPTION 'Wait between 1 and 72 hours before picking the winner'; END IF;
  IF v_metric NOT IN ('open', 'click') THEN RAISE EXCEPTION 'Choose opens or clicks to pick the winner'; END IF;
  IF length(v_subject) > 200 OR length(v_pre) > 200 THEN RAISE EXCEPTION 'Keep the subject and preview line under 200 characters'; END IF;
  IF v_blocks IS NOT NULL THEN
    IF jsonb_array_length(v_blocks) = 0 THEN v_blocks := NULL; ELSE PERFORM marketing.check_blocks(v_blocks); END IF;
  END IF;
  INSERT INTO marketing.ab_tests (campaign_id, tenant_id, enabled, subject_b, preheader_b, blocks_b, test_percent, wait_hours, metric, updated_at)
  VALUES (p_campaign, p_tenant, coalesce((d->>'enabled')::boolean, false), v_subject, v_pre, v_blocks, v_pct, v_hours, v_metric, now())
  ON CONFLICT (campaign_id) DO UPDATE SET enabled = EXCLUDED.enabled, subject_b = EXCLUDED.subject_b, preheader_b = EXCLUDED.preheader_b,
    blocks_b = EXCLUDED.blocks_b, test_percent = EXCLUDED.test_percent, wait_hours = EXCLUDED.wait_hours, metric = EXCLUDED.metric,
    -- Turning the test off also takes back a test that was waiting to start
    stage = CASE WHEN EXCLUDED.enabled THEN marketing.ab_tests.stage ELSE 'ready' END,
    start_at = CASE WHEN EXCLUDED.enabled THEN marketing.ab_tests.start_at END, updated_at = now();
  RETURN marketing.ab_get(p_tenant, p_campaign);
END;
$$;

-- Like schedule_campaign, but the campaign stays a draft and the A/B job starts it at p_at
CREATE OR REPLACE FUNCTION marketing.ab_schedule(p_tenant UUID, p_campaign UUID, p_at TIMESTAMPTZ)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c marketing.campaigns; t marketing.ab_tests; v_at TIMESTAMPTZ := coalesce(p_at, now()); reach INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM marketing.campaigns WHERE id = p_campaign AND tenant_id = p_tenant AND channel = 'email' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Campaign not found'; END IF;
  SELECT * INTO t FROM marketing.ab_tests WHERE campaign_id = p_campaign FOR UPDATE;
  IF NOT coalesce(t.enabled, false) THEN RAISE EXCEPTION 'Turn on the A/B test first'; END IF;
  IF c.status <> 'draft' OR t.stage NOT IN ('ready', 'waiting') THEN RAISE EXCEPTION 'This campaign has already gone out'; END IF;
  IF c.subject IS NULL THEN RAISE EXCEPTION 'Add a subject line first'; END IF;
  IF jsonb_array_length(c.blocks) = 0 THEN RAISE EXCEPTION 'Add some content to the email first'; END IF;
  IF t.subject_b IS NULL AND t.blocks_b IS NULL AND t.preheader_b IS NULL THEN RAISE EXCEPTION 'Give version B a different subject or different content'; END IF;
  IF t.blocks_b IS NULL AND t.preheader_b IS NULL AND t.subject_b = c.subject THEN RAISE EXCEPTION 'Version B has the same subject as A. Change one of them.'; END IF;
  IF nullif(btrim(coalesce((SELECT physical_address FROM marketing.settings WHERE tenant_id = p_tenant), '')), '') IS NULL THEN
    RAISE EXCEPTION 'Add your company''s postal address in Marketing settings first. The law requires it in every marketing email.';
  END IF;
  PERFORM marketing.ready_to_send(p_tenant);
  IF v_at < now() - interval '5 minutes' THEN RAISE EXCEPTION 'Pick a time that hasn''t passed yet'; END IF;
  IF v_at > now() + interval '365 days' THEN RAISE EXCEPTION 'Pick a time within the next year'; END IF;
  SELECT count(*) INTO reach FROM marketing.audience_people(p_tenant, c.audience) WHERE NOT suppressed;
  IF reach < 4 THEN RAISE EXCEPTION 'An A/B test needs at least 4 people who can be emailed. Change who gets it, or turn the test off.'; END IF;
  UPDATE marketing.ab_tests SET stage = 'waiting', start_at = v_at, problem = NULL, updated_at = now() WHERE campaign_id = p_campaign;
  UPDATE marketing.campaigns SET problem = NULL, updated_at = now() WHERE id = p_campaign;
  RETURN json_build_object('scheduled_at', v_at, 'reach', reach,
    'test_size', CASE WHEN t.test_percent >= 100 THEN reach ELSE least(reach, greatest(2, ceil(reach * t.test_percent / 100.0)::int)) END);
END;
$$;

-- Take back a waiting test, or pick the winner now
CREATE OR REPLACE FUNCTION marketing.ab_action(p_tenant UUID, p_campaign UUID, p_action TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE t marketing.ab_tests;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO t FROM marketing.ab_tests WHERE campaign_id = p_campaign AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Campaign not found'; END IF;
  IF p_action = 'unschedule' THEN
    IF t.stage <> 'waiting' THEN RAISE EXCEPTION 'The test isn’t waiting to start'; END IF;
    UPDATE marketing.ab_tests SET stage = 'ready', start_at = NULL, updated_at = now() WHERE campaign_id = p_campaign;
  ELSIF p_action = 'decide_now' THEN
    IF t.stage <> 'testing' THEN RAISE EXCEPTION 'The test isn’t running'; END IF;
    UPDATE marketing.ab_tests SET decide_at = now(), updated_at = now() WHERE campaign_id = p_campaign;
    PERFORM marketing.ab_tick();
  ELSE
    RAISE EXCEPTION 'Unknown action';
  END IF;
  RETURN marketing.ab_get(p_tenant, p_campaign);
END;
$$;

-- Every minute: start due tests, and send the winner when the wait is over
CREATE OR REPLACE FUNCTION marketing.ab_tick()
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  t marketing.ab_tests;
  c marketing.campaigns;
  r RECORD;
  v_html TEXT; v_text TEXT; v_links JSONB;
  n_total INT; n_test INT; n INT;
  stats JSONB; ra NUMERIC; rb NUMERIC; v_winner TEXT;
  started INT := 0; decided INT := 0;
BEGIN
  FOR t IN SELECT * FROM marketing.ab_tests WHERE stage IN ('waiting', 'testing') AND enabled
      AND ((stage = 'waiting' AND start_at <= now()) OR (stage = 'testing' AND decide_at <= now()))
      FOR UPDATE SKIP LOCKED LOOP
    BEGIN
      SELECT * INTO c FROM marketing.campaigns WHERE id = t.campaign_id FOR UPDATE;
      v_html := NULL; v_text := NULL; v_links := NULL;
      IF t.blocks_b IS NOT NULL OR t.preheader_b IS NOT NULL THEN
        SELECT x.html, x.text_body, x.links INTO v_html, v_text, v_links
        FROM marketing.render_email(c.tenant_id, coalesce(t.subject_b, c.subject), coalesce(t.preheader_b, c.preheader), coalesce(t.blocks_b, c.blocks)) x;
      END IF;

      IF t.stage = 'waiting' THEN
        -- Someone scheduled or sent it the normal way meanwhile: the test steps aside
        IF c.status <> 'draft' THEN
          UPDATE marketing.ab_tests SET stage = 'ready', start_at = NULL, problem = 'The campaign was sent without the test' WHERE campaign_id = t.campaign_id;
          CONTINUE;
        END IF;
        IF coalesce(demo.is_demo_tenant(c.tenant_id), false) THEN
          UPDATE marketing.ab_tests SET stage = 'ready', start_at = NULL, problem = 'Demo companies never send email' WHERE campaign_id = t.campaign_id;
          CONTINUE;
        END IF;
        IF NOT accounting.email_connected() THEN
          UPDATE marketing.ab_tests SET problem = 'Waiting for email sending to be connected' WHERE campaign_id = t.campaign_id AND problem IS DISTINCT FROM 'Waiting for email sending to be connected';
          CONTINUE;
        END IF;
        IF nullif(btrim(coalesce((SELECT physical_address FROM marketing.settings WHERE tenant_id = c.tenant_id), '')), '') IS NULL THEN
          UPDATE marketing.ab_tests SET stage = 'ready', start_at = NULL, problem = 'Add your postal address in Marketing settings, then start the test again' WHERE campaign_id = t.campaign_id;
          CONTINUE;
        END IF;
        SELECT count(*) INTO n_total FROM marketing.audience_people(c.tenant_id, c.audience) WHERE NOT suppressed;
        n_test := CASE WHEN t.test_percent >= 100 THEN n_total ELSE least(n_total, greatest(2, ceil(n_total * t.test_percent / 100.0)::int)) END;
        INSERT INTO marketing.sends (tenant_id, kind, channel, campaign_id, address, name, contact_id, lead_id, fields, created_by, variant, subject, html, text_body, links)
        SELECT c.tenant_id, 'campaign', 'email', c.id, p.email, left(p.name, 200), p.contact_id, p.lead_id, p.fields, c.created_by,
          CASE WHEN p.n % 2 = 1 THEN 'a' ELSE 'b' END,
          CASE WHEN p.n % 2 = 0 THEN t.subject_b END,
          CASE WHEN p.n % 2 = 0 THEN v_html END, CASE WHEN p.n % 2 = 0 THEN v_text END, CASE WHEN p.n % 2 = 0 THEN v_links END
        FROM (SELECT a.*, row_number() OVER (ORDER BY random()) AS n FROM marketing.audience_people(c.tenant_id, c.audience) a WHERE NOT a.suppressed) p
        WHERE p.n <= n_test
        ON CONFLICT DO NOTHING;
        GET DIAGNOSTICS n = ROW_COUNT;
        UPDATE marketing.campaigns SET status = CASE WHEN n = 0 THEN 'sent' ELSE 'sending' END, started_at = now(), recipients = n,
          sent_at = CASE WHEN n = 0 THEN now() END, problem = CASE WHEN n = 0 THEN 'Nobody in the audience could be emailed' END, updated_at = now()
        WHERE id = c.id;
        UPDATE marketing.ab_tests SET stage = CASE WHEN n = 0 OR t.test_percent >= 100 THEN 'done' ELSE 'testing' END,
          decide_at = now() + t.wait_hours * interval '1 hour', test_size = n, rest_size = 0, problem = NULL, updated_at = now()
        WHERE campaign_id = t.campaign_id;
        started := started + 1;
      ELSE
        stats := marketing.ab_variant_stats(c.id, NULL);
        IF c.status = 'cancelled' THEN
          UPDATE marketing.ab_tests SET stage = 'done', decided_at = now(), result = stats, problem = 'The campaign was stopped before a winner was sent' WHERE campaign_id = t.campaign_id;
          CONTINUE;
        END IF;
        ra := coalesce((stats->'a'->>CASE WHEN t.metric = 'click' THEN 'click_rate' ELSE 'open_rate' END)::numeric, 0);
        rb := coalesce((stats->'b'->>CASE WHEN t.metric = 'click' THEN 'click_rate' ELSE 'open_rate' END)::numeric, 0);
        -- A tie keeps the original
        v_winner := CASE WHEN rb > ra THEN 'b' ELSE 'a' END;
        INSERT INTO marketing.sends (tenant_id, kind, channel, campaign_id, address, name, contact_id, lead_id, fields, created_by, variant, subject, html, text_body, links)
        SELECT c.tenant_id, 'campaign', 'email', c.id, p.email, left(p.name, 200), p.contact_id, p.lead_id, p.fields, c.created_by, v_winner,
          CASE WHEN v_winner = 'b' THEN t.subject_b END, CASE WHEN v_winner = 'b' THEN v_html END,
          CASE WHEN v_winner = 'b' THEN v_text END, CASE WHEN v_winner = 'b' THEN v_links END
        FROM marketing.audience_people(c.tenant_id, c.audience) p
        WHERE NOT p.suppressed
        ON CONFLICT DO NOTHING;
        GET DIAGNOSTICS n = ROW_COUNT;
        IF n > 0 THEN
          UPDATE marketing.campaigns SET status = 'sending', recipients = recipients + n, sent_at = NULL, updated_at = now() WHERE id = c.id;
        END IF;
        UPDATE marketing.ab_tests SET stage = 'done', winner = v_winner, decided_at = now(), rest_size = n, result = stats, updated_at = now()
        WHERE campaign_id = t.campaign_id;
        decided := decided + 1;
      END IF;
    EXCEPTION WHEN others THEN
      RAISE WARNING 'A/B test for campaign % skipped: %', t.campaign_id, SQLERRM;
    END;
  END LOOP;
  RETURN json_build_object('started', started, 'decided', decided);
END;
$$;

-- =====================================================================================================
-- 4. SMS through Twilio (bring your own account)
-- =====================================================================================================

CREATE TABLE IF NOT EXISTS marketing.sms_connections (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  mode TEXT NOT NULL DEFAULT 'test' CHECK (mode IN ('test', 'live')),
  account_sid TEXT CHECK (account_sid ~ '^AC[0-9a-fA-F]{32}$'),
  from_number TEXT CHECK (from_number ~ '^\+[1-9][0-9]{7,14}$'),
  messaging_service_sid TEXT CHECK (messaging_service_sid ~ '^MG[0-9a-fA-F]{32}$'),
  token_secret_id UUID,
  country_code TEXT CHECK (country_code ~ '^[1-9][0-9]{0,3}$'),
  currency TEXT NOT NULL DEFAULT 'USD' CHECK (currency ~ '^[A-Z]{3}$'),
  rate NUMERIC(12, 4) CHECK (rate >= 0),
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS marketing.sms_consents (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  phone TEXT NOT NULL CHECK (phone ~ '^\+[1-9][0-9]{7,14}$'),
  name TEXT CHECK (char_length(name) <= 200),
  status TEXT NOT NULL CHECK (status IN ('opted_in', 'opted_out')),
  source TEXT NOT NULL CHECK (char_length(source) <= 40),
  changed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  changed_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  PRIMARY KEY (tenant_id, phone)
);

CREATE TABLE IF NOT EXISTS marketing.sms_campaigns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 120),
  body TEXT NOT NULL CHECK (char_length(body) BETWEEN 1 AND 1000),
  tag_id UUID REFERENCES crm.tags(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'sending', 'sent')),
  mode TEXT CHECK (mode IN ('test', 'live')),
  launched_at TIMESTAMPTZ,
  finished_at TIMESTAMPTZ,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_sms_campaigns_tenant ON marketing.sms_campaigns (tenant_id, created_at DESC);

CREATE TABLE IF NOT EXISTS marketing.sms_messages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  campaign_id UUID NOT NULL REFERENCES marketing.sms_campaigns(id) ON DELETE CASCADE,
  phone TEXT NOT NULL,
  name TEXT,
  status TEXT NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'sending', 'sent', 'delivered', 'failed', 'skipped')),
  attempts INT NOT NULL DEFAULT 0,
  next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  locked_at TIMESTAMPTZ,
  provider_message_id TEXT,
  simulated BOOLEAN NOT NULL DEFAULT false,
  segments INT,
  error TEXT CHECK (char_length(error) <= 500),
  sent_at TIMESTAMPTZ,
  delivered_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (campaign_id, phone)
);
CREATE INDEX IF NOT EXISTS idx_sms_messages_queue ON marketing.sms_messages (next_attempt_at) WHERE status = 'queued';
CREATE INDEX IF NOT EXISTS idx_sms_messages_sending ON marketing.sms_messages (locked_at) WHERE status = 'sending';
CREATE UNIQUE INDEX IF NOT EXISTS idx_sms_messages_provider ON marketing.sms_messages (tenant_id, provider_message_id) WHERE provider_message_id IS NOT NULL;

-- Inbound message ids already handled, so Twilio's retries never repeat an opt-out
CREATE TABLE IF NOT EXISTS marketing.sms_events (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  external_id TEXT NOT NULL CHECK (char_length(external_id) <= 200),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, external_id)
);

ALTER TABLE marketing.sms_connections ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.sms_consents ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.sms_campaigns ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.sms_messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.sms_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON marketing.sms_connections, marketing.sms_consents, marketing.sms_campaigns, marketing.sms_messages, marketing.sms_events
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION marketing.sms_connections_secret_cleanup() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  DELETE FROM vault.secrets WHERE id = OLD.token_secret_id;
  RETURN OLD;
END;
$$;
DROP TRIGGER IF EXISTS sms_connections_secret_cleanup ON marketing.sms_connections;
CREATE TRIGGER sms_connections_secret_cleanup AFTER DELETE ON marketing.sms_connections
  FOR EACH ROW EXECUTE FUNCTION marketing.sms_connections_secret_cleanup();

CREATE OR REPLACE FUNCTION marketing.sms_cc(p_tenant UUID)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT country_code FROM marketing.sms_connections WHERE tenant_id = p_tenant $$;

-- The text as it goes out: {name} becomes the first name, and every message says how to stop
CREATE OR REPLACE FUNCTION marketing.sms_text(p_body TEXT, p_name TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT replace(btrim(p_body), '{name}', coalesce(nullif(split_part(btrim(coalesce(p_name, '')), ' ', 1), ''), 'there'))
    || CASE WHEN p_body ~* '\mstop\M' THEN '' ELSE E'\nReply STOP to opt out' END
$$;

-- Opted-in numbers, all of them or only CRM contacts with a tag
CREATE OR REPLACE FUNCTION marketing.sms_audience_rows(p_tenant UUID, p_tag UUID)
RETURNS TABLE (phone TEXT, name TEXT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT k.phone, coalesce(k.name, ct.name)
  FROM marketing.sms_consents k
  LEFT JOIN LATERAL (
    SELECT c.name FROM crm.contacts c
    WHERE c.tenant_id = p_tenant AND marketing.wa_phone(c.phone, marketing.sms_cc(p_tenant)) = k.phone
      AND (p_tag IS NULL OR p_tag = ANY (c.tags)) LIMIT 1) ct ON true
  WHERE k.tenant_id = p_tenant AND k.status = 'opted_in' AND (p_tag IS NULL OR ct.name IS NOT NULL);
$$;

CREATE OR REPLACE FUNCTION marketing.sms_overview(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c marketing.sms_connections; v_role TEXT := marketing.wa_member(p_tenant);
BEGIN
  SELECT * INTO c FROM marketing.sms_connections WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'role', v_role,
    'connection', jsonb_build_object('saved', c.tenant_id IS NOT NULL, 'mode', coalesce(c.mode, 'test'), 'account_sid', c.account_sid,
      'from_number', c.from_number, 'messaging_service_sid', c.messaging_service_sid, 'has_token', c.token_secret_id IS NOT NULL,
      'country_code', c.country_code, 'currency', coalesce(c.currency, 'USD'), 'rate', c.rate),
    'consent', (SELECT jsonb_build_object('opted_in', count(*) FILTER (WHERE status = 'opted_in'), 'opted_out', count(*) FILTER (WHERE status = 'opted_out'))
      FROM marketing.sms_consents WHERE tenant_id = p_tenant),
    'campaigns', coalesce((SELECT jsonb_agg(jsonb_build_object('id', k.id, 'name', k.name, 'body', k.body, 'tag_id', k.tag_id, 'status', k.status, 'mode', k.mode,
        'created_at', k.created_at, 'launched_at', k.launched_at, 'finished_at', k.finished_at, 'total', s.total, 'queued', s.queued, 'sent', s.sent,
        'delivered', s.delivered, 'failed', s.failed, 'skipped', s.skipped, 'segments', s.segments) ORDER BY k.created_at DESC)
      FROM marketing.sms_campaigns k
      CROSS JOIN LATERAL (SELECT count(*) AS total, count(*) FILTER (WHERE m.status IN ('queued', 'sending')) AS queued,
        count(*) FILTER (WHERE m.status IN ('sent', 'delivered')) AS sent, count(*) FILTER (WHERE m.status = 'delivered') AS delivered,
        count(*) FILTER (WHERE m.status = 'failed') AS failed, count(*) FILTER (WHERE m.status = 'skipped') AS skipped,
        coalesce(sum(m.segments), 0) AS segments FROM marketing.sms_messages m WHERE m.campaign_id = k.id) s
      WHERE k.tenant_id = p_tenant), '[]'::jsonb),
    'tags', coalesce((SELECT jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name) ORDER BY g.name) FROM crm.tags g WHERE g.tenant_id = p_tenant), '[]'::jsonb));
END;
$$;

-- Owners and admins. p_token: NULL keeps what is saved, '' removes it.
CREATE OR REPLACE FUNCTION marketing.sms_save_connection(p_tenant UUID, p_data JSONB, p_token TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  d JSONB := coalesce(p_data, '{}'::jsonb);
  v_mode TEXT := coalesce(d->>'mode', 'test');
  v_from TEXT := CASE WHEN nullif(btrim(d->>'from_number'), '') IS NULL THEN NULL ELSE marketing.wa_phone(d->>'from_number', NULL) END;
  v_rate NUMERIC;
  c marketing.sms_connections;
BEGIN
  IF marketing.wa_member(p_tenant) NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can change the SMS connection'; END IF;
  IF v_mode NOT IN ('test', 'live') THEN RAISE EXCEPTION 'Choose test or live'; END IF;
  IF nullif(btrim(d->>'account_sid'), '') !~ '^AC[0-9a-fA-F]{32}$' THEN RAISE EXCEPTION 'The Account SID starts with AC and has 32 more letters and digits'; END IF;
  IF nullif(btrim(d->>'from_number'), '') IS NOT NULL AND v_from IS NULL THEN RAISE EXCEPTION 'Write the sending number with its country code, like +14155550100'; END IF;
  IF nullif(btrim(d->>'messaging_service_sid'), '') !~ '^MG[0-9a-fA-F]{32}$' THEN RAISE EXCEPTION 'The Messaging Service SID starts with MG'; END IF;
  IF nullif(d->>'country_code', '') !~ '^[1-9][0-9]{0,3}$' THEN RAISE EXCEPTION 'The country calling code is 1 to 4 digits, like 1 or 44'; END IF;
  IF coalesce(upper(d->>'currency'), 'USD') !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Use a three letter currency code, like USD'; END IF;
  IF nullif(btrim(coalesce(d->>'rate', '')), '') !~ '^[0-9]{1,6}(\.[0-9]{1,4})?$' THEN RAISE EXCEPTION 'Enter the price per message as a number, like 0.0079'; END IF;
  v_rate := nullif(btrim(coalesce(d->>'rate', '')), '')::numeric;
  IF length(p_token) > 200 THEN RAISE EXCEPTION 'That auth token is too long'; END IF;

  INSERT INTO marketing.sms_connections (tenant_id, mode, account_sid, from_number, messaging_service_sid, country_code, currency, rate, updated_by, updated_at)
  VALUES (p_tenant, v_mode, nullif(btrim(d->>'account_sid'), ''), v_from, nullif(btrim(d->>'messaging_service_sid'), ''), nullif(d->>'country_code', ''),
    coalesce(upper(d->>'currency'), 'USD'), v_rate, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET mode = EXCLUDED.mode, account_sid = EXCLUDED.account_sid, from_number = EXCLUDED.from_number,
    messaging_service_sid = EXCLUDED.messaging_service_sid, country_code = EXCLUDED.country_code, currency = EXCLUDED.currency,
    rate = EXCLUDED.rate, updated_by = EXCLUDED.updated_by, updated_at = now()
  RETURNING * INTO c;

  IF p_token = '' AND c.token_secret_id IS NOT NULL THEN
    UPDATE marketing.sms_connections SET token_secret_id = NULL WHERE tenant_id = p_tenant;
    DELETE FROM vault.secrets WHERE id = c.token_secret_id;
  ELSIF coalesce(p_token, '') <> '' THEN
    IF c.token_secret_id IS NOT NULL THEN PERFORM vault.update_secret(c.token_secret_id, p_token);
    ELSE UPDATE marketing.sms_connections SET token_secret_id = vault.create_secret(p_token, 'sms_twilio_token_' || p_tenant, 'Twilio auth token for SMS campaigns') WHERE tenant_id = p_tenant;
    END IF;
  END IF;

  SELECT * INTO c FROM marketing.sms_connections WHERE tenant_id = p_tenant;
  IF c.mode = 'live' AND (c.account_sid IS NULL OR c.token_secret_id IS NULL OR (c.from_number IS NULL AND c.messaging_service_sid IS NULL)) THEN
    RAISE EXCEPTION 'To send real texts, fill in the Account SID, the auth token, and a sending number or Messaging Service SID';
  END IF;
  RETURN jsonb_build_object('mode', c.mode);
END;
$$;

CREATE OR REPLACE FUNCTION marketing.sms_set_consent(p_tenant UUID, p_phone TEXT, p_status TEXT, p_name TEXT DEFAULT NULL, p_source TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_phone TEXT := marketing.wa_phone(p_phone, marketing.sms_cc(p_tenant)); old TEXT; v_role TEXT := marketing.wa_member(p_tenant);
BEGIN
  IF v_role = 'viewer' THEN RAISE EXCEPTION 'Your role can only view this company'; END IF;
  IF v_phone IS NULL THEN RAISE EXCEPTION 'That phone number isn’t valid. Include the country code, like +1 415 555 0100.'; END IF;
  IF p_status NOT IN ('opted_in', 'opted_out') THEN RAISE EXCEPTION 'Choose opted in or opted out'; END IF;
  SELECT status INTO old FROM marketing.sms_consents WHERE tenant_id = p_tenant AND phone = v_phone;
  IF old = 'opted_out' AND p_status = 'opted_in' AND v_role NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'This number opted out. Only an owner or admin can record that they agreed again.';
  END IF;
  INSERT INTO marketing.sms_consents (tenant_id, phone, name, status, source, changed_at, changed_by)
  VALUES (p_tenant, v_phone, left(nullif(btrim(p_name), ''), 200), p_status,
    left(CASE WHEN old = 'opted_out' AND p_status = 'opted_in' THEN 'manual-reconfirmed' ELSE coalesce(nullif(btrim(p_source), ''), 'manual') END, 40), now(), auth.uid())
  ON CONFLICT (tenant_id, phone) DO UPDATE SET status = EXCLUDED.status, source = EXCLUDED.source, changed_at = now(), changed_by = auth.uid(),
    name = coalesce(EXCLUDED.name, marketing.sms_consents.name);
  RETURN jsonb_build_object('phone', v_phone, 'status', p_status);
END;
$$;

-- Import: [{phone, name}] of people who agreed to texts. Never undoes an opt-out.
CREATE OR REPLACE FUNCTION marketing.sms_import_consents(p_tenant UUID, p_rows JSONB, p_source TEXT DEFAULT 'import')
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r JSONB; v_phone TEXT; old TEXT; created INT := 0; kept INT := 0; invalid INT := 0;
  v_source TEXT := left(coalesce(nullif(btrim(p_source), ''), 'import'), 40);
BEGIN
  PERFORM marketing.wa_editor(p_tenant);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) > 10000 THEN RAISE EXCEPTION 'Send up to 10,000 rows at a time'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    v_phone := marketing.wa_phone(r->>'phone', marketing.sms_cc(p_tenant));
    IF v_phone IS NULL THEN invalid := invalid + 1; CONTINUE; END IF;
    SELECT status INTO old FROM marketing.sms_consents WHERE tenant_id = p_tenant AND phone = v_phone;
    IF old = 'opted_out' THEN kept := kept + 1; CONTINUE; END IF;
    INSERT INTO marketing.sms_consents (tenant_id, phone, name, status, source, changed_by)
    VALUES (p_tenant, v_phone, left(nullif(btrim(r->>'name'), ''), 200), 'opted_in', v_source, auth.uid())
    ON CONFLICT (tenant_id, phone) DO UPDATE SET name = coalesce(EXCLUDED.name, marketing.sms_consents.name);
    created := created + 1;
  END LOOP;
  RETURN jsonb_build_object('saved', created, 'invalid', invalid, 'opt_outs_kept', kept);
END;
$$;

CREATE OR REPLACE FUNCTION marketing.sms_list_consents(p_tenant UUID, p_status TEXT DEFAULT NULL, p_search TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE digits TEXT := regexp_replace(coalesce(p_search, ''), '[^0-9]', '', 'g');
BEGIN
  PERFORM marketing.wa_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(to_jsonb(x) - 'tenant_id' - 'changed_by' ORDER BY x.changed_at DESC) FROM (
    SELECT * FROM marketing.sms_consents k WHERE k.tenant_id = p_tenant AND (p_status IS NULL OR k.status = p_status)
      AND (coalesce(p_search, '') = '' OR (digits <> '' AND k.phone LIKE '%' || digits || '%') OR k.name ILIKE '%' || p_search || '%')
    ORDER BY k.changed_at DESC LIMIT 500) x), '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION marketing.sms_audience(p_tenant UUID, p_tag UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE n INT; c marketing.sms_connections;
BEGIN
  PERFORM marketing.wa_member(p_tenant);
  SELECT count(*) INTO n FROM marketing.sms_audience_rows(p_tenant, p_tag);
  SELECT * INTO c FROM marketing.sms_connections WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object('opted_in', n, 'rate', c.rate, 'currency', coalesce(c.currency, 'USD'),
    'estimate', CASE WHEN c.rate IS NULL THEN NULL ELSE round(c.rate * n, 2) END);
END;
$$;

CREATE OR REPLACE FUNCTION marketing.sms_save_campaign(p_tenant UUID, p_id UUID, p_name TEXT, p_body TEXT, p_tag UUID DEFAULT NULL)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_id UUID;
BEGIN
  PERFORM marketing.wa_editor(p_tenant);
  IF char_length(btrim(coalesce(p_name, ''))) NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'Give the campaign a name'; END IF;
  IF char_length(btrim(coalesce(p_body, ''))) NOT BETWEEN 1 AND 1000 THEN RAISE EXCEPTION 'Write the message (up to 1000 characters)'; END IF;
  IF p_tag IS NOT NULL AND NOT EXISTS (SELECT 1 FROM crm.tags WHERE id = p_tag AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM marketing.sms_campaigns WHERE tenant_id = p_tenant) >= 2000 THEN RAISE EXCEPTION 'You have 2000 text campaigns. Delete old drafts to make room.'; END IF;
    INSERT INTO marketing.sms_campaigns (tenant_id, name, body, tag_id, created_by) VALUES (p_tenant, btrim(p_name), btrim(p_body), p_tag, auth.uid()) RETURNING id INTO v_id;
  ELSE
    UPDATE marketing.sms_campaigns SET name = btrim(p_name), body = btrim(p_body), tag_id = p_tag
    WHERE id = p_id AND tenant_id = p_tenant AND status = 'draft' RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Only a draft can be changed'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION marketing.sms_delete_campaign(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM marketing.wa_editor(p_tenant);
  DELETE FROM marketing.sms_campaigns WHERE id = p_id AND tenant_id = p_tenant AND status = 'draft';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only a draft campaign can be removed'; END IF;
END;
$$;

-- Queues one text per opted-in number. Only one call can win the draft -> sending change.
CREATE OR REPLACE FUNCTION marketing.sms_launch_campaign(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE k marketing.sms_campaigns; n INT; v_mode TEXT;
BEGIN
  PERFORM marketing.wa_editor(p_tenant);
  v_mode := coalesce((SELECT mode FROM marketing.sms_connections WHERE tenant_id = p_tenant), 'test');
  -- Demo companies only ever simulate
  IF coalesce(demo.is_demo_tenant(p_tenant), false) THEN v_mode := 'test'; END IF;
  UPDATE marketing.sms_campaigns SET status = 'sending', launched_at = now(), mode = v_mode
  WHERE id = p_id AND tenant_id = p_tenant AND status = 'draft' RETURNING * INTO k;
  IF NOT FOUND THEN RAISE EXCEPTION 'This campaign has already been sent'; END IF;
  INSERT INTO marketing.sms_messages (tenant_id, campaign_id, phone, name)
  SELECT p_tenant, k.id, a.phone, a.name FROM marketing.sms_audience_rows(p_tenant, k.tag_id) a ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 THEN RAISE EXCEPTION 'No opted-in numbers match this audience'; END IF;
  RETURN jsonb_build_object('queued', n, 'mode', v_mode);
END;
$$;

CREATE OR REPLACE FUNCTION marketing.sms_campaign(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE k marketing.sms_campaigns;
BEGIN
  PERFORM marketing.wa_member(p_tenant);
  SELECT * INTO k FROM marketing.sms_campaigns WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object('campaign', to_jsonb(k) - 'tenant_id', 'preview', marketing.sms_text(k.body, 'Sam Smith'),
    'messages', coalesce((SELECT jsonb_agg(jsonb_build_object('phone', m.phone, 'name', m.name, 'status', m.status, 'error', m.error,
        'simulated', m.simulated, 'segments', m.segments, 'sent_at', m.sent_at, 'delivered_at', m.delivered_at) ORDER BY m.created_at, m.phone)
      FROM (SELECT * FROM marketing.sms_messages WHERE campaign_id = k.id ORDER BY created_at, phone LIMIT 300) m), '[]'::jsonb));
END;
$$;

CREATE OR REPLACE FUNCTION marketing.sms_can_send(p_tenant UUID)
RETURNS BOOLEAN LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM marketing.wa_member(p_tenant);
  RETURN EXISTS (SELECT 1 FROM marketing.sms_messages WHERE tenant_id = p_tenant AND status IN ('queued', 'sending'));
END;
$$;

CREATE OR REPLACE FUNCTION marketing.sms_finish_campaigns()
RETURNS VOID LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  UPDATE marketing.sms_campaigns k SET status = 'sent', finished_at = now()
  WHERE k.status = 'sending' AND NOT EXISTS (SELECT 1 FROM marketing.sms_messages m WHERE m.campaign_id = k.id AND m.status IN ('queued', 'sending'));
$$;

-- ---------------------------------------------------------------- Server only (needs the server key)

-- Claims due texts, re-checking consent just before sending. Hands out the Twilio auth token from Vault.
CREATE OR REPLACE FUNCTION marketing.sms_srv_claim(p_key TEXT, p_tenant UUID DEFAULT NULL, p_limit INT DEFAULT 20)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE ids UUID[];
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  UPDATE marketing.sms_messages SET status = 'failed', locked_at = NULL, error = 'Sending stopped part way; not retried to avoid a duplicate'
  WHERE status = 'sending' AND locked_at < now() - interval '5 minutes' AND (p_tenant IS NULL OR tenant_id = p_tenant);

  WITH due AS (
    SELECT id FROM marketing.sms_messages
    WHERE status = 'queued' AND next_attempt_at <= now() AND (p_tenant IS NULL OR tenant_id = p_tenant)
    ORDER BY created_at LIMIT least(greatest(coalesce(p_limit, 20), 1), 50)
    FOR UPDATE SKIP LOCKED
  ), claimed AS (
    UPDATE marketing.sms_messages m SET status = 'sending', locked_at = now(), attempts = m.attempts + 1
    FROM due WHERE m.id = due.id RETURNING m.id
  )
  SELECT array_agg(id) INTO ids FROM claimed;
  IF ids IS NULL THEN RETURN '[]'::jsonb; END IF;

  UPDATE marketing.sms_messages m SET status = 'skipped', locked_at = NULL, error = 'No longer opted in'
  WHERE m.id = ANY (ids) AND NOT EXISTS (SELECT 1 FROM marketing.sms_consents k WHERE k.tenant_id = m.tenant_id AND k.phone = m.phone AND k.status = 'opted_in');
  PERFORM marketing.sms_finish_campaigns();

  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object(
      'id', m.id, 'tenant_id', m.tenant_id, 'to', m.phone, 'body', marketing.sms_text(k.body, m.name),
      'mode', coalesce(k.mode, 'test'), 'account_sid', c.account_sid, 'from', c.from_number, 'messaging_service_sid', c.messaging_service_sid,
      'token', CASE WHEN k.mode = 'live' THEN (SELECT s.decrypted_secret FROM vault.decrypted_secrets s WHERE s.id = c.token_secret_id) END))
    FROM marketing.sms_messages m
    JOIN marketing.sms_campaigns k ON k.id = m.campaign_id
    LEFT JOIN marketing.sms_connections c ON c.tenant_id = m.tenant_id
    WHERE m.id = ANY (ids) AND m.status = 'sending'), '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION marketing.sms_srv_result(p_key TEXT, p_id UUID, p_sid TEXT, p_simulated BOOLEAN, p_segments INT DEFAULT NULL, p_error TEXT DEFAULT NULL, p_retryable BOOLEAN DEFAULT false)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE m marketing.sms_messages; v_status TEXT;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO m FROM marketing.sms_messages WHERE id = p_id AND status = 'sending' FOR UPDATE;
  IF NOT FOUND THEN RETURN 'ignored'; END IF;
  IF p_error IS NULL AND coalesce(p_sid, '') <> '' THEN
    v_status := CASE WHEN p_simulated THEN 'delivered' ELSE 'sent' END;
    UPDATE marketing.sms_messages SET status = v_status, provider_message_id = left(p_sid, 200), simulated = coalesce(p_simulated, false),
      segments = greatest(least(p_segments, 20), 1), sent_at = now(), delivered_at = CASE WHEN p_simulated THEN now() END, locked_at = NULL, error = NULL
    WHERE id = p_id;
  ELSE
    v_status := CASE WHEN p_retryable AND m.attempts < 3 THEN 'queued' ELSE 'failed' END;
    UPDATE marketing.sms_messages SET status = v_status, locked_at = NULL, error = left(coalesce(p_error, 'Twilio gave no message id'), 500),
      next_attempt_at = now() + interval '30 seconds' * power(2, greatest(m.attempts - 1, 0))
    WHERE id = p_id;
  END IF;
  PERFORM marketing.sms_finish_campaigns();
  RETURN v_status;
END;
$$;

-- For the webhook route: the auth token that signs Twilio's requests
CREATE OR REPLACE FUNCTION marketing.sms_srv_webhook_context(p_key TEXT, p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c marketing.sms_connections;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO c FROM marketing.sms_connections WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('account_sid', c.account_sid, 'token', (SELECT s.decrypted_secret FROM vault.decrypted_secrets s WHERE s.id = c.token_secret_id));
END;
$$;

-- A verified Twilio callback: delivery status for a sent text, or an inbound reply (STOP opts out,
-- START opts back in, as Twilio's own opt-out handling does)
CREATE OR REPLACE FUNCTION marketing.sms_srv_webhook(p_key TEXT, p_tenant UUID, p_params JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_sid TEXT := coalesce(p_params->>'MessageSid', p_params->>'SmsSid', '');
  v_status TEXT := lower(coalesce(p_params->>'MessageStatus', p_params->>'SmsStatus', ''));
  v_body TEXT := lower(btrim(coalesce(p_params->>'Body', '')));
  v_phone TEXT := marketing.wa_phone(p_params->>'From', NULL);
  v_acct TEXT := (SELECT account_sid FROM marketing.sms_connections WHERE tenant_id = p_tenant);
  n INT;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  IF v_acct IS NULL OR p_params->>'AccountSid' IS DISTINCT FROM v_acct THEN RETURN jsonb_build_object('handled', 'ignored'); END IF;

  IF v_status IN ('delivered', 'undelivered', 'failed') AND v_sid <> '' AND p_params->>'Body' IS NULL THEN
    IF v_status = 'delivered' THEN
      UPDATE marketing.sms_messages SET status = 'delivered', delivered_at = now() WHERE tenant_id = p_tenant AND provider_message_id = v_sid AND status = 'sent';
    ELSE
      UPDATE marketing.sms_messages SET status = 'failed',
        error = left('Twilio could not deliver it' || coalesce(' (error ' || nullif(p_params->>'ErrorCode', '') || ')', ''), 500)
      WHERE tenant_id = p_tenant AND provider_message_id = v_sid AND status = 'sent';
    END IF;
    RETURN jsonb_build_object('handled', 'status');
  END IF;

  IF p_params->>'Body' IS NOT NULL AND v_phone IS NOT NULL AND v_sid <> '' THEN
    INSERT INTO marketing.sms_events (tenant_id, external_id) VALUES (p_tenant, left(v_sid, 200)) ON CONFLICT DO NOTHING;
    GET DIAGNOSTICS n = ROW_COUNT;
    IF n = 0 THEN RETURN jsonb_build_object('handled', 'repeat'); END IF;
    IF marketing.wa_is_stop(v_body) OR v_body IN ('stopall', 'revoke', 'optout', 'opt out') THEN
      INSERT INTO marketing.sms_consents (tenant_id, phone, status, source) VALUES (p_tenant, v_phone, 'opted_out', 'sms-stop')
      ON CONFLICT (tenant_id, phone) DO UPDATE SET status = 'opted_out', source = 'sms-stop', changed_at = now(), changed_by = NULL;
      RETURN jsonb_build_object('handled', 'opt_out');
    ELSIF v_body IN ('start', 'unstop', 'yes') THEN
      -- Only a number that had opted out before can opt back in this way
      UPDATE marketing.sms_consents SET status = 'opted_in', source = 'sms-start', changed_at = now(), changed_by = NULL
      WHERE tenant_id = p_tenant AND phone = v_phone AND status = 'opted_out';
      RETURN jsonb_build_object('handled', 'opt_in');
    END IF;
    RETURN jsonb_build_object('handled', 'reply');
  END IF;
  RETURN jsonb_build_object('handled', 'ignored');
END;
$$;

CREATE OR REPLACE FUNCTION marketing.sms_kick()
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE k TEXT := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL OR NOT EXISTS (
    SELECT 1 FROM marketing.sms_messages WHERE (status = 'queued' AND next_attempt_at <= now()) OR (status = 'sending' AND locked_at < now() - interval '5 minutes')
  ) THEN RETURN false; END IF;
  PERFORM net.http_post(url := accounting.app_url() || '/api/sms/send',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END;
$$;

-- =====================================================================================================
-- Cron
-- =====================================================================================================

-- One job for the shop and A/B work (each part is cheap when there is nothing to do), one for SMS
CREATE OR REPLACE FUNCTION marketing.growth_cron()
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM marketing.ab_tick();
  -- The shop part runs every 5 minutes
  IF extract(minute FROM now())::int % 5 = 0 THEN PERFORM commerce.growth_tick(); END IF;
END;
$$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'marketing-growth') THEN PERFORM cron.unschedule('marketing-growth'); END IF;
  PERFORM cron.schedule('marketing-growth', '* * * * *', 'SELECT marketing.growth_cron()');
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'marketing-sms') THEN PERFORM cron.unschedule('marketing-sms'); END IF;
  PERFORM cron.schedule('marketing-sms', '* * * * *', 'SELECT marketing.sms_kick()');
END $$;

-- =====================================================================================================
-- Grants
-- =====================================================================================================

-- Internal helpers: nobody calls these directly
REVOKE ALL ON FUNCTION commerce.review_item(UUID), commerce.growth_row(UUID), commerce.growth_email(UUID, TEXT, TEXT, TEXT, TEXT),
  commerce.growth_on_order(), commerce.queue_review_email(UUID), commerce.growth_tick(), commerce.growth_settings_json(UUID),
  marketing.ab_variant_stats(UUID, TIMESTAMPTZ), marketing.ab_tick(), marketing.growth_cron(),
  marketing.sms_connections_secret_cleanup(), marketing.sms_cc(UUID), marketing.sms_text(TEXT, TEXT), marketing.sms_audience_rows(UUID, UUID),
  marketing.sms_finish_campaigns(), marketing.sms_kick()
  FROM PUBLIC, anon, authenticated;

-- Signed-in pages
REVOKE ALL ON FUNCTION commerce.save_growth_settings(UUID, JSONB), commerce.abandoned_overview(UUID, TEXT), commerce.list_reviews(UUID, TEXT),
  commerce.moderate_review(UUID, UUID, TEXT, TEXT), commerce.add_review(UUID, JSONB), commerce.request_review_now(UUID, INT),
  marketing.ab_get(UUID, UUID), marketing.ab_save(UUID, UUID, JSONB), marketing.ab_schedule(UUID, UUID, TIMESTAMPTZ), marketing.ab_action(UUID, UUID, TEXT),
  marketing.sms_overview(UUID), marketing.sms_save_connection(UUID, JSONB, TEXT), marketing.sms_set_consent(UUID, TEXT, TEXT, TEXT, TEXT),
  marketing.sms_import_consents(UUID, JSONB, TEXT), marketing.sms_list_consents(UUID, TEXT, TEXT), marketing.sms_audience(UUID, UUID),
  marketing.sms_save_campaign(UUID, UUID, TEXT, TEXT, UUID), marketing.sms_delete_campaign(UUID, UUID), marketing.sms_launch_campaign(UUID, UUID),
  marketing.sms_campaign(UUID, UUID), marketing.sms_can_send(UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.save_growth_settings(UUID, JSONB), commerce.abandoned_overview(UUID, TEXT), commerce.list_reviews(UUID, TEXT),
  commerce.moderate_review(UUID, UUID, TEXT, TEXT), commerce.add_review(UUID, JSONB), commerce.request_review_now(UUID, INT),
  marketing.ab_get(UUID, UUID), marketing.ab_save(UUID, UUID, JSONB), marketing.ab_schedule(UUID, UUID, TIMESTAMPTZ), marketing.ab_action(UUID, UUID, TEXT),
  marketing.sms_overview(UUID), marketing.sms_save_connection(UUID, JSONB, TEXT), marketing.sms_set_consent(UUID, TEXT, TEXT, TEXT, TEXT),
  marketing.sms_import_consents(UUID, JSONB, TEXT), marketing.sms_list_consents(UUID, TEXT, TEXT), marketing.sms_audience(UUID, UUID),
  marketing.sms_save_campaign(UUID, UUID, TEXT, TEXT, UUID), marketing.sms_delete_campaign(UUID, UUID), marketing.sms_launch_campaign(UUID, UUID),
  marketing.sms_campaign(UUID, UUID), marketing.sms_can_send(UUID)
  TO authenticated;

-- Public storefront and review page, like shop_info and shop_checkout
REVOKE ALL ON FUNCTION commerce.shop_save_cart(TEXT, JSONB), commerce.shop_restore_cart(TEXT, TEXT), commerce.shop_reviews(TEXT),
  commerce.review_form(TEXT), commerce.review_submit(TEXT, JSONB) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_save_cart(TEXT, JSONB), commerce.shop_restore_cart(TEXT, TEXT), commerce.shop_reviews(TEXT),
  commerce.review_form(TEXT), commerce.review_submit(TEXT, JSONB) TO anon, authenticated;

-- Server functions check the server key themselves; our API routes call them with the anon key
REVOKE ALL ON FUNCTION marketing.sms_srv_claim(TEXT, UUID, INT), marketing.sms_srv_result(TEXT, UUID, TEXT, BOOLEAN, INT, TEXT, BOOLEAN),
  marketing.sms_srv_webhook_context(TEXT, UUID), marketing.sms_srv_webhook(TEXT, UUID, JSONB) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION marketing.sms_srv_claim(TEXT, UUID, INT), marketing.sms_srv_result(TEXT, UUID, TEXT, BOOLEAN, INT, TEXT, BOOLEAN),
  marketing.sms_srv_webhook_context(TEXT, UUID), marketing.sms_srv_webhook(TEXT, UUID, JSONB) TO anon, service_role;

NOTIFY pgrst, 'reload schema';
