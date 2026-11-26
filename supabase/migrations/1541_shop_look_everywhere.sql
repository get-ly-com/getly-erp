-- 1541 The shop's theme on every page a shopper sees, not only the catalog.
-- Order tracking, card payment for an online order and the subscription manage page are reached by a token,
-- not the shop's address. This returns the shop's look for such a token (nothing else), so those pages wear
-- the same theme as the shop. Collect and review pages already know the slug and use shop_brand.

CREATE OR REPLACE FUNCTION commerce.shop_look_token(p_kind text, p_token text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_tenant uuid;
BEGIN
  IF p_kind = 'track' AND coalesce(p_token, '') ~ '^[0-9a-f]{32}$' THEN
    SELECT tenant_id INTO v_tenant FROM commerce.order_links WHERE token = p_token;
  ELSIF p_kind = 'pay' AND coalesce(p_token, '') ~ '^[0-9a-f]{64}$' THEN
    -- Only a payment link for an online shop order
    SELECT l.tenant_id INTO v_tenant FROM accounting.payment_links l
      JOIN commerce.orders o ON o.invoice_id = l.invoice_id AND o.tenant_id = l.tenant_id AND o.channel = 'online'
      WHERE l.token = p_token LIMIT 1;
  ELSIF p_kind = 'billing' AND coalesce(p_token, '') ~ '^[0-9a-f]{64}$' THEN
    -- Only a subscription that came from the shop
    SELECT s.tenant_id INTO v_tenant FROM billing.subscriptions s JOIN commerce.shop_subscriptions ss ON ss.subscription_id = s.id
      WHERE s.portal_token = p_token;
  END IF;
  IF v_tenant IS NULL THEN RETURN NULL; END IF;
  RETURN (SELECT json_build_object('name', s.shop_name, 'slug', s.slug, 'logo_url', s.logo_url, 'brand_color', s.brand_color, 'theme', s.theme)
          FROM commerce.settings s WHERE s.tenant_id = v_tenant AND s.enabled);
END $$;
REVOKE ALL ON FUNCTION commerce.shop_look_token(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_look_token(text, text) TO anon, authenticated;
