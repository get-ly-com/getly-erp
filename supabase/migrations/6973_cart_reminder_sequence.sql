-- 6973: abandoned-cart reminder sequence.
-- The first reminder is unchanged (commerce.growth_tick, settings in commerce.growth_settings).
-- This adds up to two follow-up emails, each a set number of hours after the previous email,
-- with its own subject and message and an optional discount code. Follow-ups stop when the shopper
-- orders (growth_on_order marks the cart recovered), unsubscribes, or the cart is 7 days old.
-- Kept in its own table: commerce.growth_row builds growth_settings positionally, so a new column there would break it.

CREATE TABLE IF NOT EXISTS commerce.cart_followups (
  tenant_id  uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  step       smallint NOT NULL CHECK (step IN (2, 3)),
  active     boolean NOT NULL DEFAULT true,
  hours      integer NOT NULL CHECK (hours BETWEEN 1 AND 168),
  subject    text CHECK (char_length(subject) <= 150),
  message    text CHECK (char_length(message) <= 1000),
  code_id    uuid REFERENCES commerce.discount_codes(id) ON DELETE SET NULL,
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, step)
);
ALTER TABLE commerce.cart_followups ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON commerce.cart_followups FROM anon, authenticated;

-- How many follow-ups a cart has had, and when the last one went
ALTER TABLE commerce.abandoned_carts ADD COLUMN IF NOT EXISTS followups smallint NOT NULL DEFAULT 0;
ALTER TABLE commerce.abandoned_carts ADD COLUMN IF NOT EXISTS followup_at timestamptz;
CREATE INDEX IF NOT EXISTS abandoned_carts_followup ON commerce.abandoned_carts (status, followups, emailed_at) WHERE status = 'emailed';

-- A code is usable in an email only while it is on, started, not ended and not used up
CREATE OR REPLACE FUNCTION commerce.cart_code_usable(p_code uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT d.code FROM commerce.discount_codes d
  WHERE d.id = p_code AND d.active
    AND (d.starts_at IS NULL OR d.starts_at <= now()) AND (d.ends_at IS NULL OR d.ends_at > now())
    AND (d.usage_limit IS NULL OR (SELECT count(*) FROM commerce.discount_redemptions r WHERE r.code_id = d.id) < d.usage_limit)
$$;
REVOKE ALL ON FUNCTION commerce.cart_code_usable(uuid) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------- sender (every 5 minutes)

CREATE OR REPLACE FUNCTION commerce.cart_followup_tick()
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE cart RECORD; v_send bigint; v_url text; v_rows text; v_subject text; v_message text; v_code text; n int := 0;
BEGIN
  IF NOT accounting.email_connected() THEN RETURN json_build_object('sent', 0, 'connected', false); END IF;
  FOR cart IN
    SELECT c.*, f.step, f.subject, f.message, f.code_id, s.slug, coalesce(s.shop_name, marketing.company_name(c.tenant_id)) AS shop
    FROM commerce.abandoned_carts c
    JOIN commerce.settings s ON s.tenant_id = c.tenant_id AND s.enabled
    JOIN commerce.cart_followups f ON f.tenant_id = c.tenant_id AND f.step = c.followups + 2 AND f.active
    LEFT JOIN commerce.growth_settings g ON g.tenant_id = c.tenant_id
    WHERE c.status = 'emailed' AND c.emailed_at IS NOT NULL AND c.followups < 2 AND coalesce(g.abandoned_on, true)
      AND coalesce(c.followup_at, c.emailed_at) <= now() - f.hours * interval '1 hour'
      AND c.created_at > now() - interval '7 days'
    ORDER BY coalesce(c.followup_at, c.emailed_at) LIMIT 200
    FOR UPDATE OF c SKIP LOCKED
  LOOP
    BEGIN
      IF coalesce(demo.is_demo_tenant(cart.tenant_id), false) OR marketing.suppressed(cart.tenant_id, cart.email) THEN
        UPDATE commerce.abandoned_carts SET followups = 2 WHERE id = cart.id;  -- nothing more to send
        CONTINUE;
      END IF;
      v_code := CASE WHEN cart.code_id IS NOT NULL THEN commerce.cart_code_usable(cart.code_id) END;
      v_url := accounting.app_url() || '/shop/' || cart.slug || '?cart=' || cart.token;
      v_subject := coalesce(nullif(btrim(cart.subject), ''),
        CASE WHEN cart.step = 2 THEN 'Still thinking it over? Your cart at ' || cart.shop || ' is saved'
             ELSE 'Last reminder: your cart at ' || cart.shop END);
      v_message := coalesce(nullif(btrim(cart.message), ''),
        CASE WHEN cart.step = 2 THEN 'Hi {{first_name}},' || E'\n\n' || 'Your cart at ' || cart.shop || ' is still saved. If you had a question before buying, just reply to this email.'
             ELSE 'Hi {{first_name}},' || E'\n\n' || 'This is our last reminder about the cart you left at ' || cart.shop || '. It is still saved for you.' END);
      v_rows := '<p style="margin:0 0 16px;padding:12px 14px;background:#f6f6f8;border-radius:8px;color:#33333a;">'
        || replace(marketing.esc(coalesce(cart.summary, '')), E'\n', '<br>') || '<br><strong>Total ' || cart.currency || ' ' || to_char(cart.total, 'FM999999990.00') || '</strong></p>'
        || coalesce('<p style="margin:0 0 16px;padding:12px 14px;border:2px dashed #c9c9d1;border-radius:8px;text-align:center;">Use code <strong style="font-size:18px;letter-spacing:1px;">'
             || marketing.esc(v_code) || '</strong> at checkout</p>', '');
      INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, html, text_body, links, created_by)
      VALUES (cart.tenant_id, 'campaign', 'email', cart.email, cart.name, left(v_subject, 200),
        commerce.growth_email(cart.tenant_id, 'Your cart is waiting', v_message, v_rows, 'Return to your cart'),
        v_message || E'\n\n' || coalesce(cart.summary, '') || coalesce(E'\n\nUse code ' || v_code || ' at checkout', '')
          || E'\n\n' || 'Return to your cart: {{link:0}}' || E'\n\n' || 'Unsubscribe: {{unsubscribe}}',
        jsonb_build_array(jsonb_build_object('url', v_url, 'label', 'Return to your cart')), NULL)
      RETURNING id INTO v_send;
      UPDATE commerce.abandoned_carts SET followups = followups + 1, followup_at = now() WHERE id = cart.id;
      n := n + 1;
    EXCEPTION WHEN others THEN
      RAISE WARNING 'Cart follow-up % skipped: %', cart.id, SQLERRM;
    END;
  END LOOP;
  RETURN json_build_object('sent', n, 'connected', true);
