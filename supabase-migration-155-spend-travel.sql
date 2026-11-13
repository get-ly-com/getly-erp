-- 155: Company card issuing (Stripe Issuing) and flight/hotel booking (Duffel)
--
-- Licensed partners do the regulated part. Each company connects its OWN pay-per-use account:
--   * Stripe Issuing issues the virtual cards and asks us to approve each authorization.
--   * Duffel sells the flights (and hotels where the company has Stays access).
-- Keys live in Vault. Only our server reads them back (it needs EINVOICE_SERVER_KEY, checked by
-- einvoice.require_server), exactly like commerce.card_connectors / card_server_context (migration 127).
-- Test mode is the default. Nothing here has been run against a real Stripe or Duffel account.

-- 1. Connectors -----------------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS spend.issuing_connectors (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider TEXT NOT NULL DEFAULT 'stripe' CHECK (provider = 'stripe'),
  mode TEXT NOT NULL DEFAULT 'test' CHECK (mode IN ('test', 'live')),
  currency TEXT NOT NULL DEFAULT 'USD' CHECK (currency ~ '^[A-Z]{3}$'),
  secret_id UUID,          -- Vault: sk_/rk_ key
  webhook_secret_id UUID,  -- Vault: whsec_ signing secret
  is_active BOOLEAN NOT NULL DEFAULT true,
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE spend.issuing_connectors ENABLE ROW LEVEL SECURITY;  -- no policies: functions only

CREATE TABLE IF NOT EXISTS revenue.travel_connectors (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider TEXT NOT NULL DEFAULT 'duffel' CHECK (provider = 'duffel'),
  mode TEXT NOT NULL DEFAULT 'test' CHECK (mode IN ('test', 'live')),
  stays_enabled BOOLEAN NOT NULL DEFAULT false,  -- Duffel Stays needs access granted by Duffel
  secret_id UUID,                                 -- Vault: duffel_test_/duffel_live_ token
  is_active BOOLEAN NOT NULL DEFAULT true,
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE revenue.travel_connectors ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION spend.issuing_secret_cleanup() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  DELETE FROM vault.secrets WHERE id IN (OLD.secret_id, OLD.webhook_secret_id);
  RETURN OLD;
END;
$$;
DROP TRIGGER IF EXISTS issuing_secret_cleanup ON spend.issuing_connectors;
CREATE TRIGGER issuing_secret_cleanup AFTER DELETE ON spend.issuing_connectors
  FOR EACH ROW EXECUTE FUNCTION spend.issuing_secret_cleanup();

CREATE OR REPLACE FUNCTION revenue.travel_secret_cleanup() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF OLD.secret_id IS NOT NULL THEN DELETE FROM vault.secrets WHERE id = OLD.secret_id; END IF;
  RETURN OLD;
END;
$$;
DROP TRIGGER IF EXISTS travel_secret_cleanup ON revenue.travel_connectors;
CREATE TRIGGER travel_secret_cleanup AFTER DELETE ON revenue.travel_connectors
  FOR EACH ROW EXECUTE FUNCTION revenue.travel_secret_cleanup();

-- Saves one Vault secret slot: NULL keeps it, '' removes it
CREATE OR REPLACE FUNCTION spend.put_secret(p_old UUID, p_value TEXT, p_name TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF p_value IS NULL THEN RETURN p_old; END IF;
  IF p_value = '' THEN
    IF p_old IS NOT NULL THEN DELETE FROM vault.secrets WHERE id = p_old; END IF;
    RETURN NULL;
  END IF;
  IF p_old IS NOT NULL AND EXISTS (SELECT 1 FROM vault.secrets WHERE id = p_old) THEN
    PERFORM vault.update_secret(p_old, p_value);
    RETURN p_old;
  END IF;
  RETURN vault.create_secret(p_value, p_name || '_' || gen_random_uuid(), 'Partner key');
END;
$$;

CREATE OR REPLACE FUNCTION spend.read_secret(p_id UUID)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT s.decrypted_secret FROM vault.decrypted_secrets s WHERE s.id = p_id;
$$;

CREATE OR REPLACE FUNCTION spend.require_admin(p_tenant UUID, p_what TEXT)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can set up %', p_what;
  END IF;
END;
$$;

-- Card issuing settings (never returns the keys)
CREATE OR REPLACE FUNCTION spend.issuing_connector(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c spend.issuing_connectors;
BEGIN
  PERFORM spend.require_handler(p_tenant);
  SELECT * INTO c FROM spend.issuing_connectors WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'connector', CASE WHEN c.tenant_id IS NULL THEN NULL ELSE jsonb_build_object('provider', c.provider, 'mode', c.mode, 'currency', c.currency,
      'is_active', c.is_active, 'has_secret', c.secret_id IS NOT NULL, 'has_webhook_secret', c.webhook_secret_id IS NOT NULL, 'updated_at', c.updated_at) END,
    'policies', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'period', p.period, 'limit_amount', p.limit_amount,
      'category', (SELECT ec.name FROM hr.expense_categories ec WHERE ec.id = p.category_id)) ORDER BY p.name)
      FROM spend.policies p WHERE p.tenant_id = p_tenant AND p.is_active), '[]'::jsonb),
    'recent', coalesce((SELECT jsonb_agg(to_jsonb(a) - 'tenant_id' ORDER BY a.created_at DESC) FROM (
      SELECT * FROM spend.issuing_authorizations WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 25) a), '[]'::jsonb));
