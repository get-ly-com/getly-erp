-- 1144: Reveal a company card's full number with Stripe Issuing Elements.
-- The number, expiry and CVC are drawn by Stripe inside its own iframes on the page; they never reach
-- Get-ly. Get-ly only makes a short-lived ephemeral key for that one card (POST /v1/ephemeral_keys with a
-- nonce from Stripe.js), which needs the company's Stripe secret key, so it happens in /api/spend/issuing.
-- Stripe.js needs the company's publishable key (pk_…), which is public by design and stored here.
-- Only an owner or admin, or the cardholder themselves, can reveal a card, and every reveal is logged.

ALTER TABLE spend.issuing_connectors ADD COLUMN IF NOT EXISTS publishable_key text;
ALTER TABLE spend.issuing_connectors DROP CONSTRAINT IF EXISTS issuing_connectors_publishable_key_check;
ALTER TABLE spend.issuing_connectors ADD CONSTRAINT issuing_connectors_publishable_key_check
  CHECK (publishable_key IS NULL OR publishable_key ~ '^pk_(test|live)_[A-Za-z0-9]{10,200}$');

CREATE TABLE IF NOT EXISTS spend.card_reveals (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id uuid NOT NULL,
  card_id uuid NOT NULL REFERENCES spend.cards (id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  as_cardholder boolean NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS card_reveals_card ON spend.card_reveals (tenant_id, card_id, created_at DESC);
ALTER TABLE spend.card_reveals ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON spend.card_reveals FROM PUBLIC, anon, authenticated;

-- Owners and admins save the publishable key; it must match the mode of the saved secret key
CREATE OR REPLACE FUNCTION spend.set_issuing_publishable(p_tenant uuid, p_key text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  c spend.issuing_connectors;
  v_key text := nullif(btrim(coalesce(p_key, '')), '');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM spend.issuing_connectors WHERE tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Connect Stripe card issuing first'; END IF;
  IF v_key IS NOT NULL THEN
    IF v_key !~ '^pk_(test|live)_[A-Za-z0-9]{10,200}$' THEN RAISE EXCEPTION 'That isn’t a Stripe publishable key (it starts pk_test_ or pk_live_)'; END IF;
    IF (v_key LIKE 'pk_live_%') <> (c.mode = 'live') THEN
      RAISE EXCEPTION 'That publishable key is for % mode, but card issuing is set up in % mode', CASE WHEN v_key LIKE 'pk_live_%' THEN 'live' ELSE 'test' END, c.mode;
    END IF;
  END IF;
  UPDATE spend.issuing_connectors SET publishable_key = v_key, updated_by = auth.uid(), updated_at = now() WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object('publishable_key_set', v_key IS NOT NULL);
END;
$function$;

-- Server side: everything the reveal needs, after checking who is asking; logs the reveal
CREATE OR REPLACE FUNCTION spend.issuing_reveal_context(p_key text, p_tenant uuid, p_card uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  c spend.issuing_connectors;
  cd spend.cards;
  v_holder boolean;
  v_manager boolean;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  SELECT * INTO cd FROM spend.cards WHERE id = p_card AND tenant_id = p_tenant;
  IF NOT FOUND OR cd.provider_card_id IS NULL THEN RAISE EXCEPTION 'Card not found'; END IF;
  IF cd.provider_status = 'canceled' THEN RAISE EXCEPTION 'This card is cancelled'; END IF;
  v_holder := EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = cd.employee_id AND e.tenant_id = p_tenant AND e.user_id = auth.uid());
  v_manager := EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin'));
  IF NOT v_holder AND NOT v_manager THEN
    RAISE EXCEPTION 'Only the cardholder, or an owner or admin, can see the full card number' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO c FROM spend.issuing_connectors WHERE tenant_id = p_tenant AND is_active;
  IF NOT FOUND OR c.secret_id IS NULL THEN RAISE EXCEPTION 'Card issuing isn’t set up'; END IF;
  IF c.publishable_key IS NULL THEN RAISE EXCEPTION 'Add your Stripe publishable key in Spend, Card issuing, to show card numbers'; END IF;
  IF cd.provider_mode IS NOT NULL AND cd.provider_mode <> c.mode THEN RAISE EXCEPTION 'This card was issued in % mode, but card issuing is now in % mode', cd.provider_mode, c.mode; END IF;
  INSERT INTO spend.card_reveals (tenant_id, card_id, user_id, as_cardholder) VALUES (p_tenant, p_card, auth.uid(), v_holder);
  RETURN jsonb_build_object('secret', spend.read_secret(c.secret_id), 'publishable_key', c.publishable_key, 'mode', c.mode,
    'provider_card_id', cd.provider_card_id, 'name', cd.name, 'last4', cd.last4);
END;
$function$;

-- The Spend screen shows whether the publishable key is saved and who revealed each card recently
CREATE OR REPLACE FUNCTION spend.card_reveal_log(p_tenant uuid, p_card uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('at', r.created_at, 'who', coalesce(u.email, 'someone'), 'as_cardholder', r.as_cardholder) ORDER BY r.created_at DESC)
    FROM (SELECT * FROM spend.card_reveals WHERE tenant_id = p_tenant AND card_id = p_card ORDER BY created_at DESC LIMIT 20) r
    LEFT JOIN auth.users u ON u.id = r.user_id), '[]'::jsonb);
END;
$function$;

REVOKE ALL ON FUNCTION spend.set_issuing_publishable(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION spend.issuing_reveal_context(text, uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION spend.card_reveal_log(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION spend.set_issuing_publishable(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION spend.issuing_reveal_context(text, uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION spend.card_reveal_log(uuid, uuid) TO authenticated;

-- 1144b: Spend, Card issuing shows the saved publishable key (it is public by design)
DO $splice$
DECLARE d text := pg_get_functiondef('spend.issuing_connector(uuid)'::regprocedure);
BEGIN
  IF position('publishable_key' IN d) > 0 THEN RETURN; END IF;
  d := replace(d, '''has_webhook_secret'', c.webhook_secret_id IS NOT NULL,', '''has_webhook_secret'', c.webhook_secret_id IS NOT NULL, ''publishable_key'', c.publishable_key,');
  IF position('publishable_key' IN d) = 0 THEN RAISE EXCEPTION '1144b: could not extend spend.issuing_connector'; END IF;
  EXECUTE d;
END
$splice$;

-- 1144c: the reveal takes two steps. Stripe.js needs the publishable key before it can make the nonce, so
-- step 1 (p_log false) returns the publishable key and Stripe card id, checked but not logged and without
-- the secret; step 2 (p_log true) is the reveal itself: it is logged and returns the secret so the server
-- can make the ephemeral key.
DROP FUNCTION IF EXISTS spend.issuing_reveal_context(text, uuid, uuid);
CREATE OR REPLACE FUNCTION spend.issuing_reveal_context(p_key text, p_tenant uuid, p_card uuid, p_log boolean DEFAULT true)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  c spend.issuing_connectors;
  cd spend.cards;
  v_holder boolean;
  v_manager boolean;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  SELECT * INTO cd FROM spend.cards WHERE id = p_card AND tenant_id = p_tenant;
  IF NOT FOUND OR cd.provider_card_id IS NULL THEN RAISE EXCEPTION 'Card not found'; END IF;
  IF cd.provider_status = 'canceled' THEN RAISE EXCEPTION 'This card is cancelled'; END IF;
  v_holder := EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = cd.employee_id AND e.tenant_id = p_tenant AND e.user_id = auth.uid());
  v_manager := EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin'));
  IF NOT v_holder AND NOT v_manager THEN
    RAISE EXCEPTION 'Only the cardholder, or an owner or admin, can see the full card number' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO c FROM spend.issuing_connectors WHERE tenant_id = p_tenant AND is_active;
  IF NOT FOUND OR c.secret_id IS NULL THEN RAISE EXCEPTION 'Card issuing isn’t set up'; END IF;
  IF c.publishable_key IS NULL THEN RAISE EXCEPTION 'Add your Stripe publishable key in Spend, Card issuing, to show card numbers'; END IF;
  IF cd.provider_mode IS NOT NULL AND cd.provider_mode <> c.mode THEN RAISE EXCEPTION 'This card was issued in % mode, but card issuing is now in % mode', cd.provider_mode, c.mode; END IF;
  IF coalesce(p_log, true) THEN
    INSERT INTO spend.card_reveals (tenant_id, card_id, user_id, as_cardholder) VALUES (p_tenant, p_card, auth.uid(), v_holder);
  END IF;
  RETURN jsonb_build_object('secret', CASE WHEN coalesce(p_log, true) THEN spend.read_secret(c.secret_id) END,
    'publishable_key', c.publishable_key, 'mode', c.mode, 'provider_card_id', cd.provider_card_id, 'name', cd.name, 'last4', cd.last4);
END;
$function$;
REVOKE ALL ON FUNCTION spend.issuing_reveal_context(text, uuid, uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION spend.issuing_reveal_context(text, uuid, uuid, boolean) TO authenticated;

-- 1144d: a read-only (viewer) employee must still be able to reveal their own card. The shared member gate in
-- einvoice.require_server refuses viewers before the cardholder check runs, so the reveal checks the server
-- key alone, then requires company membership and (cardholder or owner/admin) itself.
CREATE OR REPLACE FUNCTION spend.issuing_reveal_context(p_key text, p_tenant uuid, p_card uuid, p_log boolean DEFAULT true)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  c spend.issuing_connectors;
  cd spend.cards;
  v_holder boolean;
  v_manager boolean;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO cd FROM spend.cards WHERE id = p_card AND tenant_id = p_tenant;
  IF NOT FOUND OR cd.provider_card_id IS NULL THEN RAISE EXCEPTION 'Card not found'; END IF;
  IF cd.provider_status = 'canceled' THEN RAISE EXCEPTION 'This card is cancelled'; END IF;
  v_holder := EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = cd.employee_id AND e.tenant_id = p_tenant AND e.user_id = auth.uid());
  v_manager := EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin'));
  IF NOT v_holder AND NOT v_manager THEN
    RAISE EXCEPTION 'Only the cardholder, or an owner or admin, can see the full card number' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO c FROM spend.issuing_connectors WHERE tenant_id = p_tenant AND is_active;
  IF NOT FOUND OR c.secret_id IS NULL THEN RAISE EXCEPTION 'Card issuing isn’t set up'; END IF;
  IF c.publishable_key IS NULL THEN RAISE EXCEPTION 'Add your Stripe publishable key in Spend, Card issuing, to show card numbers'; END IF;
  IF cd.provider_mode IS NOT NULL AND cd.provider_mode <> c.mode THEN RAISE EXCEPTION 'This card was issued in % mode, but card issuing is now in % mode', cd.provider_mode, c.mode; END IF;
  IF coalesce(p_log, true) THEN
    INSERT INTO spend.card_reveals (tenant_id, card_id, user_id, as_cardholder) VALUES (p_tenant, p_card, auth.uid(), v_holder);
  END IF;
  RETURN jsonb_build_object('secret', CASE WHEN coalesce(p_log, true) THEN spend.read_secret(c.secret_id) END,
    'publishable_key', c.publishable_key, 'mode', c.mode, 'provider_card_id', cd.provider_card_id, 'name', cd.name, 'last4', cd.last4);
END;
$function$;
