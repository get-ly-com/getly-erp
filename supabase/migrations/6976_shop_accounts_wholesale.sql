-- 6976 Shopper accounts and wholesale (Shopify gaps).
-- Accounts: passwordless. The shopper asks for a sign-in link by email; the link swaps for a 30-day
-- session token. Only hashes of tokens are stored. An account shows the shopper's orders (matched by
-- email), their last address, and a reorder list.
-- Wholesale: a price list gives a customer group (revenue.customer_groups) a percent off. It is kept as
-- a private discount code whose email allow-list is the group's members; checkout already enforces that
-- list (commerce.discount_rules_check), so checkout pricing is unchanged. Signed-in trade shoppers get
-- the code applied for them.

-- ---------------------------------------------------------------- accounts

CREATE TABLE IF NOT EXISTS commerce.shop_login_links (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  email text NOT NULL,
  token_hash text NOT NULL UNIQUE,
  expires_at timestamptz NOT NULL,
  used_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS shop_login_links_email_idx ON commerce.shop_login_links (tenant_id, email, created_at DESC);

CREATE TABLE IF NOT EXISTS commerce.shop_sessions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  email text NOT NULL,
  token_hash text NOT NULL UNIQUE,
  expires_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  last_seen timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS shop_sessions_email_idx ON commerce.shop_sessions (tenant_id, email);

ALTER TABLE commerce.shop_login_links ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.shop_sessions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON commerce.shop_login_links, commerce.shop_sessions FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION commerce.shop_token_hash(p_token text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT encode(extensions.digest(coalesce(p_token, ''), 'sha256'), 'hex')
$$;
REVOKE ALL ON FUNCTION commerce.shop_token_hash(text) FROM PUBLIC, anon, authenticated;

-- The signed-in shopper for a session token, or NULL. Slides the expiry on use.
CREATE OR REPLACE FUNCTION commerce.shop_session_email(p_tenant uuid, p_session text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_email text;
BEGIN
  IF coalesce(p_session, '') !~ '^[0-9a-f]{64}$' THEN RETURN NULL; END IF;
  UPDATE commerce.shop_sessions SET last_seen = now(), expires_at = greatest(expires_at, now() + interval '30 days')
    WHERE tenant_id = p_tenant AND token_hash = commerce.shop_token_hash(p_session) AND expires_at > now()
    RETURNING email INTO v_email;
  RETURN v_email;
END $$;
REVOKE ALL ON FUNCTION commerce.shop_session_email(uuid, text) FROM PUBLIC, anon, authenticated;

-- Ask for a sign-in link. Always answers the same way, so it can't be used to find out who shops here.
CREATE OR REPLACE FUNCTION commerce.shop_account_request(p_slug text, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  s commerce.settings; v_email text := lower(commerce.clean(p_data->>'email', 255)); v_token text; v_link text; v_shop text;
  v_body text; v_name text;
  v_ok jsonb := jsonb_build_object('ok', true, 'message', 'If you have shopped with us, a sign-in link is on its way. It works for 30 minutes.');
BEGIN
  s := commerce.sf_shop(p_slug);
  IF coalesce(btrim(p_data->>'website'), '') <> '' THEN RETURN v_ok; END IF;
  IF v_email IS NULL OR char_length(v_email) > 254 OR v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
    RAISE EXCEPTION 'Enter a valid email address';
  END IF;
  -- Limits: 3 links per email per 15 minutes, 60 per shop per hour
  IF (SELECT count(*) FROM commerce.shop_login_links WHERE tenant_id = s.tenant_id AND email = v_email AND created_at > now() - interval '15 minutes') >= 3
     OR (SELECT count(*) FROM commerce.shop_login_links WHERE tenant_id = s.tenant_id AND created_at > now() - interval '1 hour') >= 60 THEN
    RETURN v_ok;
  END IF;
  SELECT customer_name INTO v_name FROM commerce.orders
    WHERE tenant_id = s.tenant_id AND lower(email) = v_email AND status <> 'cancelled' ORDER BY created_at DESC LIMIT 1;
  IF NOT FOUND THEN RETURN v_ok; END IF;

  v_token := encode(extensions.gen_random_bytes(32), 'hex');
  INSERT INTO commerce.shop_login_links (tenant_id, email, token_hash, expires_at)
    VALUES (s.tenant_id, v_email, commerce.shop_token_hash(v_token), now() + interval '30 minutes');
  v_link := accounting.app_url() || '/shop/' || s.slug || '/account?t=' || v_token;
  v_shop := coalesce(nullif(btrim(s.shop_name), ''), marketing.company_name(s.tenant_id), 'Our shop');
  v_body := marketing.notice_para('Hi ' || coalesce(nullif(split_part(btrim(coalesce(v_name, '')), ' ', 1), ''), 'there') || ',')
    || marketing.notice_para('Use the button below to sign in to your account at ' || v_shop || '. The link works once, for 30 minutes.')
    || marketing.notice_para('If you did not ask for this, you can ignore this email.');
  INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
    VALUES (s.tenant_id, 'transactional', 'email', v_email, left(v_name, 120), left('Sign in to ' || v_shop, 200),
      'Sign in to your account at ' || v_shop || ': ' || v_link || E'\n\nThe link works once, for 30 minutes. If you did not ask for this, ignore this email.',
      marketing.notice_email_html(s.brand_color, s.logo_url, 'Sign in', v_body, 'Sign in', v_link,
        marketing.esc(v_shop) || coalesce('<br>' || marketing.esc(nullif(btrim(s.contact_email), '')), '')),
      NULL);
  RETURN v_ok;
END $$;

-- Swap a sign-in link for a session token
CREATE OR REPLACE FUNCTION commerce.shop_account_login(p_slug text, p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s commerce.settings; l commerce.shop_login_links; v_session text;
BEGIN
  s := commerce.sf_shop(p_slug);
  IF coalesce(p_token, '') !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'This sign-in link is not valid. Ask for a new one.'; END IF;
  UPDATE commerce.shop_login_links SET used_at = now()
    WHERE tenant_id = s.tenant_id AND token_hash = commerce.shop_token_hash(p_token) AND used_at IS NULL AND expires_at > now()
    RETURNING * INTO l;
  IF NOT FOUND THEN RAISE EXCEPTION 'This sign-in link has expired or was already used. Ask for a new one.'; END IF;
  v_session := encode(extensions.gen_random_bytes(32), 'hex');
  INSERT INTO commerce.shop_sessions (tenant_id, email, token_hash, expires_at)
    VALUES (s.tenant_id, l.email, commerce.shop_token_hash(v_session), now() + interval '30 days');
  DELETE FROM commerce.shop_sessions WHERE tenant_id = s.tenant_id AND expires_at < now();
  RETURN jsonb_build_object('session', v_session, 'email', l.email);
END $$;

CREATE OR REPLACE FUNCTION commerce.shop_account_logout(p_slug text, p_session text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s commerce.settings;
BEGIN
  s := commerce.sf_shop(p_slug);
  DELETE FROM commerce.shop_sessions WHERE tenant_id = s.tenant_id AND token_hash = commerce.shop_token_hash(coalesce(p_session, ''));
  RETURN jsonb_build_object('ok', true);
END $$;

-- ---------------------------------------------------------------- wholesale

CREATE TABLE IF NOT EXISTS commerce.wholesale_lists (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 80),
  group_id uuid NOT NULL REFERENCES revenue.customer_groups(id) ON DELETE CASCADE,
  percent numeric(5,2) NOT NULL CHECK (percent > 0 AND percent <= 90),
  min_subtotal numeric(14,2) CHECK (min_subtotal IS NULL OR min_subtotal >= 0),
  active boolean NOT NULL DEFAULT true,
  code_id uuid REFERENCES commerce.discount_codes(id) ON DELETE SET NULL,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, group_id)
);
ALTER TABLE commerce.wholesale_lists ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON commerce.wholesale_lists FROM PUBLIC, anon, authenticated;

-- Members' emails, lower-case, valid only
CREATE OR REPLACE FUNCTION commerce.wholesale_emails(p_tenant uuid, p_group uuid)
RETURNS text[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT coalesce(array_agg(DISTINCT lower(btrim(c.email))), '{}')
    FROM revenue.customer_group_members m JOIN accounting.customers c ON c.id = m.customer_id AND c.tenant_id = p_tenant
    WHERE m.tenant_id = p_tenant AND m.group_id = p_group AND c.is_active
      AND coalesce(c.email, '') ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'
$$;
REVOKE ALL ON FUNCTION commerce.wholesale_emails(uuid, uuid) FROM PUBLIC, anon, authenticated;

-- Keep a list's private code in step: percent, minimum, members, on or off
CREATE OR REPLACE FUNCTION commerce.wholesale_sync(p_list uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE w commerce.wholesale_lists; v_emails text[]; v_code uuid;
BEGIN
  SELECT * INTO w FROM commerce.wholesale_lists WHERE id = p_list FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;
  v_emails := commerce.wholesale_emails(w.tenant_id, w.group_id);
  -- An empty allow-list would mean "anyone", so a list with no members stays off
  IF w.code_id IS NULL OR NOT EXISTS (SELECT 1 FROM commerce.discount_codes WHERE id = w.code_id) THEN
    INSERT INTO commerce.discount_codes (tenant_id, code, kind, value, min_subtotal, applies_to, active, note, emails, created_by)
      VALUES (w.tenant_id, 'WS-' || upper(encode(extensions.gen_random_bytes(5), 'hex')), 'percent', w.percent, w.min_subtotal, 'all',
        w.active AND cardinality(v_emails) > 0, 'Wholesale: ' || w.name || ' (kept by Wholesale, do not edit)', v_emails, w.created_by)
      RETURNING id INTO v_code;
    UPDATE commerce.wholesale_lists SET code_id = v_code WHERE id = w.id;
  ELSE
    UPDATE commerce.discount_codes SET kind = 'percent', value = w.percent, min_subtotal = w.min_subtotal, applies_to = 'all',
      active = w.active AND cardinality(v_emails) > 0, emails = v_emails, note = 'Wholesale: ' || w.name || ' (kept by Wholesale, do not edit)',
      updated_at = now()
      WHERE id = w.code_id;
  END IF;
END $$;
REVOKE ALL ON FUNCTION commerce.wholesale_sync(uuid) FROM PUBLIC, anon, authenticated;

-- When someone joins or leaves a group, refresh that group's list
CREATE OR REPLACE FUNCTION commerce.wholesale_on_member()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id uuid;
BEGIN
  BEGIN
    FOR v_id IN SELECT id FROM commerce.wholesale_lists
      WHERE group_id IN (CASE WHEN TG_OP <> 'INSERT' THEN OLD.group_id END, CASE WHEN TG_OP <> 'DELETE' THEN NEW.group_id END) LOOP
      PERFORM commerce.wholesale_sync(v_id);
    END LOOP;
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'Wholesale sync skipped: %', SQLERRM;
  END;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS zz_wholesale_sync ON revenue.customer_group_members;
CREATE TRIGGER zz_wholesale_sync AFTER INSERT OR UPDATE OR DELETE ON revenue.customer_group_members
  FOR EACH ROW EXECUTE FUNCTION commerce.wholesale_on_member();

CREATE OR REPLACE FUNCTION commerce.list_wholesale(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.list_wholesale', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  RETURN jsonb_build_object(
    'lists', coalesce((SELECT jsonb_agg(jsonb_build_object('id', w.id, 'name', w.name, 'group_id', w.group_id, 'group', g.name,
        'percent', w.percent, 'min_subtotal', w.min_subtotal, 'active', w.active,
        'members', (SELECT count(*) FROM revenue.customer_group_members m WHERE m.group_id = w.group_id AND m.tenant_id = p_tenant),
        'with_email', cardinality(commerce.wholesale_emails(p_tenant, w.group_id)),
        'orders', (SELECT count(*) FROM commerce.discount_redemptions r WHERE r.code_id = w.code_id),
        'saved', (SELECT coalesce(sum(r.amount), 0) FROM commerce.discount_redemptions r WHERE r.code_id = w.code_id)) ORDER BY w.name)
      FROM commerce.wholesale_lists w JOIN revenue.customer_groups g ON g.id = w.group_id WHERE w.tenant_id = p_tenant), '[]'),
    'groups', coalesce((SELECT jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name,
        'members', (SELECT count(*) FROM revenue.customer_group_members m WHERE m.group_id = g.id)) ORDER BY g.name)
      FROM revenue.customer_groups g WHERE g.tenant_id = p_tenant), '[]'));
END $$;

CREATE OR REPLACE FUNCTION commerce.save_wholesale(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_name text := commerce.clean(p_data->>'name', 81);
  v_group uuid := commerce.sf_uuid(p_data->>'group_id');
  v_pct numeric := commerce.to_num(p_data->'percent', 'percent');
  v_min numeric;
  v_active boolean := coalesce((p_data->>'active')::boolean, true);
  v_id uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.save_wholesale', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  IF v_name IS NULL OR char_length(v_name) > 80 THEN RAISE EXCEPTION 'Give the price list a name (up to 80 characters)'; END IF;
  IF v_group IS NULL OR NOT EXISTS (SELECT 1 FROM revenue.customer_groups WHERE id = v_group AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose a customer group';
  END IF;
  IF v_pct IS NULL OR v_pct <= 0 OR v_pct > 90 THEN RAISE EXCEPTION 'Enter a discount from 0.01%% to 90%%'; END IF;
  IF nullif(btrim(coalesce(p_data->>'min_subtotal', '')), '') IS NOT NULL THEN
    v_min := commerce.to_num(p_data->'min_subtotal', 'minimum order');
    IF v_min IS NULL OR v_min < 0 THEN RAISE EXCEPTION 'Enter a minimum order of zero or more'; END IF;
  END IF;
  IF EXISTS (SELECT 1 FROM commerce.wholesale_lists WHERE tenant_id = p_tenant AND group_id = v_group AND id IS DISTINCT FROM p_id) THEN
    RAISE EXCEPTION 'That group already has a price list';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO commerce.wholesale_lists (tenant_id, name, group_id, percent, min_subtotal, active, created_by)
      VALUES (p_tenant, v_name, v_group, round(v_pct, 2), v_min, v_active, auth.uid()) RETURNING id INTO v_id;
  ELSE
    UPDATE commerce.wholesale_lists SET name = v_name, group_id = v_group, percent = round(v_pct, 2), min_subtotal = v_min,
      active = v_active, updated_at = now()
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  PERFORM commerce.wholesale_sync(v_id);
  RETURN commerce.list_wholesale(p_tenant);
END $$;

CREATE OR REPLACE FUNCTION commerce.delete_wholesale(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE w commerce.wholesale_lists;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.delete_wholesale', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  DELETE FROM commerce.wholesale_lists WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO w;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  -- Keep the code for past orders' records, but switch it off
  UPDATE commerce.discount_codes SET active = false, updated_at = now() WHERE id = w.code_id;
  RETURN commerce.list_wholesale(p_tenant);
END $$;

-- ---------------------------------------------------------------- the account itself

CREATE OR REPLACE FUNCTION commerce.shop_account(p_slug text, p_session text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s commerce.settings; v_email text; o commerce.orders; w record;
BEGIN
  s := commerce.sf_shop(p_slug);
  v_email := commerce.shop_session_email(s.tenant_id, p_session);
  IF v_email IS NULL THEN RETURN jsonb_build_object('signed_in', false); END IF;
  SELECT * INTO o FROM commerce.orders WHERE tenant_id = s.tenant_id AND lower(email) = v_email ORDER BY created_at DESC LIMIT 1;
  SELECT wl.name, wl.percent, wl.min_subtotal, dc.code INTO w
    FROM commerce.wholesale_lists wl JOIN commerce.discount_codes dc ON dc.id = wl.code_id
    WHERE wl.tenant_id = s.tenant_id AND wl.active AND dc.active AND v_email = ANY (dc.emails)
    ORDER BY wl.percent DESC LIMIT 1;
  RETURN jsonb_build_object('signed_in', true, 'email', v_email, 'currency', s.currency,
    'profile', jsonb_build_object('name', o.customer_name, 'phone', o.phone, 'address_line1', o.address_line1, 'address_line2', o.address_line2,
      'city', o.city, 'postcode', o.postcode, 'country', o.country),
    'wholesale', CASE WHEN w.code IS NOT NULL THEN jsonb_build_object('name', w.name, 'percent', w.percent, 'min_subtotal', w.min_subtotal, 'code', w.code) END,
    'orders', coalesce((SELECT jsonb_agg(jsonb_build_object('number', x.number, 'created_at', x.created_at, 'status', x.status,
        'paid', x.paid_at IS NOT NULL, 'total', x.total, 'currency', x.currency, 'track', commerce.order_track_token(x.id),
        'lines', (SELECT coalesce(jsonb_agg(jsonb_build_object('item_id', l.item_id, 'name', l.name, 'quantity', l.quantity, 'total', l.total) ORDER BY l.position), '[]')
                  FROM commerce.order_lines l WHERE l.order_id = x.id)) ORDER BY x.created_at DESC)
      FROM (SELECT * FROM commerce.orders WHERE tenant_id = s.tenant_id AND lower(email) = v_email AND channel = 'online'
            ORDER BY created_at DESC LIMIT 50) x), '[]'));
END $$;

REVOKE ALL ON FUNCTION commerce.shop_account_request(text, jsonb), commerce.shop_account_login(text, text),
  commerce.shop_account_logout(text, text), commerce.shop_account(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_account_request(text, jsonb), commerce.shop_account_login(text, text),
  commerce.shop_account_logout(text, text), commerce.shop_account(text, text) TO anon, authenticated;
REVOKE ALL ON FUNCTION commerce.list_wholesale(uuid), commerce.save_wholesale(uuid, uuid, jsonb), commerce.delete_wholesale(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.list_wholesale(uuid), commerce.save_wholesale(uuid, uuid, jsonb), commerce.delete_wholesale(uuid, uuid) TO authenticated;