END;
$$;

-- 2. Issued cards -----------------------------------------------------------------------------

ALTER TABLE spend.cards ADD COLUMN IF NOT EXISTS provider TEXT CHECK (provider IN ('stripe'));
ALTER TABLE spend.cards ADD COLUMN IF NOT EXISTS provider_card_id TEXT;
ALTER TABLE spend.cards ADD COLUMN IF NOT EXISTS provider_cardholder_id TEXT;
ALTER TABLE spend.cards ADD COLUMN IF NOT EXISTS provider_status TEXT CHECK (provider_status IN ('active', 'inactive', 'canceled'));
ALTER TABLE spend.cards ADD COLUMN IF NOT EXISTS provider_mode TEXT CHECK (provider_mode IN ('test', 'live'));
ALTER TABLE spend.cards ADD COLUMN IF NOT EXISTS exp_month INT CHECK (exp_month BETWEEN 1 AND 12);
ALTER TABLE spend.cards ADD COLUMN IF NOT EXISTS exp_year INT CHECK (exp_year BETWEEN 2000 AND 2100);
ALTER TABLE spend.cards ADD COLUMN IF NOT EXISTS per_txn_limit NUMERIC(14,2) CHECK (per_txn_limit > 0);
ALTER TABLE spend.cards ADD COLUMN IF NOT EXISTS monthly_limit NUMERIC(14,2) CHECK (monthly_limit > 0);
ALTER TABLE spend.cards ADD COLUMN IF NOT EXISTS allowed_categories TEXT[];
ALTER TABLE spend.cards ADD COLUMN IF NOT EXISTS policy_id UUID REFERENCES spend.policies(id) ON DELETE SET NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_cards_provider_card ON spend.cards (tenant_id, provider_card_id) WHERE provider_card_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS spend.issuing_cardholders (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  employee_id UUID NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  mode TEXT NOT NULL CHECK (mode IN ('test', 'live')),
  provider_id TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, employee_id, mode)
);
ALTER TABLE spend.issuing_cardholders ENABLE ROW LEVEL SECURITY;

-- Every real-time decision we gave Stripe
CREATE TABLE IF NOT EXISTS spend.issuing_authorizations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  card_id UUID REFERENCES spend.cards(id) ON DELETE SET NULL,
  provider_auth_id TEXT NOT NULL,
  amount NUMERIC(14,2) NOT NULL,
  currency TEXT NOT NULL,
  merchant TEXT,
  merchant_category TEXT,
  approved BOOLEAN NOT NULL,
  reason TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, provider_auth_id)
);
CREATE INDEX IF NOT EXISTS idx_issuing_auth_card ON spend.issuing_authorizations (card_id, created_at);
ALTER TABLE spend.issuing_authorizations ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS handler_rows ON spend.issuing_authorizations;
CREATE POLICY handler_rows ON spend.issuing_authorizations FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT m.tenant_id FROM public.tenant_members m WHERE m.user_id = (SELECT auth.uid()) AND m.role IN ('owner', 'admin')));
GRANT SELECT ON spend.issuing_authorizations TO authenticated;

