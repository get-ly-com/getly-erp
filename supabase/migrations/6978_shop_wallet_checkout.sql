-- 6978 Wallet checkout (Apple Pay, Google Pay, Link) in the shop, through the company's own Stripe account.
-- * The Stripe card connector can now keep the account's publishable key (config.publishable_key). It is public
--   by design (Stripe puts it in web pages); the secret key stays in the vault as before.
-- * commerce.shop_wallet(p_slug): anon, says whether the shop can show the wallet button and gives the
--   publishable key. Nothing secret.
-- * public.shop_wallet_gateway(p_key, p_slug): server key only, for /api/shop/wallet to register the shop's
--   web address with Stripe (Apple Pay needs each domain registered on the merchant's account).
-- Payment itself goes through the existing pay link (/api/paylink/<token>, wallet mode): the order and
-- invoice are made by commerce.shop_checkout as for any card order, and the invoice is only marked paid
-- after Stripe says that payment succeeded.

CREATE OR REPLACE FUNCTION commerce.card_connector_check_wallet()
RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $$
DECLARE v_pk text := NEW.config->>'publishable_key';
BEGIN
  IF v_pk IS NULL THEN RETURN NEW; END IF;
  IF NEW.provider <> 'stripe' THEN
    NEW.config := NEW.config - 'publishable_key';
    RETURN NEW;
  END IF;
  IF btrim(v_pk) = '' THEN
    NEW.config := NEW.config - 'publishable_key';
    RETURN NEW;
  END IF;
  IF v_pk !~ ('^pk_' || NEW.mode || '_[A-Za-z0-9]{10,200}$') THEN
    RAISE EXCEPTION 'That doesn’t look like a Stripe % publishable key (it starts with pk_%_)', NEW.mode, NEW.mode;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS card_connector_check_wallet ON commerce.card_connectors;
CREATE TRIGGER card_connector_check_wallet BEFORE INSERT OR UPDATE ON commerce.card_connectors
  FOR EACH ROW EXECUTE FUNCTION commerce.card_connector_check_wallet();

-- The shop can offer wallets when card payment is on in the shop and the gateway is a ready Stripe account
CREATE OR REPLACE FUNCTION commerce.shop_wallet(p_slug text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s commerce.settings; c commerce.card_connectors; g jsonb;
BEGIN
  s := commerce.sf_shop(p_slug);
  SELECT * INTO c FROM commerce.card_connectors WHERE tenant_id = s.tenant_id AND is_active;
  IF NOT FOUND OR c.provider <> 'stripe' OR coalesce(c.config->>'publishable_key', '') = '' THEN RETURN NULL; END IF;
  g := accounting.paylink_gateway(s.tenant_id);
  IF g->>'not_ready' IS NOT NULL THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('provider', 'stripe', 'publishable_key', c.config->>'publishable_key', 'test_mode', c.mode = 'test',
    'currency', s.currency, 'country', coalesce(nullif(upper(btrim(coalesce(c.config->>'country', ''))), ''), NULL));
END $$;
REVOKE ALL ON FUNCTION commerce.shop_wallet(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_wallet(text) TO anon, authenticated;

-- Server only: the shop's Stripe gateway (with secret) and the web addresses it may be served from
CREATE OR REPLACE FUNCTION public.shop_wallet_gateway(p_key text, p_slug text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s commerce.settings; g jsonb;
BEGIN
  s := commerce.sf_shop(p_slug);
  PERFORM einvoice.require_server(p_key, NULL);
  IF public.is_test_company(s.tenant_id) THEN RETURN NULL; END IF;
  g := accounting.paylink_gateway(s.tenant_id);
  IF g->>'not_ready' IS NOT NULL OR g->'gateway'->>'provider' <> 'stripe' THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('tenant_id', s.tenant_id, 'secret', g->'gateway'->>'secret', 'mode', g->'gateway'->>'mode',
    'domains', coalesce((SELECT jsonb_agg(lower(d.domain)) FROM commerce.shop_domains d WHERE d.tenant_id = s.tenant_id AND d.status = 'live'), '[]'));
END $$;
REVOKE ALL ON FUNCTION public.shop_wallet_gateway(text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.shop_wallet_gateway(text, text) TO anon;