END $$;
REVOKE ALL ON FUNCTION commerce.cart_followup_tick() FROM PUBLIC, anon, authenticated;

DO $$ BEGIN
  PERFORM cron.unschedule('cart-followups') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'cart-followups');
  PERFORM cron.schedule('cart-followups', '2-59/5 * * * *', 'SELECT commerce.cart_followup_tick()');
END $$;

-- ---------------------------------------------------------------- owner side

CREATE OR REPLACE FUNCTION commerce.cart_sequence(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN json_build_object(
    'steps', coalesce((SELECT json_agg(json_build_object('step', f.step, 'active', f.active, 'hours', f.hours, 'subject', f.subject,
        'message', f.message, 'code_id', f.code_id, 'code', d.code, 'code_ok', commerce.cart_code_usable(f.code_id) IS NOT NULL) ORDER BY f.step)
      FROM commerce.cart_followups f LEFT JOIN commerce.discount_codes d ON d.id = f.code_id WHERE f.tenant_id = p_tenant), '[]'::json),
    'codes', coalesce((SELECT json_agg(json_build_object('id', d.id, 'code', d.code, 'kind', d.kind, 'value', d.value, 'ends_at', d.ends_at) ORDER BY d.code)
      FROM commerce.discount_codes d WHERE d.tenant_id = p_tenant AND commerce.cart_code_usable(d.id) IS NOT NULL), '[]'::json),
    -- last 90 days: carts that got each email, and how many of those went on to order
    'stats', (SELECT json_build_object(
        'first', count(*) FILTER (WHERE emailed_at IS NOT NULL),
        'first_recovered', count(*) FILTER (WHERE emailed_at IS NOT NULL AND followups = 0 AND status = 'recovered'),
        'second', count(*) FILTER (WHERE followups >= 1),
        'second_recovered', count(*) FILTER (WHERE followups = 1 AND status = 'recovered'),
        'third', count(*) FILTER (WHERE followups >= 2),
        'third_recovered', count(*) FILTER (WHERE followups = 2 AND status = 'recovered'))
      FROM commerce.abandoned_carts WHERE tenant_id = p_tenant AND created_at > now() - interval '90 days'));
END $$;

-- p_steps: [{step: 2|3, active, hours, subject, message, code_id}]. Steps left out are removed.
CREATE OR REPLACE FUNCTION commerce.save_cart_sequence(p_tenant uuid, p_steps jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE x jsonb; v_step int; v_hours int; v_code uuid;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.save_cart_sequence', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_member(p_tenant);
  IF p_steps IS NULL OR jsonb_typeof(p_steps) <> 'array' OR jsonb_array_length(p_steps) > 2 THEN RAISE EXCEPTION 'Set up at most two follow-up emails'; END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(p_steps) LOOP
    IF coalesce(x->>'step', '') NOT IN ('2', '3') THEN RAISE EXCEPTION 'Follow-ups are email 2 and email 3'; END IF;
    IF coalesce(x->>'hours', '') !~ '^[0-9]{1,3}$' OR (x->>'hours')::int NOT BETWEEN 1 AND 168 THEN
      RAISE EXCEPTION 'Send each follow-up between 1 and 168 hours (7 days) after the email before it';
    END IF;
    IF char_length(x->>'subject') > 150 THEN RAISE EXCEPTION 'Keep the subject under 150 characters'; END IF;
    IF char_length(x->>'message') > 1000 THEN RAISE EXCEPTION 'Keep the message under 1000 characters'; END IF;
    v_code := CASE WHEN coalesce(x->>'code_id', '') = '' THEN NULL ELSE commerce.sf_uuid(x->>'code_id') END;
    IF coalesce(x->>'code_id', '') <> '' AND (v_code IS NULL
       OR NOT EXISTS (SELECT 1 FROM commerce.discount_codes WHERE id = v_code AND tenant_id = p_tenant)) THEN
      RAISE EXCEPTION 'That discount code was not found';
    END IF;
    IF v_code IS NOT NULL AND commerce.cart_code_usable(v_code) IS NULL THEN
      RAISE EXCEPTION 'That discount code is off, ended or used up. Pick a code shoppers can use now';
    END IF;
  END LOOP;
  IF (SELECT count(DISTINCT e->>'step') FROM jsonb_array_elements(p_steps) e) <> jsonb_array_length(p_steps) THEN
    RAISE EXCEPTION 'Each follow-up can only be set once';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_steps) e WHERE e->>'step' = '3')
     AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(p_steps) e WHERE e->>'step' = '2') THEN
    RAISE EXCEPTION 'Set up email 2 before email 3';
  END IF;

  DELETE FROM commerce.cart_followups WHERE tenant_id = p_tenant
    AND step NOT IN (SELECT (e->>'step')::smallint FROM jsonb_array_elements(p_steps) e);
  FOR x IN SELECT * FROM jsonb_array_elements(p_steps) LOOP
    v_step := (x->>'step')::int; v_hours := (x->>'hours')::int;
    v_code := CASE WHEN coalesce(x->>'code_id', '') = '' THEN NULL ELSE (x->>'code_id')::uuid END;
    INSERT INTO commerce.cart_followups (tenant_id, step, active, hours, subject, message, code_id, updated_by, updated_at)
    VALUES (p_tenant, v_step, coalesce((x->>'active')::boolean, true), v_hours,
      nullif(btrim(x->>'subject'), ''), nullif(btrim(x->>'message'), ''), v_code, auth.uid(), now())
    ON CONFLICT (tenant_id, step) DO UPDATE SET active = EXCLUDED.active, hours = EXCLUDED.hours, subject = EXCLUDED.subject,
      message = EXCLUDED.message, code_id = EXCLUDED.code_id, updated_by = EXCLUDED.updated_by, updated_at = now();
  END LOOP;
  RETURN commerce.cart_sequence(p_tenant);
END $$;

REVOKE ALL ON FUNCTION commerce.cart_sequence(uuid), commerce.save_cart_sequence(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.cart_sequence(uuid), commerce.save_cart_sequence(uuid, jsonb) TO authenticated;