-- Stripe merchant categories a spend policy's expense category allows. Unknown names give NULL (no category lock).
CREATE OR REPLACE FUNCTION spend.stripe_categories_for(p_category TEXT)
RETURNS TEXT[] LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE
    WHEN p_category ~* 'flight|air|travel' THEN ARRAY['airlines_air_carriers', 'airports_flying_fields', 'travel_agencies_tour_operators']
    WHEN p_category ~* 'hotel|lodg|accommodation' THEN ARRAY['hotels_motels_and_resorts', 'lodging_hotels_motels_resorts']
    WHEN p_category ~* 'meal|food|restaurant|dinner|lunch' THEN ARRAY['eating_places_restaurants', 'fast_food_restaurants', 'caterers']
    WHEN p_category ~* 'taxi|ground|transport|uber|ride' THEN ARRAY['taxicabs_limousines', 'commuter_transport_and_ferries', 'passenger_railways', 'bus_lines']
    WHEN p_category ~* 'fuel|petrol|gas|mileage' THEN ARRAY['service_stations', 'automated_fuel_dispensers']
    WHEN p_category ~* 'software|subscription|saas' THEN ARRAY['computer_software_stores', 'computer_network_services']
    WHEN p_category ~* 'office|supplies|stationery' THEN ARRAY['stationery_stores_office_and_school_supply_stores', 'office_and_commercial_furniture']
    ELSE NULL END;
$$;

-- Our server only: Stripe key + what it needs to issue a card for one employee
CREATE OR REPLACE FUNCTION spend.issuing_server_context(p_key TEXT, p_tenant UUID, p_employee UUID DEFAULT NULL, p_policy UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c spend.issuing_connectors; e hr.employees; p spend.policies;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  PERFORM spend.require_handler(p_tenant);
  SELECT * INTO c FROM spend.issuing_connectors WHERE tenant_id = p_tenant AND is_active;
  IF NOT FOUND OR c.secret_id IS NULL THEN RAISE EXCEPTION 'Card issuing isn’t set up. An owner or admin can connect Stripe in Spend, Card issuing.'; END IF;
  IF p_employee IS NOT NULL THEN
    SELECT * INTO e FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Employee not found'; END IF;
  END IF;
  IF p_policy IS NOT NULL THEN
    SELECT * INTO p FROM spend.policies WHERE id = p_policy AND tenant_id = p_tenant AND is_active;
    IF NOT FOUND THEN RAISE EXCEPTION 'Spend policy not found'; END IF;
  END IF;
  RETURN jsonb_build_object('mode', c.mode, 'currency', c.currency, 'secret', spend.read_secret(c.secret_id),
    'company', (SELECT t.name FROM public.tenants t WHERE t.id = p_tenant),
    'employee', CASE WHEN e.id IS NULL THEN NULL ELSE jsonb_build_object('id', e.id, 'first_name', e.first_name, 'last_name', e.last_name,
      'email', e.email, 'phone', e.phone,
      'cardholder_id', (SELECT h.provider_id FROM spend.issuing_cardholders h WHERE h.tenant_id = p_tenant AND h.employee_id = e.id AND h.mode = c.mode)) END,
    'policy', CASE WHEN p.id IS NULL THEN NULL ELSE jsonb_build_object('id', p.id, 'name', p.name, 'period', p.period, 'limit_amount', p.limit_amount,
      'categories', spend.stripe_categories_for((SELECT ec.name FROM hr.expense_categories ec WHERE ec.id = p.category_id))) END);
END;
$$;

-- Our server records what Stripe created or changed
CREATE OR REPLACE FUNCTION spend.issuing_record_card(p_key TEXT, p_tenant UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_mode TEXT; v_card spend.cards; v_status TEXT := p_data->>'status';
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM spend.require_handler(p_tenant);
  SELECT mode INTO v_mode FROM spend.issuing_connectors WHERE tenant_id = p_tenant;
  IF v_status NOT IN ('active', 'inactive', 'canceled') THEN RAISE EXCEPTION 'Unknown card status'; END IF;
  IF nullif(p_data->>'card_id', '') IS NOT NULL THEN
    UPDATE spend.cards SET provider_status = v_status, is_active = v_status = 'active'
    WHERE id = (p_data->>'card_id')::uuid AND tenant_id = p_tenant AND provider = 'stripe' RETURNING * INTO v_card;
    IF NOT FOUND THEN RAISE EXCEPTION 'Card not found'; END IF;
    RETURN to_jsonb(v_card);
  END IF;
  IF coalesce(p_data->>'provider_card_id', '') !~ '^ic_[A-Za-z0-9]{4,}$' THEN RAISE EXCEPTION 'Stripe didn’t return a card'; END IF;
  IF nullif(p_data->>'cardholder_id', '') IS NOT NULL THEN
    INSERT INTO spend.issuing_cardholders (tenant_id, employee_id, mode, provider_id)
    VALUES (p_tenant, (p_data->>'employee_id')::uuid, v_mode, p_data->>'cardholder_id')
    ON CONFLICT (tenant_id, employee_id, mode) DO UPDATE SET provider_id = EXCLUDED.provider_id;
  END IF;
  INSERT INTO spend.cards (tenant_id, employee_id, name, last4, network, card_limit, is_active, provider, provider_card_id, provider_cardholder_id,
    provider_status, provider_mode, exp_month, exp_year, per_txn_limit, monthly_limit, allowed_categories, policy_id)
  VALUES (p_tenant, (p_data->>'employee_id')::uuid, left(btrim(p_data->>'name'), 60), p_data->>'last4',
    CASE WHEN lower(p_data->>'brand') IN ('visa', 'mastercard', 'amex') THEN lower(p_data->>'brand') ELSE 'other' END,
    nullif(p_data->>'monthly_limit', '')::numeric, v_status = 'active', 'stripe', p_data->>'provider_card_id', p_data->>'cardholder_id',
    v_status, v_mode, nullif(p_data->>'exp_month', '')::int, nullif(p_data->>'exp_year', '')::int,
    nullif(p_data->>'per_txn_limit', '')::numeric, nullif(p_data->>'monthly_limit', '')::numeric,
    CASE WHEN jsonb_typeof(p_data->'allowed_categories') = 'array' THEN ARRAY(SELECT jsonb_array_elements_text(p_data->'allowed_categories')) END,
    nullif(p_data->>'policy_id', '')::uuid)
  RETURNING * INTO v_card;
  RETURN to_jsonb(v_card);
END;
$$;

-- Card list for the cards page (issued ones carry their controls)
CREATE OR REPLACE FUNCTION spend.issued_cards(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM spend.require_handler(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'provider_status', c.provider_status, 'provider_mode', c.provider_mode,
    'provider_card_id', c.provider_card_id, 'exp_month', c.exp_month, 'exp_year', c.exp_year, 'per_txn_limit', c.per_txn_limit, 'monthly_limit', c.monthly_limit,
    'allowed_categories', c.allowed_categories, 'policy', (SELECT p.name FROM spend.policies p WHERE p.id = c.policy_id),
    'spent_this_month', coalesce((SELECT sum(a.amount) FROM spend.issuing_authorizations a WHERE a.card_id = c.id AND a.approved
      AND a.created_at >= date_trunc('month', now())), 0)))
    FROM spend.cards c WHERE c.tenant_id = p_tenant AND c.provider = 'stripe'), '[]'::jsonb);
