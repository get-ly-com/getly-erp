-- 1514: Local payment methods by country
--  Shoppers leave when they can't see a way to pay they trust (Baymard: 9% abandon for too few payment methods).
--  The shop now shows, before checkout, the ways a shopper can actually pay: what the company's OWN connected gateway
--  takes (its catalogue entry in core.payment_partners: methods and countries), plus bank transfer and pay on delivery
--  from Shop settings. Nothing is claimed that the connected gateway doesn't support, and card is only offered when the
--  gateway is ready for online payments by the same rules as accounting.paylink_gateway (active, not the till-only test
--  simulator, key saved, a bank account chosen for online payments, not a demo company).
--  Never returns gateway config or secrets.
--
--  * commerce.pay_methods_for(p_tenant)   internal, shared by the two functions below
--  * commerce.shop_payment_methods(p_slug) public, enabled shops only
--  * commerce.shop_payment_preview(p_tenant) admin "What shoppers see" on Shop > Payments, with the reason card is off

CREATE OR REPLACE FUNCTION commerce.pay_methods_for(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s commerce.settings; c commerce.card_connectors; p core.payment_partners;
  v_reason text; v_kinds jsonb := '[]'::jsonb; v_later boolean; v_card boolean; v_short text;
BEGIN
  SELECT * INTO s FROM commerce.settings WHERE tenant_id = p_tenant;
  SELECT * INTO c FROM commerce.card_connectors WHERE tenant_id = p_tenant AND is_active;

  v_reason := CASE
    WHEN c.tenant_id IS NULL THEN 'No payment gateway is connected yet.'
    WHEN c.provider = 'test' THEN 'The test simulator only works at the till, so shoppers can''t pay online with it.'
    WHEN c.secret_id IS NULL THEN 'The payment gateway is missing its key.'
    WHEN NOT accounting.online_payments_on(p_tenant) THEN 'No bank account is chosen for online payments yet.'
    WHEN demo.is_demo_tenant(p_tenant) THEN 'Demo companies don''t take real online payments.'
    ELSE NULL END;

  IF v_reason IS NULL THEN
    -- Built-in gateways have one catalogue entry per adapter; "Your own API" names its partner
    IF c.provider = 'custom' THEN
      SELECT * INTO p FROM core.payment_partners WHERE code = c.partner;
    ELSE
      SELECT * INTO p FROM core.payment_partners WHERE adapter = c.provider ORDER BY code LIMIT 1;
    END IF;

    IF p.code IS NULL THEN
      -- Own API with no catalogue entry: we only know it takes payments online
      v_kinds := jsonb_build_array(jsonb_build_object('key', 'online', 'label', 'Pay online'));
    ELSE
      v_later := 'bnpl' = ANY (p.methods) OR p.adapter IN ('tabby', 'tamara');
      -- A pay link takes cards unless the gateway is a pay-later provider
      v_card := 'pay_link' = ANY (p.methods) AND NOT v_later;
      v_short := btrim(regexp_replace(p.name, '\s*\(.*\)\s*$', ''));
      IF v_card THEN
        v_kinds := v_kinds || jsonb_build_object('key', 'card', 'label', 'Card');
      ELSIF v_later THEN
        v_kinds := v_kinds || jsonb_build_object('key', 'bnpl', 'label', v_short || ' (pay later)', 'local', true);
      ELSIF p.methods && ARRAY['wallet', 'mobile_money', 'bank_transfer'] THEN
        -- Wallet, mobile money or bank gateways: the brand is what shoppers recognise (JazzCash, M-Pesa, GCash)
        v_kinds := v_kinds || jsonb_build_object('key', 'brand', 'label', v_short, 'local', true);
      ELSE
        -- Listed for card readers only: all we can say is that it takes the payment online
        v_kinds := v_kinds || jsonb_build_object('key', 'online', 'label', 'Pay online');
      END IF;
      IF v_card AND 'wallet' = ANY (p.methods) THEN v_kinds := v_kinds || jsonb_build_object('key', 'wallet', 'label', 'Wallets', 'local', true); END IF;
      IF v_card AND 'mobile_money' = ANY (p.methods) THEN v_kinds := v_kinds || jsonb_build_object('key', 'mobile_money', 'label', 'Mobile money', 'local', true); END IF;
      -- 'qr' and 'card_present' are till methods (a code or reader at the counter), not shown to online shoppers
      IF 'bank_transfer' = ANY (p.methods) THEN v_kinds := v_kinds || jsonb_build_object('key', 'online_bank', 'label', 'Online bank payment', 'local', true); END IF;
      IF v_card AND 'bnpl' = ANY (p.methods) THEN v_kinds := v_kinds || jsonb_build_object('key', 'bnpl', 'label', 'Pay later', 'local', true); END IF;
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'card', CASE WHEN v_reason IS NULL THEN jsonb_build_object(
      'partner', CASE WHEN p.code IS NULL THEN NULL ELSE jsonb_build_object('code', p.code, 'name', p.name) END,
      'methods', CASE WHEN p.code IS NULL THEN '[]'::jsonb ELSE to_jsonb(p.methods) END,
      'countries', CASE WHEN p.code IS NULL THEN '[]'::jsonb ELSE to_jsonb(p.countries) END,
      'kinds', v_kinds) END,
    'card_off_reason', v_reason,
    'bank_transfer', coalesce(s.bank_transfer, false),
    'pay_on_delivery', coalesce(s.pay_on_delivery, false));
END $$;
REVOKE ALL ON FUNCTION commerce.pay_methods_for(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION commerce.shop_payment_methods(p_slug text)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_tenant uuid;
BEGIN
  IF p_slug IS NULL OR lower(p_slug) !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' THEN
    RAISE EXCEPTION 'This shop is not open right now';
  END IF;
  SELECT tenant_id INTO v_tenant FROM commerce.settings WHERE slug = lower(p_slug) AND enabled;
  IF v_tenant IS NULL THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  -- Shoppers don't see why card is off, only what they can use
  RETURN commerce.pay_methods_for(v_tenant) - 'card_off_reason';
END $$;
REVOKE ALL ON FUNCTION commerce.shop_payment_methods(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_payment_methods(text) TO anon, authenticated;

CREATE OR REPLACE FUNCTION commerce.shop_payment_preview(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN commerce.pay_methods_for(p_tenant) || jsonb_build_object(
    'shop_open', coalesce((SELECT enabled FROM commerce.settings WHERE tenant_id = p_tenant), false));
END $$;
REVOKE ALL ON FUNCTION commerce.shop_payment_preview(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.shop_payment_preview(uuid) TO authenticated;