END;
$$;

-- 3. Webhook side (no signed-in person: Stripe calls us). Needs the server key. ------------------

CREATE OR REPLACE FUNCTION spend.issuing_webhook_secret(p_key TEXT, p_tenant UUID)
RETURNS TEXT LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  RETURN (SELECT spend.read_secret(c.webhook_secret_id) FROM spend.issuing_connectors c WHERE c.tenant_id = p_tenant AND c.is_active);
END;
$$;

-- The real-time approve/decline. Amount is in major units of the card currency.
CREATE OR REPLACE FUNCTION spend.issuing_decide(p_key TEXT, p_tenant UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c spend.cards; p spend.policies;
  v_amount NUMERIC := round(coalesce((p_data->>'amount')::numeric, 0), 2);
  v_cat TEXT := p_data->>'merchant_category';
  v_reason TEXT; v_month NUMERIC; v_today NUMERIC;
  v_auth TEXT := left(coalesce(p_data->>'authorization_id', ''), 100);
  v_prior spend.issuing_authorizations;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  IF v_auth = '' THEN RAISE EXCEPTION 'Missing authorization id'; END IF;
  -- Stripe can retry the same request: answer it the same way
  SELECT * INTO v_prior FROM spend.issuing_authorizations WHERE tenant_id = p_tenant AND provider_auth_id = v_auth;
  IF FOUND THEN RETURN jsonb_build_object('approved', v_prior.approved, 'reason', v_prior.reason, 'repeat', true); END IF;

  SELECT * INTO c FROM spend.cards WHERE tenant_id = p_tenant AND provider_card_id = p_data->>'card';
  IF NOT FOUND THEN v_reason := 'Card not known to Get-ly';
  ELSIF NOT c.is_active OR c.provider_status <> 'active' THEN v_reason := 'Card is frozen or cancelled';
  ELSIF v_amount <= 0 THEN v_reason := NULL;  -- zero or refund-type checks pass through
  ELSIF c.per_txn_limit IS NOT NULL AND v_amount > c.per_txn_limit THEN v_reason := 'Over the per-purchase limit';
  ELSIF c.allowed_categories IS NOT NULL AND cardinality(c.allowed_categories) > 0 AND NOT (v_cat = ANY (c.allowed_categories)) THEN
    v_reason := 'Merchant category not allowed on this card';
  END IF;
  IF v_reason IS NULL AND c.id IS NOT NULL AND v_amount > 0 THEN
    SELECT coalesce(sum(amount), 0) INTO v_month FROM spend.issuing_authorizations
      WHERE card_id = c.id AND approved AND created_at >= date_trunc('month', now());
    IF c.monthly_limit IS NOT NULL AND v_month + v_amount > c.monthly_limit THEN v_reason := 'Over the monthly limit'; END IF;
  END IF;
  IF v_reason IS NULL AND c.policy_id IS NOT NULL AND v_amount > 0 THEN
    SELECT * INTO p FROM spend.policies WHERE id = c.policy_id AND is_active;
    IF FOUND AND p.limit_amount IS NOT NULL THEN
      IF p.period = 'item' AND v_amount > p.limit_amount THEN v_reason := 'Over the ' || p.name || ' policy limit';
      ELSIF p.period = 'day' THEN
        SELECT coalesce(sum(amount), 0) INTO v_today FROM spend.issuing_authorizations
          WHERE card_id = c.id AND approved AND created_at >= date_trunc('day', now());
        IF v_today + v_amount > p.limit_amount THEN v_reason := 'Over the ' || p.name || ' daily limit'; END IF;
      END IF;
    END IF;
    IF v_reason IS NULL AND p.id IS NOT NULL AND NOT p.allow_weekend AND extract(isodow FROM now()) >= 6 THEN
      v_reason := p.name || ' doesn’t allow weekend spending';
    END IF;
  END IF;

  INSERT INTO spend.issuing_authorizations (tenant_id, card_id, provider_auth_id, amount, currency, merchant, merchant_category, approved, reason)
  VALUES (p_tenant, c.id, v_auth, v_amount, upper(coalesce(p_data->>'currency', 'USD')), left(p_data->>'merchant', 200), left(v_cat, 100), v_reason IS NULL, v_reason);
  RETURN jsonb_build_object('approved', v_reason IS NULL, 'reason', v_reason);
END;
$$;

-- A Stripe Issuing transaction becomes a card transaction to review, match to a receipt and post
CREATE OR REPLACE FUNCTION spend.issuing_record_txn(p_key TEXT, p_tenant UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c spend.cards; v_id UUID; v_amount NUMERIC := round(coalesce((p_data->>'amount')::numeric, 0), 2);
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  IF coalesce(p_data->>'transaction_id', '') !~ '^ipi_[A-Za-z0-9]{4,}$' THEN RAISE EXCEPTION 'Missing transaction id'; END IF;
  SELECT * INTO c FROM spend.cards WHERE tenant_id = p_tenant AND provider_card_id = p_data->>'card';
  IF NOT FOUND THEN RETURN jsonb_build_object('saved', false, 'reason', 'unknown card'); END IF;
  IF v_amount = 0 THEN RETURN jsonb_build_object('saved', false, 'reason', 'zero amount'); END IF;
  INSERT INTO spend.card_transactions (tenant_id, card_id, txn_date, merchant, amount, external_id, status)
  VALUES (p_tenant, c.id, coalesce((p_data->>'date')::date, current_date),
    left(coalesce(nullif(btrim(p_data->>'merchant'), ''), 'Card purchase'), 200), v_amount, p_data->>'transaction_id', 'open')
  ON CONFLICT (card_id, external_id) DO NOTHING
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('saved', v_id IS NOT NULL, 'id', v_id);
END;
$$;

CREATE OR REPLACE FUNCTION spend.save_issuing_connector(p_tenant UUID, p_mode TEXT, p_currency TEXT, p_secret TEXT DEFAULT NULL, p_webhook_secret TEXT DEFAULT NULL, p_active BOOLEAN DEFAULT true)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c spend.issuing_connectors;
BEGIN
  PERFORM spend.require_admin(p_tenant, 'card issuing');
  IF p_mode NOT IN ('test', 'live') THEN RAISE EXCEPTION 'Choose test or live'; END IF;
  IF coalesce(upper(p_currency), '') !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Choose the card currency'; END IF;
  IF p_secret IS NOT NULL AND p_secret <> '' AND (length(p_secret) > 300 OR p_secret !~ ('^(sk|rk)_' || p_mode || '_[A-Za-z0-9]{8,}$')) THEN
    RAISE EXCEPTION 'Use a Stripe % secret key (it starts with sk_%_ or rk_%_)', p_mode, p_mode, p_mode;
  END IF;
  IF p_webhook_secret IS NOT NULL AND p_webhook_secret <> '' AND p_webhook_secret !~ '^whsec_[A-Za-z0-9+/=]{8,200}$' THEN
    RAISE EXCEPTION 'The webhook signing secret starts with whsec_';
  END IF;
  SELECT * INTO c FROM spend.issuing_connectors WHERE tenant_id = p_tenant FOR UPDATE;
  IF FOUND AND c.mode <> p_mode AND p_secret IS NULL THEN
    RAISE EXCEPTION 'Paste the % key when you switch to % mode', p_mode, p_mode;
  END IF;
  INSERT INTO spend.issuing_connectors (tenant_id, mode, currency, is_active, updated_by, updated_at)
  VALUES (p_tenant, p_mode, upper(p_currency), coalesce(p_active, true), auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET mode = EXCLUDED.mode, currency = EXCLUDED.currency, is_active = EXCLUDED.is_active,
    updated_by = EXCLUDED.updated_by, updated_at = now()
  RETURNING * INTO c;
  UPDATE spend.issuing_connectors SET secret_id = spend.put_secret(c.secret_id, p_secret, 'issuing_key'),
    webhook_secret_id = spend.put_secret(c.webhook_secret_id, p_webhook_secret, 'issuing_webhook')
  WHERE tenant_id = p_tenant;
END;
$$;

CREATE OR REPLACE FUNCTION spend.remove_issuing_connector(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM spend.require_admin(p_tenant, 'card issuing');
  DELETE FROM spend.issuing_connectors WHERE tenant_id = p_tenant;
END;
$$;

-- 4. Duffel travel booking -------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS revenue.trip_bookings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  trip_id UUID NOT NULL REFERENCES revenue.trips(id) ON DELETE CASCADE,
  provider TEXT NOT NULL CHECK (provider IN ('duffel')),
  mode TEXT NOT NULL CHECK (mode IN ('test', 'live')),
  kind TEXT NOT NULL CHECK (kind IN ('flight', 'hotel')),
  order_type TEXT NOT NULL CHECK (order_type IN ('instant', 'hold')),
  provider_order_id TEXT NOT NULL,
  booking_ref TEXT,
  carrier TEXT,
  summary TEXT,
  amount NUMERIC(14,2) NOT NULL CHECK (amount >= 0),
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  out_of_policy BOOLEAN NOT NULL DEFAULT false,
  policy_flags JSONB NOT NULL DEFAULT '[]'::jsonb,
  reason TEXT CHECK (length(reason) <= 1000),
  documents JSONB NOT NULL DEFAULT '[]'::jsonb,
  pay_by TIMESTAMPTZ,
  booked_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, provider_order_id),
  CHECK (NOT out_of_policy OR length(btrim(coalesce(reason, ''))) >= 3)
);
CREATE INDEX IF NOT EXISTS idx_trip_bookings_trip ON revenue.trip_bookings (trip_id);
ALTER TABLE revenue.trip_bookings ENABLE ROW LEVEL SECURITY;  -- read through revenue.trip_partner_bookings

CREATE OR REPLACE FUNCTION revenue.travel_connector(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c revenue.travel_connectors;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM revenue.travel_connectors WHERE tenant_id = p_tenant;
  RETURN CASE WHEN c.tenant_id IS NULL THEN NULL ELSE jsonb_build_object('provider', c.provider, 'mode', c.mode, 'stays_enabled', c.stays_enabled,
    'is_active', c.is_active, 'has_secret', c.secret_id IS NOT NULL, 'updated_at', c.updated_at) END;
END;
$$;

CREATE OR REPLACE FUNCTION revenue.save_travel_connector(p_tenant UUID, p_mode TEXT, p_secret TEXT DEFAULT NULL, p_stays BOOLEAN DEFAULT false, p_active BOOLEAN DEFAULT true)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c revenue.travel_connectors;
BEGIN
  PERFORM spend.require_admin(p_tenant, 'travel booking');
  IF p_mode NOT IN ('test', 'live') THEN RAISE EXCEPTION 'Choose test or live'; END IF;
  IF p_secret IS NOT NULL AND p_secret <> '' AND (length(p_secret) > 300 OR p_secret !~ ('^duffel_' || p_mode || '_[A-Za-z0-9_-]{8,}$')) THEN
    RAISE EXCEPTION 'Use a Duffel % access token (it starts with duffel_%_)', p_mode, p_mode;
  END IF;
  SELECT * INTO c FROM revenue.travel_connectors WHERE tenant_id = p_tenant FOR UPDATE;
  IF FOUND AND c.mode <> p_mode AND p_secret IS NULL THEN RAISE EXCEPTION 'Paste the % token when you switch to % mode', p_mode, p_mode; END IF;
  INSERT INTO revenue.travel_connectors (tenant_id, mode, stays_enabled, is_active, updated_by, updated_at)
  VALUES (p_tenant, p_mode, coalesce(p_stays, false), coalesce(p_active, true), auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET mode = EXCLUDED.mode, stays_enabled = EXCLUDED.stays_enabled, is_active = EXCLUDED.is_active,
    updated_by = EXCLUDED.updated_by, updated_at = now()
  RETURNING * INTO c;
  UPDATE revenue.travel_connectors SET secret_id = spend.put_secret(c.secret_id, p_secret, 'duffel_token') WHERE tenant_id = p_tenant;
END;
$$;

CREATE OR REPLACE FUNCTION revenue.remove_travel_connector(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM spend.require_admin(p_tenant, 'travel booking');
  DELETE FROM revenue.travel_connectors WHERE tenant_id = p_tenant;
END;
$$;

-- Our server only: Duffel token, the trip, the traveller and the travel policy
CREATE OR REPLACE FUNCTION revenue.travel_server_context(p_key TEXT, p_tenant UUID, p_trip UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c revenue.travel_connectors; t revenue.trips; v_access TEXT; e hr.employees;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  SELECT * INTO c FROM revenue.travel_connectors WHERE tenant_id = p_tenant AND is_active;
  IF NOT FOUND OR c.secret_id IS NULL THEN RAISE EXCEPTION 'Travel booking isn’t set up. An owner or admin can connect Duffel in Travel, Booking partner.'; END IF;
  SELECT * INTO t FROM revenue.trips WHERE id = p_trip AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Trip not found'; END IF;
  v_access := revenue.trip_access(t);
  IF v_access IS NULL OR v_access = 'viewer' THEN RAISE EXCEPTION 'Only the traveller or a manager can book this trip'; END IF;
  SELECT * INTO e FROM hr.employees WHERE id = t.employee_id;
  RETURN jsonb_build_object('mode', c.mode, 'stays_enabled', c.stays_enabled, 'secret', spend.read_secret(c.secret_id),
    'trip', jsonb_build_object('id', t.id, 'status', t.status, 'origin_city', t.origin_city, 'destination_city', t.destination_city,
      'destination_country', t.destination_country, 'depart_date', t.depart_date, 'return_date', t.return_date, 'flight_class', t.flight_class,
      'flight_hours', t.flight_hours, 'est_transport', t.est_transport, 'hotel_nightly', t.hotel_nightly, 'nights', t.nights, 'currency', t.currency),
    'traveller', jsonb_build_object('first_name', e.first_name, 'last_name', e.last_name, 'email', e.email, 'phone', e.phone),
    'policy', (SELECT jsonb_build_object('currency', p.currency, 'short_class', p.short_class, 'long_class', p.long_class, 'long_haul_hours', p.long_haul_hours,
      'hotel_caps', jsonb_build_array(p.hotel_cap_1, p.hotel_cap_2, p.hotel_cap_3), 'default_tier', p.default_tier,
      'city_tier', (SELECT ct.tier FROM revenue.travel_city_tiers ct WHERE ct.tenant_id = p_tenant AND lower(ct.city) = lower(t.destination_city) LIMIT 1))
      FROM revenue.travel_policies p WHERE p.tenant_id = p_tenant));
END;
$$;

-- Our server saves a Duffel order on the trip; the trip shows as booked with its reference
CREATE OR REPLACE FUNCTION revenue.record_partner_booking(p_key TEXT, p_tenant UUID, p_trip UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t revenue.trips; v_mode TEXT; b revenue.trip_bookings; v_access TEXT;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO t FROM revenue.trips WHERE id = p_trip AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Trip not found'; END IF;
  v_access := revenue.trip_access(t);
  IF v_access IS NULL OR v_access = 'viewer' THEN RAISE EXCEPTION 'Only the traveller or a manager can book this trip'; END IF;
  IF coalesce((p_data->>'out_of_policy')::boolean, false) AND length(btrim(coalesce(p_data->>'reason', ''))) < 3 THEN
    RAISE EXCEPTION 'This fare is outside the travel policy. Add a reason to book it.';
  END IF;
  SELECT mode INTO v_mode FROM revenue.travel_connectors WHERE tenant_id = p_tenant;
  INSERT INTO revenue.trip_bookings (tenant_id, trip_id, provider, mode, kind, order_type, provider_order_id, booking_ref, carrier, summary,
    amount, currency, out_of_policy, policy_flags, reason, documents, pay_by, booked_by)
  VALUES (p_tenant, p_trip, 'duffel', coalesce(v_mode, 'test'), coalesce(p_data->>'kind', 'flight'), coalesce(p_data->>'order_type', 'instant'),
    left(p_data->>'provider_order_id', 100), left(p_data->>'booking_ref', 100), left(p_data->>'carrier', 100), left(p_data->>'summary', 500),
    round((p_data->>'amount')::numeric, 2), upper(p_data->>'currency'), coalesce((p_data->>'out_of_policy')::boolean, false),
    coalesce(p_data->'policy_flags', '[]'::jsonb), nullif(btrim(p_data->>'reason'), ''), coalesce(p_data->'documents', '[]'::jsonb),
    nullif(p_data->>'pay_by', '')::timestamptz, auth.uid())
  RETURNING * INTO b;
  IF t.status IN ('approved', 'booked') AND b.booking_ref IS NOT NULL THEN
    UPDATE revenue.trips SET status = 'booked', booking_ref = left(b.booking_ref, 200), booked_with = left('Duffel' || coalesce(', ' || b.carrier, ''), 100),
      updated_at = now() WHERE id = p_trip;
  END IF;
  RETURN to_jsonb(b) - 'tenant_id';
END;
$$;

CREATE OR REPLACE FUNCTION revenue.trip_partner_bookings(p_tenant UUID, p_trip UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE t revenue.trips;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO t FROM revenue.trips WHERE id = p_trip AND tenant_id = p_tenant;
  IF NOT FOUND OR revenue.trip_access(t) IS NULL THEN RAISE EXCEPTION 'Trip not found'; END IF;
  RETURN jsonb_build_object('connector', revenue.travel_connector(p_tenant),
    'bookings', coalesce((SELECT jsonb_agg(to_jsonb(b) - 'tenant_id' ORDER BY b.created_at DESC) FROM revenue.trip_bookings b WHERE b.trip_id = p_trip), '[]'::jsonb));
END;
$$;

-- 5. Grants ------------------------------------------------------------------------------------

REVOKE ALL ON FUNCTION spend.issuing_secret_cleanup() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION revenue.travel_secret_cleanup() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION spend.put_secret(UUID, TEXT, TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION spend.read_secret(UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION spend.require_admin(UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION spend.stripe_categories_for(TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION spend.issuing_connector(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION spend.save_issuing_connector(UUID, TEXT, TEXT, TEXT, TEXT, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION spend.remove_issuing_connector(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION spend.issuing_server_context(TEXT, UUID, UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION spend.issuing_record_card(TEXT, UUID, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION spend.issued_cards(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION spend.issuing_webhook_secret(TEXT, UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION spend.issuing_decide(TEXT, UUID, JSONB) FROM PUBLIC;
REVOKE ALL ON FUNCTION spend.issuing_record_txn(TEXT, UUID, JSONB) FROM PUBLIC;
REVOKE ALL ON FUNCTION revenue.travel_connector(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION revenue.save_travel_connector(UUID, TEXT, TEXT, BOOLEAN, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION revenue.remove_travel_connector(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION revenue.travel_server_context(TEXT, UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION revenue.record_partner_booking(TEXT, UUID, UUID, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION revenue.trip_partner_bookings(UUID, UUID) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION spend.require_admin(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION spend.stripe_categories_for(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION spend.issuing_connector(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION spend.save_issuing_connector(UUID, TEXT, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION spend.remove_issuing_connector(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION spend.issuing_server_context(TEXT, UUID, UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION spend.issuing_record_card(TEXT, UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION spend.issued_cards(UUID) TO authenticated;
-- The Stripe webhook has no signed-in person, so these three are reachable with the anon key,
-- but each one refuses anything without the server key (EINVOICE_SERVER_KEY).
GRANT EXECUTE ON FUNCTION spend.issuing_webhook_secret(TEXT, UUID) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION spend.issuing_decide(TEXT, UUID, JSONB) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION spend.issuing_record_txn(TEXT, UUID, JSONB) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION revenue.travel_connector(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION revenue.save_travel_connector(UUID, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION revenue.remove_travel_connector(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION revenue.travel_server_context(TEXT, UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION revenue.record_partner_booking(TEXT, UUID, UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION revenue.trip_partner_bookings(UUID, UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
