-- 876: Customer refer-a-friend (Marketing) and partner affiliate links (Partners). Rounds 8-9.
--
-- Reuses what is there, nothing is duplicated:
--   * The friend's discount is an ordinary commerce.discount_codes row (one per referrer, one use per customer), so
--     checkout, POS and the discount list treat it like any other code. No checkout file is changed.
--   * Affiliate partners are market.partners. Affiliate commission is a market.commissions row (new basis 'affiliate'),
--     so it lands on the existing commission statements, becomes a bill with market.bill_statement and is paid in
--     Accounting like every other partner commission. (market.payouts is the seller marketplace payout run and is not
--     used for partners; partner payouts are statements -> bills.)
--
-- Refer a friend (schema marketing)
--   * marketing.referral_settings: on/off, the friend's offer (percent or fixed, minimum order), the referrer's reward
--     (a single-use coupon, or store credit as a promo gift card on the referrer's customer record), reward limit per
--     30 days. Store credit needs an expense account (the reward is a marketing cost: debit expense, credit the gift
--     card liability account) and the shop selling in the company currency.
--   * marketing.referral_codes: one per customer, linked to its commerce.discount_codes row. Share link /api/r/<code>
--     counts a visit and sends the friend to the shop (cookie gly_ref holds the code for 30 days).
--   * marketing.referrals: one row per friend who used a code, made when the code is redeemed at checkout.
--   * Abuse guards, in a BEFORE INSERT trigger on commerce.discount_redemptions (the checkout stops with a plain
--     message): no use of your own code (same customer, same email ignoring case, +tags and Gmail dots, or same phone);
--     first order only (no earlier order by that customer or email); a friend can be referred once. On top: a reward
--     limit per referrer per 30 days, and the reward only after the order is paid.
--   * Reward: a deferred trigger on commerce.orders issues it when the friend's order is paid (paid, packed or shipped).
--     If the order is cancelled or refunded first, the referral is rejected; if after, an unused reward is taken back
--     (coupon switched off, store credit voided with a reversing journal entry). A reward that could not be issued
--     (for example no expense account yet) stays pending with the reason and can be issued again from the page.
--
-- Affiliate links (schema market)
--   * market.affiliate_settings: cookie days (default 30) and hold days (default 14) before a sale earns commission.
--   * market.affiliate_links: a code per link (unique across Get-ly, used in /api/a/<code>), destination, optional rate
--     (else the partner's rate via market.rate_for) and an optional coupon from commerce.discount_codes.
--   * market.affiliate_clicks: the redirect route /api/a/<code> records the click (hashed IP, same visitor within 30
--     minutes counts once, at most 30 recorded clicks per hour per visitor) and sets cookie gly_aff (the click token,
--     HttpOnly) for the cookie days.
--   * market.affiliate_conversions: a sale tied to a link. Sources: the storefront calls /api/a/attach after checkout
--     (cookie, follow-up for builder 873), the link's coupon used on an order (automatic trigger), a new subscription
--     for a customer an affiliate brought in within the cookie window (automatic trigger), or staff add one by order or
--     subscription number. Pending until the hold has passed and the order is still paid (or the subscription active);
--     then approved and a market.commissions row is written. A refund or cancellation before that reverses it; after
--     that, commission not yet on a statement is taken off again. Sales by the partner themselves are reversed.
--   * Commission base: order subtotal after discount, less refunds, without shipping and tax; a subscription's first
--     period (lines x quantity, setup fees excluded). Only sales in the company currency are counted.
--   * market.calc_commissions (run by "Work out again" and every new statement) now also settles affiliate sales, and
--     its clean-up leaves affiliate rows alone. commission_data and the partner portal show affiliate lines.
--
-- Staff RPCs (p_tenant first, SECURITY DEFINER, search_path ''):
--   marketing.referral_overview, referral_save_settings, referral_code_create, referral_codes_bulk, referral_code_delete,
--   referral_action ('issue', 'reject', 'reverse')
--   market.affiliate_data, affiliate_save_link, affiliate_delete_link, affiliate_save_settings, affiliate_add_conversion,
--   affiliate_reverse, affiliate_settle (also run by calc_commissions)
-- Public (anon): marketing.affiliate_click, marketing.affiliate_attach, marketing.referral_visit (called by the API
-- routes through serverRpc), market.portal (now with an 'affiliate' block).

-- Shared constraints: append only ----------------------------------------------------------------------------------

ALTER TABLE market.commissions ALTER COLUMN registration_id DROP NOT NULL;

DO $$
DECLARE
  v_def TEXT;
  v_vals TEXT[];
BEGIN
  -- market.commissions.basis gets 'affiliate'
  SELECT pg_get_constraintdef(oid) INTO v_def FROM pg_constraint
    WHERE conrelid = 'market.commissions'::regclass AND conname = 'commissions_basis_check';
  IF v_def IS NOT NULL AND v_def NOT LIKE '%''affiliate''%' THEN
    v_vals := ARRAY(SELECT m[1] FROM regexp_matches(v_def, '''([^'']+)''', 'g') m) || 'affiliate'::text;
    ALTER TABLE market.commissions DROP CONSTRAINT commissions_basis_check;
    EXECUTE format('ALTER TABLE market.commissions ADD CONSTRAINT commissions_basis_check CHECK (basis = ANY (%L::text[]))', v_vals);
  END IF;
  -- commerce.gift_cards.paid_by gets 'promo' (store credit given as a reward, paid for by the business)
  SELECT pg_get_constraintdef(oid) INTO v_def FROM pg_constraint
    WHERE conrelid = 'commerce.gift_cards'::regclass AND conname = 'gift_cards_paid_by_check';
  IF v_def IS NOT NULL AND v_def NOT LIKE '%''promo''%' THEN
    v_vals := ARRAY(SELECT m[1] FROM regexp_matches(v_def, '''([^'']+)''', 'g') m) || 'promo'::text;
    ALTER TABLE commerce.gift_cards DROP CONSTRAINT gift_cards_paid_by_check;
    EXECUTE format('ALTER TABLE commerce.gift_cards ADD CONSTRAINT gift_cards_paid_by_check CHECK (paid_by = ANY (%L::text[]))', v_vals);
  END IF;
END $$;

-- Refer a friend: tables -------------------------------------------------------------------------------------------

CREATE TABLE marketing.referral_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  enabled BOOLEAN NOT NULL DEFAULT false,
  friend_kind TEXT NOT NULL DEFAULT 'percent' CHECK (friend_kind IN ('percent', 'fixed')),
  friend_value NUMERIC(12, 2) NOT NULL DEFAULT 10 CHECK (friend_value > 0),
  friend_min_subtotal NUMERIC(12, 2) CHECK (friend_min_subtotal IS NULL OR friend_min_subtotal > 0),
  reward_kind TEXT NOT NULL DEFAULT 'coupon' CHECK (reward_kind IN ('coupon', 'credit')),
  reward_coupon_kind TEXT NOT NULL DEFAULT 'percent' CHECK (reward_coupon_kind IN ('percent', 'fixed')),
  reward_value NUMERIC(12, 2) NOT NULL DEFAULT 10 CHECK (reward_value > 0),
  reward_account_id UUID REFERENCES accounting.accounts(id) ON DELETE SET NULL,
  max_rewards_30d INT NOT NULL DEFAULT 10 CHECK (max_rewards_30d BETWEEN 1 AND 1000),
  share_message TEXT CHECK (char_length(share_message) <= 500),
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (friend_kind <> 'percent' OR friend_value <= 100),
  CHECK (reward_kind <> 'coupon' OR reward_coupon_kind <> 'percent' OR reward_value <= 100)
);

CREATE TABLE marketing.referral_codes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES accounting.customers(id) ON DELETE CASCADE,
  discount_code_id UUID NOT NULL UNIQUE REFERENCES commerce.discount_codes(id) ON DELETE CASCADE,
  code TEXT NOT NULL,
  active BOOLEAN NOT NULL DEFAULT true,
  visits INT NOT NULL DEFAULT 0,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, customer_id),
  UNIQUE (tenant_id, code)
);

CREATE TABLE marketing.referrals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  referral_code_id UUID NOT NULL REFERENCES marketing.referral_codes(id) ON DELETE CASCADE,
  referrer_customer_id UUID REFERENCES accounting.customers(id) ON DELETE SET NULL,
  friend_email TEXT,
  friend_key TEXT NOT NULL,
  friend_customer_id UUID REFERENCES accounting.customers(id) ON DELETE SET NULL,
  order_id UUID UNIQUE REFERENCES commerce.orders(id) ON DELETE SET NULL,
  order_number INT,
  order_total NUMERIC(14, 2),
  currency TEXT,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'rewarded', 'rejected', 'reversed')),
  reason TEXT CHECK (char_length(reason) <= 500),
  reward_kind TEXT CHECK (reward_kind IN ('coupon', 'credit')),
  reward_value NUMERIC(12, 2),
  reward_code TEXT,
  reward_discount_code_id UUID REFERENCES commerce.discount_codes(id) ON DELETE SET NULL,
  reward_gift_card_id UUID REFERENCES commerce.gift_cards(id) ON DELETE SET NULL,
  rewarded_at TIMESTAMPTZ,
  decided_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX uq_marketing_referrals_friend ON marketing.referrals (tenant_id, friend_key) WHERE status <> 'rejected';
CREATE INDEX idx_marketing_referrals_code ON marketing.referrals (referral_code_id, created_at DESC);
CREATE INDEX idx_marketing_referrals_referrer ON marketing.referrals (referrer_customer_id, rewarded_at);
CREATE INDEX idx_marketing_referrals_tenant ON marketing.referrals (tenant_id, created_at DESC);
CREATE INDEX idx_marketing_referrals_reward_code ON marketing.referrals (reward_discount_code_id);
CREATE INDEX idx_marketing_referrals_reward_card ON marketing.referrals (reward_gift_card_id);
CREATE INDEX idx_marketing_referrals_friend_customer ON marketing.referrals (friend_customer_id);
CREATE INDEX idx_marketing_referral_codes_customer ON marketing.referral_codes (customer_id);
CREATE UNIQUE INDEX uq_marketing_referral_codes_code ON marketing.referral_codes (code);
CREATE INDEX idx_marketing_referral_settings_account ON marketing.referral_settings (reward_account_id);

-- Affiliates: tables -----------------------------------------------------------------------------------------------

CREATE TABLE market.affiliate_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  cookie_days INT NOT NULL DEFAULT 30 CHECK (cookie_days BETWEEN 1 AND 365),
  hold_days INT NOT NULL DEFAULT 14 CHECK (hold_days BETWEEN 0 AND 120),
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE market.affiliate_links (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  partner_id UUID NOT NULL REFERENCES market.partners(id) ON DELETE CASCADE,
  code TEXT NOT NULL CHECK (code ~ '^[a-z0-9][a-z0-9-]{2,39}$'),
  name TEXT NOT NULL CHECK (char_length(btrim(name)) BETWEEN 1 AND 120),
  destination TEXT CHECK (char_length(destination) <= 500),
  commission_pct NUMERIC(7, 3) CHECK (commission_pct IS NULL OR commission_pct BETWEEN 0 AND 100),
  discount_code_id UUID REFERENCES commerce.discount_codes(id) ON DELETE SET NULL,
  active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX uq_market_affiliate_links_code ON market.affiliate_links (code);
CREATE INDEX idx_market_affiliate_links_tenant ON market.affiliate_links (tenant_id, partner_id);
CREATE INDEX idx_market_affiliate_links_partner ON market.affiliate_links (partner_id);
CREATE INDEX idx_market_affiliate_links_coupon ON market.affiliate_links (discount_code_id) WHERE discount_code_id IS NOT NULL;

CREATE TABLE market.affiliate_clicks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  link_id UUID NOT NULL REFERENCES market.affiliate_links(id) ON DELETE CASCADE,
  token TEXT NOT NULL UNIQUE CHECK (token ~ '^[0-9a-f]{32}$'),
  ip_hash TEXT CHECK (char_length(ip_hash) <= 64),
  user_agent TEXT CHECK (char_length(user_agent) <= 200),
  referrer TEXT CHECK (char_length(referrer) <= 300),
  order_id UUID REFERENCES commerce.orders(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_market_affiliate_clicks_link ON market.affiliate_clicks (link_id, created_at DESC);
CREATE INDEX idx_market_affiliate_clicks_ip ON market.affiliate_clicks (ip_hash, created_at DESC);
CREATE INDEX idx_market_affiliate_clicks_tenant ON market.affiliate_clicks (tenant_id, created_at DESC);
CREATE INDEX idx_market_affiliate_clicks_order ON market.affiliate_clicks (order_id) WHERE order_id IS NOT NULL;

CREATE TABLE market.affiliate_conversions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  link_id UUID NOT NULL REFERENCES market.affiliate_links(id) ON DELETE CASCADE,
  partner_id UUID NOT NULL REFERENCES market.partners(id) ON DELETE CASCADE,
  click_id UUID REFERENCES market.affiliate_clicks(id) ON DELETE SET NULL,
  via TEXT NOT NULL CHECK (via IN ('cookie', 'coupon', 'customer', 'manual')),
  order_id UUID REFERENCES commerce.orders(id) ON DELETE SET NULL,
  subscription_id UUID REFERENCES billing.subscriptions(id) ON DELETE SET NULL,
  customer_id UUID REFERENCES accounting.customers(id) ON DELETE SET NULL,
  email TEXT,
  amount NUMERIC(14, 2) NOT NULL DEFAULT 0,
  currency TEXT,
  commission_pct NUMERIC(7, 3) NOT NULL DEFAULT 0,
  commission NUMERIC(14, 2) NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'reversed')),
  reason TEXT CHECK (char_length(reason) <= 300),
  decided_at TIMESTAMPTZ,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (order_id IS NOT NULL OR subscription_id IS NOT NULL OR status = 'reversed')
);
CREATE UNIQUE INDEX uq_market_affiliate_conv_order ON market.affiliate_conversions (order_id) WHERE order_id IS NOT NULL;
CREATE UNIQUE INDEX uq_market_affiliate_conv_sub ON market.affiliate_conversions (subscription_id) WHERE subscription_id IS NOT NULL;
CREATE INDEX idx_market_affiliate_conv_link ON market.affiliate_conversions (link_id, created_at DESC);
CREATE INDEX idx_market_affiliate_conv_partner ON market.affiliate_conversions (partner_id);
CREATE INDEX idx_market_affiliate_conv_tenant ON market.affiliate_conversions (tenant_id, status, created_at DESC);
CREATE INDEX idx_market_affiliate_conv_customer ON market.affiliate_conversions (customer_id, created_at DESC);
CREATE INDEX idx_market_affiliate_conv_click ON market.affiliate_conversions (click_id);

ALTER TABLE market.commissions ADD COLUMN IF NOT EXISTS affiliate_conversion_id UUID
  REFERENCES market.affiliate_conversions(id) ON DELETE CASCADE;
CREATE UNIQUE INDEX IF NOT EXISTS uq_market_commissions_affiliate ON market.commissions (affiliate_conversion_id)
  WHERE affiliate_conversion_id IS NOT NULL;

-- Security ---------------------------------------------------------------------------------------------------------

DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['marketing.referral_settings', 'marketing.referral_codes', 'marketing.referrals',
    'market.affiliate_settings', 'market.affiliate_links', 'market.affiliate_clicks', 'market.affiliate_conversions'] LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('CREATE POLICY tenant_rows ON %s FOR SELECT TO authenticated
      USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())))', t);
    EXECUTE format('REVOKE ALL ON %s FROM public, anon', t);
    EXECUTE format('GRANT SELECT ON %s TO authenticated', t);
  END LOOP;
END $$;

-- Refer a friend: helpers ------------------------------------------------------------------------------------------

-- "Sam.Lee+shop@gmail.com" and "samlee@googlemail.com" are the same person
CREATE FUNCTION marketing.ref_email_key(p_email TEXT)
RETURNS TEXT
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  v TEXT := lower(btrim(coalesce(p_email, '')));
  v_local TEXT;
  v_domain TEXT;
BEGIN
  IF position('@' IN v) = 0 THEN RETURN nullif(v, ''); END IF;
  v_local := split_part(v, '@', 1);
  v_domain := split_part(v, '@', 2);
  v_local := split_part(v_local, '+', 1);
  IF v_domain IN ('gmail.com', 'googlemail.com') THEN
    v_local := replace(v_local, '.', '');
    v_domain := 'gmail.com';
  END IF;
  RETURN v_local || '@' || v_domain;
END;
$$;

CREATE FUNCTION marketing.ref_phone_key(p_phone TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT CASE WHEN length(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g')) >= 7
  THEN right(regexp_replace(p_phone, '\D', '', 'g'), 9) END $$;

CREATE FUNCTION marketing.referral_settings_for(p_tenant UUID)
RETURNS marketing.referral_settings
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(
    (SELECT s FROM marketing.referral_settings s WHERE s.tenant_id = p_tenant),
    ROW(p_tenant, false, 'percent', 10, NULL, 'coupon', 'percent', 10, NULL, 10, NULL, NULL, now())::marketing.referral_settings)
$$;

CREATE FUNCTION marketing.ref_random(p_len INT)
RETURNS TEXT
LANGUAGE sql VOLATILE SET search_path = ''
AS $$
  SELECT string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', 1 + (get_byte(b, i) % 32), 1), '')
  FROM (SELECT extensions.gen_random_bytes(p_len) AS b) x, generate_series(0, p_len - 1) i
$$;

-- Issue the referrer's reward for one pending referral whose order is paid. Raises with a plain message if it can't.
CREATE FUNCTION marketing.referral_issue(p_referral UUID)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r marketing.referrals;
  o commerce.orders;
  st marketing.referral_settings;
  ref accounting.customers;
  v_recent INT;
  v_code TEXT;
  v_dc UUID;
  v_card UUID;
  v_entry UUID;
  v_shop_currency TEXT;
BEGIN
  SELECT * INTO r FROM marketing.referrals WHERE id = p_referral FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Referral not found'; END IF;
  IF r.status <> 'pending' THEN RETURN r.status; END IF;
  SELECT * INTO o FROM commerce.orders WHERE id = r.order_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'The friend''s order is no longer there'; END IF;
  IF o.status NOT IN ('paid', 'packed', 'shipped') THEN RAISE EXCEPTION 'The friend''s order isn''t paid yet'; END IF;
  st := marketing.referral_settings_for(r.tenant_id);
  SELECT * INTO ref FROM accounting.customers WHERE id = r.referrer_customer_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'The referrer''s customer record is gone'; END IF;

  SELECT count(*) INTO v_recent FROM marketing.referrals
    WHERE referrer_customer_id = ref.id AND status = 'rewarded' AND rewarded_at > now() - interval '30 days';
  IF v_recent >= st.max_rewards_30d THEN
    UPDATE marketing.referrals SET status = 'rejected',
      reason = format('%s already had %s rewards in the last 30 days, the limit', ref.name, v_recent)
      WHERE id = r.id;
    RETURN 'rejected';
  END IF;

  IF st.reward_kind = 'coupon' THEN
    LOOP
      v_code := 'THANKS-' || marketing.ref_random(6);
      EXIT WHEN NOT EXISTS (SELECT 1 FROM commerce.discount_codes WHERE tenant_id = r.tenant_id AND code = v_code);
    END LOOP;
    INSERT INTO commerce.discount_codes (tenant_id, code, kind, value, usage_limit, per_customer_limit, applies_to, active, note, created_by)
      VALUES (r.tenant_id, v_code, st.reward_coupon_kind, st.reward_value, 1, 1, 'all', true,
        left('Refer a friend reward for ' || ref.name, 200), auth.uid())
      RETURNING id INTO v_dc;
  ELSE
    IF st.reward_account_id IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = st.reward_account_id
        AND tenant_id = r.tenant_id AND type = 'expense' AND is_active AND NOT is_cash) THEN
      RAISE EXCEPTION 'Choose the expense account for store credit rewards in referral settings';
    END IF;
    SELECT currency INTO v_shop_currency FROM commerce.settings WHERE tenant_id = r.tenant_id;
    IF coalesce(v_shop_currency, accounting.base_currency(r.tenant_id)) <> accounting.base_currency(r.tenant_id) THEN
      RAISE EXCEPTION 'Store credit rewards work when the shop sells in your company currency';
    END IF;
    LOOP
      v_code := 'REWARD' || marketing.ref_random(10);
      EXIT WHEN NOT EXISTS (SELECT 1 FROM commerce.gift_cards WHERE tenant_id = r.tenant_id AND code = v_code);
    END LOOP;
    v_entry := accounting.insert_entry(r.tenant_id, current_date, 'Referral reward ' || right(v_code, 4), 'manual', NULL, NULL,
      jsonb_build_array(
        jsonb_build_object('account_id', st.reward_account_id, 'debit', st.reward_value),
        jsonb_build_object('account_id', commerce.gift_card_account(r.tenant_id), 'credit', st.reward_value)));
    INSERT INTO commerce.gift_cards (tenant_id, code, initial_balance, current_balance, currency, customer_id, paid_by,
        journal_entry_id, note, created_by)
      VALUES (r.tenant_id, v_code, st.reward_value, st.reward_value, accounting.base_currency(r.tenant_id), ref.id, 'promo',
        v_entry, left('Refer a friend reward, order #' || o.number, 300), auth.uid())
      RETURNING id INTO v_card;
    INSERT INTO commerce.gift_card_ledger (tenant_id, gift_card_id, kind, amount, balance_after, journal_entry_id, created_by)
      VALUES (r.tenant_id, v_card, 'issue', st.reward_value, st.reward_value, v_entry, auth.uid());
  END IF;

  UPDATE marketing.referrals SET status = 'rewarded', reason = NULL, reward_kind = st.reward_kind,
      reward_value = st.reward_value, reward_code = v_code, reward_discount_code_id = v_dc, reward_gift_card_id = v_card,
      rewarded_at = now(), order_total = o.total
    WHERE id = r.id;
  RETURN 'rewarded';
END;
$$;

-- Take back a reward that has not been used. Returns false when it was already used.
CREATE FUNCTION marketing.referral_take_back(p_referral UUID, p_reason TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r marketing.referrals;
  g commerce.gift_cards;
  v_acct UUID;
BEGIN
  SELECT * INTO r FROM marketing.referrals WHERE id = p_referral FOR UPDATE;
  IF NOT FOUND OR r.status <> 'rewarded' THEN RETURN false; END IF;
  IF r.reward_discount_code_id IS NOT NULL THEN
    IF EXISTS (SELECT 1 FROM commerce.discount_redemptions WHERE code_id = r.reward_discount_code_id) THEN RETURN false; END IF;
    UPDATE commerce.discount_codes SET active = false, updated_at = now() WHERE id = r.reward_discount_code_id;
  ELSIF r.reward_gift_card_id IS NOT NULL THEN
    SELECT * INTO g FROM commerce.gift_cards WHERE id = r.reward_gift_card_id FOR UPDATE;
    IF FOUND THEN
      IF g.status <> 'active' OR g.current_balance < g.initial_balance THEN RETURN false; END IF;
      -- The expense account the reward was charged to, from its own journal entry
      SELECT l.account_id INTO v_acct FROM accounting.journal_lines l
        WHERE l.entry_id = g.journal_entry_id AND l.debit > 0 ORDER BY l.debit DESC LIMIT 1;
      IF v_acct IS NULL THEN RAISE EXCEPTION 'The reward''s journal entry was not found'; END IF;
      PERFORM accounting.insert_entry(r.tenant_id, current_date, 'Referral reward taken back ' || right(g.code, 4), 'manual', NULL,
        g.journal_entry_id, jsonb_build_array(
          jsonb_build_object('account_id', commerce.gift_card_account(r.tenant_id), 'debit', g.initial_balance),
          jsonb_build_object('account_id', v_acct, 'credit', g.initial_balance)));
      UPDATE commerce.gift_cards SET status = 'void' WHERE id = g.id;
    END IF;
  END IF;
  UPDATE marketing.referrals SET status = 'reversed', reason = left(p_reason, 500) WHERE id = r.id;
  RETURN true;
END;
$$;

-- Refer a friend: triggers -----------------------------------------------------------------------------------------

-- Runs inside checkout (and POS) when any code is redeemed. Only referral codes are checked.
CREATE FUNCTION marketing.referral_on_redemption()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c marketing.referral_codes;
  ref accounting.customers;
  o commerce.orders;
  v_email TEXT;
  v_key TEXT;
BEGIN
  SELECT * INTO c FROM marketing.referral_codes WHERE discount_code_id = NEW.code_id;
  IF NOT FOUND THEN RETURN NEW; END IF;
  SELECT * INTO ref FROM accounting.customers WHERE id = c.customer_id;
  SELECT * INTO o FROM commerce.orders WHERE id = NEW.order_id;
  v_email := coalesce(NEW.email, o.email);
  v_key := marketing.ref_email_key(v_email);
  IF v_key IS NULL THEN RAISE EXCEPTION 'Add your email address to use a referral code'; END IF;

  IF NEW.customer_id = ref.id OR o.customer_id = ref.id
     OR v_key = marketing.ref_email_key(ref.email)
     OR (marketing.ref_phone_key(o.phone) IS NOT NULL AND marketing.ref_phone_key(o.phone) = marketing.ref_phone_key(ref.phone)) THEN
    RAISE EXCEPTION 'You can''t use your own referral code';
  END IF;
  IF EXISTS (
    SELECT 1 FROM commerce.orders x
    WHERE x.tenant_id = NEW.tenant_id AND x.id <> NEW.order_id AND x.status <> 'cancelled'
      AND ((NEW.customer_id IS NOT NULL AND x.customer_id = NEW.customer_id)
        OR lower(x.email) = lower(v_email) OR marketing.ref_email_key(x.email) = v_key)
  ) OR EXISTS (
    SELECT 1 FROM marketing.referrals WHERE tenant_id = NEW.tenant_id AND friend_key = v_key AND status <> 'rejected'
  ) THEN
    RAISE EXCEPTION 'This referral code is for a first order only';
  END IF;

  INSERT INTO marketing.referrals (tenant_id, referral_code_id, referrer_customer_id, friend_email, friend_key,
      friend_customer_id, order_id, order_number, order_total, currency)
    VALUES (NEW.tenant_id, c.id, ref.id, left(v_email, 254), v_key, coalesce(NEW.customer_id, o.customer_id), NEW.order_id,
      o.number, o.total, o.currency);
  RETURN NEW;
END;
$$;

CREATE TRIGGER referral_redemption_check BEFORE INSERT ON commerce.discount_redemptions
  FOR EACH ROW EXECUTE FUNCTION marketing.referral_on_redemption();

-- When the friend's order is paid: reward. Cancelled or refunded: reject, or take back an unused reward.
-- Never stops the payment itself: problems are written on the referral.
CREATE FUNCTION marketing.referral_on_order()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r marketing.referrals;
  o commerce.orders;
BEGIN
  SELECT * INTO r FROM marketing.referrals WHERE order_id = NEW.id;
  IF NOT FOUND THEN RETURN NULL; END IF;
  -- The row as it is now (deferred: it may have changed again since this event)
  SELECT * INTO o FROM commerce.orders WHERE id = NEW.id;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF o.status IN ('paid', 'packed', 'shipped') AND r.status = 'pending' THEN
    BEGIN
      PERFORM marketing.referral_issue(r.id);
    EXCEPTION WHEN others THEN
      UPDATE marketing.referrals SET reason = left('Reward not issued yet: ' || SQLERRM, 500) WHERE id = r.id;
    END;
  ELSIF o.status IN ('cancelled', 'refunded') THEN
    IF r.status = 'pending' THEN
      UPDATE marketing.referrals SET status = 'rejected', reason = 'The friend''s order was cancelled or refunded' WHERE id = r.id;
    ELSIF r.status = 'rewarded' THEN
      BEGIN
        IF NOT marketing.referral_take_back(r.id, 'The friend''s order was refunded, so the unused reward was taken back') THEN
          UPDATE marketing.referrals SET reason = 'The friend''s order was refunded after the reward was used' WHERE id = r.id;
        END IF;
      EXCEPTION WHEN others THEN
        UPDATE marketing.referrals SET reason = left('The friend''s order was refunded. Taking the reward back failed: ' || SQLERRM, 500) WHERE id = r.id;
      END;
    END IF;
  END IF;
  RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER referral_order_paid AFTER INSERT OR UPDATE OF status ON commerce.orders
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION marketing.referral_on_order();

-- Refer a friend: staff RPCs ---------------------------------------------------------------------------------------

CREATE FUNCTION marketing.referral_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_role TEXT := marketing.role_in(p_tenant);
  st marketing.referral_settings;
  result JSON;
BEGIN
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  st := marketing.referral_settings_for(p_tenant);
  SELECT json_build_object(
    'settings', json_build_object('enabled', st.enabled, 'friend_kind', st.friend_kind, 'friend_value', st.friend_value,
      'friend_min_subtotal', st.friend_min_subtotal, 'reward_kind', st.reward_kind, 'reward_coupon_kind', st.reward_coupon_kind,
      'reward_value', st.reward_value, 'reward_account_id', st.reward_account_id, 'max_rewards_30d', st.max_rewards_30d,
      'share_message', st.share_message),
    'shop', (SELECT json_build_object('slug', slug, 'enabled', enabled, 'currency', currency) FROM commerce.settings WHERE tenant_id = p_tenant),
    'currency', coalesce((SELECT currency FROM commerce.settings WHERE tenant_id = p_tenant), accounting.base_currency(p_tenant)),
    'stats', (SELECT json_build_object(
        'codes', (SELECT count(*) FROM marketing.referral_codes WHERE tenant_id = p_tenant AND active),
        'visits', (SELECT coalesce(sum(visits), 0) FROM marketing.referral_codes WHERE tenant_id = p_tenant),
        'friends', count(*) FILTER (WHERE r.status <> 'rejected'),
        'pending', count(*) FILTER (WHERE r.status = 'pending'),
        'rewarded', count(*) FILTER (WHERE r.status = 'rewarded'),
        'rejected', count(*) FILTER (WHERE r.status IN ('rejected', 'reversed')),
        'reward_value', coalesce(sum(r.reward_value) FILTER (WHERE r.status = 'rewarded' AND r.reward_kind = 'credit'), 0),
        'coupons_used', (SELECT count(*) FROM marketing.referrals x JOIN commerce.discount_redemptions d ON d.code_id = x.reward_discount_code_id
                         WHERE x.tenant_id = p_tenant),
        'revenue', coalesce(sum(o.total - coalesce(o.refunded, 0)) FILTER (WHERE o.status IN ('paid', 'packed', 'shipped')), 0))
      FROM marketing.referrals r LEFT JOIN commerce.orders o ON o.id = r.order_id WHERE r.tenant_id = p_tenant),
    'codes', coalesce((SELECT json_agg(x ORDER BY x.friends DESC, x.created_at DESC) FROM (
      SELECT rc.id, rc.code, rc.active, rc.visits, rc.created_at, rc.customer_id, cu.name AS customer, cu.email,
        (SELECT count(*) FROM marketing.referrals r WHERE r.referral_code_id = rc.id AND r.status <> 'rejected') AS friends,
        (SELECT count(*) FROM marketing.referrals r WHERE r.referral_code_id = rc.id AND r.status = 'rewarded') AS rewarded,
        (SELECT coalesce(sum(o.total), 0) FROM marketing.referrals r JOIN commerce.orders o ON o.id = r.order_id
          WHERE r.referral_code_id = rc.id AND o.status IN ('paid', 'packed', 'shipped')) AS revenue
      FROM marketing.referral_codes rc JOIN accounting.customers cu ON cu.id = rc.customer_id
      WHERE rc.tenant_id = p_tenant ORDER BY rc.created_at DESC LIMIT 2000) x), '[]'::json),
    'referrals', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT r.id, r.status, r.reason, r.friend_email, r.order_id, r.order_number, r.order_total, r.currency, r.reward_kind,
        r.reward_value, r.reward_code, r.rewarded_at, r.created_at, rc.code, cu.name AS referrer, r.referrer_customer_id,
        o.status AS order_status,
        CASE WHEN r.reward_discount_code_id IS NOT NULL THEN EXISTS (SELECT 1 FROM commerce.discount_redemptions d WHERE d.code_id = r.reward_discount_code_id)
             WHEN r.reward_gift_card_id IS NOT NULL THEN (SELECT g.current_balance < g.initial_balance FROM commerce.gift_cards g WHERE g.id = r.reward_gift_card_id)
        END AS reward_used
      FROM marketing.referrals r JOIN marketing.referral_codes rc ON rc.id = r.referral_code_id
      LEFT JOIN accounting.customers cu ON cu.id = r.referrer_customer_id
      LEFT JOIN commerce.orders o ON o.id = r.order_id
      WHERE r.tenant_id = p_tenant ORDER BY r.created_at DESC LIMIT 1000) x), '[]'::json),
    'customers', coalesce((SELECT json_agg(x ORDER BY x.name) FROM (
      SELECT cu.id, cu.name, cu.email FROM accounting.customers cu
      WHERE cu.tenant_id = p_tenant AND cu.is_active AND cu.email IS NOT NULL
        AND NOT EXISTS (SELECT 1 FROM marketing.referral_codes rc WHERE rc.customer_id = cu.id)
      ORDER BY cu.name LIMIT 1000) x), '[]'::json),
    'customers_with_orders', (SELECT count(*) FROM accounting.customers cu WHERE cu.tenant_id = p_tenant AND cu.is_active
        AND cu.email IS NOT NULL AND NOT EXISTS (SELECT 1 FROM marketing.referral_codes rc WHERE rc.customer_id = cu.id)
        AND EXISTS (SELECT 1 FROM commerce.orders o WHERE o.customer_id = cu.id AND o.status IN ('paid', 'packed', 'shipped'))),
    'accounts', coalesce((SELECT json_agg(json_build_object('id', a.id, 'name', a.name, 'code', a.code) ORDER BY a.code) FROM accounting.accounts a
      WHERE a.tenant_id = p_tenant AND a.type = 'expense' AND a.is_active AND NOT a.is_cash), '[]'::json),
    'people', grc.people(p_tenant),
    'can_edit', v_role <> 'viewer',
    'can_manage', v_role IN ('owner', 'admin')
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION marketing.referral_save_settings(p_tenant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_role TEXT := marketing.require_editor(p_tenant);
  v_enabled BOOLEAN := coalesce((p_data->>'enabled')::boolean, false);
  v_fk TEXT := coalesce(p_data->>'friend_kind', 'percent');
  v_fv NUMERIC := nullif(p_data->>'friend_value', '')::numeric;
  v_min NUMERIC := nullif(p_data->>'friend_min_subtotal', '')::numeric;
  v_rk TEXT := coalesce(p_data->>'reward_kind', 'coupon');
  v_rck TEXT := coalesce(p_data->>'reward_coupon_kind', 'percent');
  v_rv NUMERIC := nullif(p_data->>'reward_value', '')::numeric;
  v_acct UUID := nullif(p_data->>'reward_account_id', '')::uuid;
  v_max INT := coalesce(nullif(p_data->>'max_rewards_30d', '')::int, 10);
  v_msg TEXT := nullif(btrim(coalesce(p_data->>'share_message', '')), '');
BEGIN
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only owners and admins can change the referral programme');
  IF v_fk NOT IN ('percent', 'fixed') THEN RAISE EXCEPTION 'Choose what the friend gets'; END IF;
  IF v_fv IS NULL OR v_fv <= 0 OR (v_fk = 'percent' AND v_fv > 100) THEN RAISE EXCEPTION 'Enter the friend''s discount (a percent from 1 to 100, or an amount above 0)'; END IF;
  IF v_min IS NOT NULL AND v_min <= 0 THEN v_min := NULL; END IF;
  IF v_rk NOT IN ('coupon', 'credit') THEN RAISE EXCEPTION 'Choose the reward'; END IF;
  IF v_rck NOT IN ('percent', 'fixed') THEN RAISE EXCEPTION 'Choose what the reward coupon gives'; END IF;
  IF v_rv IS NULL OR v_rv <= 0 OR (v_rk = 'coupon' AND v_rck = 'percent' AND v_rv > 100) THEN
    RAISE EXCEPTION 'Enter the reward (a percent from 1 to 100, or an amount above 0)';
  END IF;
  IF v_rk = 'credit' AND v_rv > 10000 THEN RAISE EXCEPTION 'Keep store credit rewards at 10,000 or less'; END IF;
  IF v_rk = 'credit' THEN
    IF v_acct IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = v_acct AND tenant_id = p_tenant
        AND type = 'expense' AND is_active AND NOT is_cash) THEN
      RAISE EXCEPTION 'Choose the expense account that store credit rewards are charged to';
    END IF;
  ELSIF v_acct IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = v_acct AND tenant_id = p_tenant) THEN
    v_acct := NULL;
  END IF;
  IF v_max < 1 OR v_max > 1000 THEN RAISE EXCEPTION 'Set the reward limit from 1 to 1000 in 30 days'; END IF;
  IF char_length(v_msg) > 500 THEN RAISE EXCEPTION 'Keep the share message under 500 characters'; END IF;

  INSERT INTO marketing.referral_settings AS s (tenant_id, enabled, friend_kind, friend_value, friend_min_subtotal, reward_kind,
      reward_coupon_kind, reward_value, reward_account_id, max_rewards_30d, share_message, updated_by, updated_at)
    VALUES (p_tenant, v_enabled, v_fk, round(v_fv, 2), round(v_min, 2), v_rk, v_rck, round(v_rv, 2), v_acct, v_max, v_msg, auth.uid(), now())
    ON CONFLICT (tenant_id) DO UPDATE SET enabled = EXCLUDED.enabled, friend_kind = EXCLUDED.friend_kind,
      friend_value = EXCLUDED.friend_value, friend_min_subtotal = EXCLUDED.friend_min_subtotal, reward_kind = EXCLUDED.reward_kind,
      reward_coupon_kind = EXCLUDED.reward_coupon_kind, reward_value = EXCLUDED.reward_value,
      reward_account_id = EXCLUDED.reward_account_id, max_rewards_30d = EXCLUDED.max_rewards_30d,
      share_message = EXCLUDED.share_message, updated_by = EXCLUDED.updated_by, updated_at = now();

  -- Every referral code carries the friend's offer
  UPDATE commerce.discount_codes d SET kind = v_fk, value = round(v_fv, 2), min_subtotal = round(v_min, 2),
      active = v_enabled AND rc.active, updated_at = now()
    FROM marketing.referral_codes rc
    WHERE rc.discount_code_id = d.id AND rc.tenant_id = p_tenant;
  RETURN marketing.referral_overview(p_tenant)->'settings';
END;
$$;

CREATE FUNCTION marketing.referral_make_code(p_tenant UUID, p_customer UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  st marketing.referral_settings := marketing.referral_settings_for(p_tenant);
  cu accounting.customers;
  v_prefix TEXT;
  v_code TEXT;
  v_dc UUID;
  v_id UUID;
BEGIN
  SELECT * INTO cu FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Customer not found'; END IF;
  IF cu.email IS NULL OR btrim(cu.email) = '' THEN RAISE EXCEPTION 'Add an email address to % first, so their own orders can be told apart', cu.name; END IF;
  SELECT id INTO v_id FROM marketing.referral_codes WHERE customer_id = cu.id;
  IF v_id IS NOT NULL THEN RETURN v_id; END IF;
  v_prefix := left(upper(regexp_replace(split_part(btrim(cu.name), ' ', 1), '[^A-Za-z0-9]', '', 'g')), 8);
  IF v_prefix = '' THEN v_prefix := 'FRIEND'; END IF;
  LOOP
    v_code := v_prefix || '-' || marketing.ref_random(4);
    -- Unique across Get-ly too, since the share link /api/r/<code> has no company in it
    EXIT WHEN NOT EXISTS (SELECT 1 FROM commerce.discount_codes WHERE tenant_id = p_tenant AND code = v_code)
      AND NOT EXISTS (SELECT 1 FROM marketing.referral_codes WHERE code = v_code);
  END LOOP;
  INSERT INTO commerce.discount_codes (tenant_id, code, kind, value, min_subtotal, per_customer_limit, applies_to, active, note, created_by)
    VALUES (p_tenant, v_code, st.friend_kind, st.friend_value, st.friend_min_subtotal, 1, 'all', st.enabled,
      left('Refer a friend code of ' || cu.name, 200), auth.uid())
    RETURNING id INTO v_dc;
  INSERT INTO marketing.referral_codes (tenant_id, customer_id, discount_code_id, code, created_by)
    VALUES (p_tenant, cu.id, v_dc, v_code, auth.uid())
    RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE FUNCTION marketing.referral_code_create(p_tenant UUID, p_customer UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  v_id := marketing.referral_make_code(p_tenant, p_customer);
  RETURN (SELECT json_build_object('id', id, 'code', code) FROM marketing.referral_codes WHERE id = v_id);
END;
$$;

-- A code for every customer with a paid order and an email who has none yet (up to 500 at a time)
CREATE FUNCTION marketing.referral_codes_bulk(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_c UUID;
  v_made INT := 0;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  FOR v_c IN
    SELECT cu.id FROM accounting.customers cu
    WHERE cu.tenant_id = p_tenant AND cu.is_active AND nullif(btrim(cu.email), '') IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM marketing.referral_codes rc WHERE rc.customer_id = cu.id)
      AND EXISTS (SELECT 1 FROM commerce.orders o WHERE o.customer_id = cu.id AND o.status IN ('paid', 'packed', 'shipped'))
    ORDER BY cu.created_at LIMIT 500
  LOOP
    PERFORM marketing.referral_make_code(p_tenant, v_c);
    v_made := v_made + 1;
  END LOOP;
  RETURN json_build_object('made', v_made);
END;
$$;

-- Never used: deleted with its discount code. Used: switched off, so the history stays.
CREATE FUNCTION marketing.referral_code_delete(p_tenant UUID, p_id UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  rc marketing.referral_codes;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  SELECT * INTO rc FROM marketing.referral_codes WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Referral code not found'; END IF;
  IF EXISTS (SELECT 1 FROM marketing.referrals WHERE referral_code_id = rc.id)
     OR EXISTS (SELECT 1 FROM commerce.discount_redemptions WHERE code_id = rc.discount_code_id) THEN
    UPDATE marketing.referral_codes SET active = false WHERE id = rc.id;
    UPDATE commerce.discount_codes SET active = false, updated_at = now() WHERE id = rc.discount_code_id;
    RETURN json_build_object('deleted', false, 'switched_off', true);
  END IF;
  DELETE FROM commerce.discount_codes WHERE id = rc.discount_code_id AND tenant_id = p_tenant;
  RETURN json_build_object('deleted', true, 'switched_off', false);
END;
$$;

CREATE FUNCTION marketing.referral_action(p_tenant UUID, p_id UUID, p_action TEXT)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r marketing.referrals;
  v_status TEXT;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  SELECT * INTO r FROM marketing.referrals WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Referral not found'; END IF;
  IF p_action = 'issue' THEN
    IF r.status <> 'pending' THEN RAISE EXCEPTION 'Only a waiting referral can be rewarded'; END IF;
    v_status := marketing.referral_issue(r.id);
    UPDATE marketing.referrals SET decided_by = auth.uid() WHERE id = r.id;
    RETURN v_status;
  ELSIF p_action = 'reject' THEN
    IF r.status <> 'pending' THEN RAISE EXCEPTION 'Only a waiting referral can be rejected'; END IF;
    UPDATE marketing.referrals SET status = 'rejected', reason = 'Rejected by staff', decided_by = auth.uid() WHERE id = r.id;
    RETURN 'rejected';
  ELSIF p_action = 'reverse' THEN
    IF r.status <> 'rewarded' THEN RAISE EXCEPTION 'Only a rewarded referral can be taken back'; END IF;
    IF NOT marketing.referral_take_back(r.id, 'Reward taken back by staff') THEN
      RAISE EXCEPTION 'The reward has already been used, so it can''t be taken back';
    END IF;
    UPDATE marketing.referrals SET decided_by = auth.uid() WHERE id = r.id;
    RETURN 'reversed';
  END IF;
  RAISE EXCEPTION 'Choose issue, reject or reverse';
END;
$$;

-- Public: the share link /api/r/<code> counts a visit and returns where to send the friend
CREATE FUNCTION marketing.referral_visit(p_code TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  rc marketing.referral_codes;
  v_slug TEXT;
BEGIN
  IF p_code IS NULL OR upper(p_code) !~ '^[A-Z0-9][A-Z0-9_-]{1,31}$' THEN RETURN json_build_object('ok', false); END IF;
  SELECT rc2.* INTO rc FROM marketing.referral_codes rc2
    JOIN marketing.referral_settings s ON s.tenant_id = rc2.tenant_id AND s.enabled
    WHERE rc2.code = upper(p_code) AND rc2.active
    ORDER BY rc2.created_at LIMIT 1;
  IF NOT FOUND THEN RETURN json_build_object('ok', false); END IF;
  SELECT slug INTO v_slug FROM commerce.settings WHERE tenant_id = rc.tenant_id AND enabled;
  UPDATE marketing.referral_codes SET visits = visits + 1 WHERE id = rc.id;
  RETURN json_build_object('ok', true, 'code', rc.code, 'slug', v_slug);
END;
$$;

-- Affiliates: helpers ----------------------------------------------------------------------------------------------

CREATE FUNCTION market.affiliate_settings_for(p_tenant UUID)
RETURNS market.affiliate_settings
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce((SELECT s FROM market.affiliate_settings s WHERE s.tenant_id = p_tenant),
    ROW(p_tenant, 30, 14, NULL, now())::market.affiliate_settings)
$$;

-- Sales base of an order: subtotal after discount, less refunds; no shipping or tax
CREATE FUNCTION market.affiliate_order_base(o commerce.orders)
RETURNS NUMERIC
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT greatest(round(coalesce(o.subtotal, 0) - coalesce(o.refunded, 0), 2), 0) $$;

CREATE FUNCTION market.affiliate_sub_base(p_sub UUID)
RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT coalesce(round(sum(quantity * unit_price), 2), 0) FROM billing.subscription_lines WHERE subscription_id = p_sub $$;

-- Settle affiliate sales: reverse dead ones, approve the ones past the hold, write commission, take off commission
-- for sales refunded later (unless already on a statement). Returns added and removed commission rows.
CREATE FUNCTION market.affiliate_settle(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  st market.affiliate_settings := market.affiliate_settings_for(p_tenant);
  home TEXT := accounting.base_currency(p_tenant);
  v_added INT := 0;
  v_removed INT := 0;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || 'affiliates', 876));

  -- Sales by the partner themselves never count
  UPDATE market.affiliate_conversions v SET status = 'reversed', reason = 'Bought by the partner through their own link', decided_at = now()
    FROM market.partners p
    WHERE v.tenant_id = p_tenant AND v.status = 'pending' AND p.id = v.partner_id
      AND p.email IS NOT NULL AND lower(p.email) = lower(v.email);

  -- Pending sales whose order or subscription fell away
  UPDATE market.affiliate_conversions v SET status = 'reversed', decided_at = now(),
      reason = CASE WHEN v.order_id IS NULL AND v.subscription_id IS NULL THEN 'The order or subscription was deleted'
                    WHEN v.order_id IS NOT NULL THEN 'The order was cancelled or refunded'
                    ELSE 'The subscription ended before the hold was over' END
    WHERE v.tenant_id = p_tenant AND v.status = 'pending' AND (
      (v.order_id IS NULL AND v.subscription_id IS NULL)
      OR EXISTS (SELECT 1 FROM commerce.orders o WHERE o.id = v.order_id AND o.status IN ('cancelled', 'refunded'))
      OR EXISTS (SELECT 1 FROM billing.subscriptions s WHERE s.id = v.subscription_id AND v.order_id IS NULL AND s.status IN ('cancelled', 'expired')));

  -- Approve: hold over and still paid (or the subscription active), in the company currency
  WITH ready AS (
    SELECT v.id,
      CASE WHEN v.order_id IS NOT NULL THEN market.affiliate_order_base(o) ELSE market.affiliate_sub_base(v.subscription_id) END AS base,
      coalesce(o.currency, s.currency) AS cur,
      coalesce(l.commission_pct, market.rate_for(v.partner_id, NULL)) AS pct
    FROM market.affiliate_conversions v
    JOIN market.affiliate_links l ON l.id = v.link_id
    LEFT JOIN commerce.orders o ON o.id = v.order_id
    LEFT JOIN billing.subscriptions s ON s.id = v.subscription_id
    WHERE v.tenant_id = p_tenant AND v.status = 'pending'
      AND v.created_at <= now() - make_interval(days => st.hold_days)
      AND ((o.id IS NOT NULL AND o.status IN ('paid', 'packed', 'shipped'))
        OR (o.id IS NULL AND s.id IS NOT NULL AND s.status IN ('active', 'past_due', 'paused')))
  )
  UPDATE market.affiliate_conversions v SET
      status = CASE WHEN r.cur = home THEN 'approved' ELSE 'pending' END,
      reason = CASE WHEN r.cur = home THEN NULL ELSE 'Only sales in ' || home || ' earn commission' END,
      amount = r.base, currency = r.cur, commission_pct = coalesce(r.pct, 0),
      commission = round(r.base * coalesce(r.pct, 0) / 100, 2),
      decided_at = CASE WHEN r.cur = home THEN now() END
    FROM ready r WHERE v.id = r.id;

  INSERT INTO market.commissions (tenant_id, partner_id, registration_id, deal_id, invoice_id, basis, base_amount, commission_pct,
      amount, currency, earned_on, detail, affiliate_conversion_id)
    SELECT p_tenant, v.partner_id, NULL, NULL, NULL, 'affiliate', v.amount, v.commission_pct, v.commission, home,
      coalesce(v.decided_at, now())::date,
      jsonb_build_array(jsonb_build_object('description',
        CASE WHEN v.order_id IS NOT NULL THEN 'Order #' || o.number ELSE 'Subscription ' || coalesce(s.number::text, '') END
          || ' via ' || l.name, 'base', v.amount, 'pct', v.commission_pct, 'commission', v.commission)),
      v.id
    FROM market.affiliate_conversions v
    JOIN market.affiliate_links l ON l.id = v.link_id
    LEFT JOIN commerce.orders o ON o.id = v.order_id
    LEFT JOIN billing.subscriptions s ON s.id = v.subscription_id
    WHERE v.tenant_id = p_tenant AND v.status = 'approved' AND v.commission > 0
      AND NOT EXISTS (SELECT 1 FROM market.commissions c WHERE c.affiliate_conversion_id = v.id)
    ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS v_added = ROW_COUNT;

  -- Approved, then refunded or cancelled: commission comes off unless it is on a statement already
  WITH gone AS (
    SELECT v.id FROM market.affiliate_conversions v
    WHERE v.tenant_id = p_tenant AND v.status = 'approved' AND v.order_id IS NOT NULL
      AND EXISTS (SELECT 1 FROM commerce.orders o WHERE o.id = v.order_id AND o.status IN ('cancelled', 'refunded'))
      AND NOT EXISTS (SELECT 1 FROM market.commissions c WHERE c.affiliate_conversion_id = v.id AND c.statement_id IS NOT NULL)
  ), del AS (
    DELETE FROM market.commissions c USING gone WHERE c.affiliate_conversion_id = gone.id AND c.statement_id IS NULL RETURNING c.id
  )
  SELECT count(*) INTO v_removed FROM del;
  UPDATE market.affiliate_conversions v SET status = 'reversed', reason = 'The order was refunded after approval', decided_at = now()
    WHERE v.tenant_id = p_tenant AND v.status = 'approved' AND v.order_id IS NOT NULL
      AND EXISTS (SELECT 1 FROM commerce.orders o WHERE o.id = v.order_id AND o.status IN ('cancelled', 'refunded'))
      AND NOT EXISTS (SELECT 1 FROM market.commissions c WHERE c.affiliate_conversion_id = v.id);

  RETURN json_build_object('added', v_added, 'removed', v_removed);
END;
$$;

-- Affiliates: triggers ---------------------------------------------------------------------------------------------

-- An order that used an affiliate link's coupon belongs to that link (unless the cookie already claimed it)
CREATE FUNCTION market.affiliate_on_order()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  o commerce.orders;
  l market.affiliate_links;
BEGIN
  SELECT * INTO o FROM commerce.orders WHERE id = NEW.id;
  IF NOT FOUND OR o.discount_code_id IS NULL OR o.status IN ('cancelled', 'refunded') THEN RETURN NULL; END IF;
  IF EXISTS (SELECT 1 FROM market.affiliate_conversions WHERE order_id = o.id) THEN RETURN NULL; END IF;
  SELECT al.* INTO l FROM market.affiliate_links al JOIN market.partners p ON p.id = al.partner_id AND p.status = 'active'
    WHERE al.tenant_id = o.tenant_id AND al.discount_code_id = o.discount_code_id AND al.active
    ORDER BY al.created_at LIMIT 1;
  IF NOT FOUND THEN RETURN NULL; END IF;
  INSERT INTO market.affiliate_conversions (tenant_id, link_id, partner_id, via, order_id, customer_id, email, amount, currency)
    VALUES (o.tenant_id, l.id, l.partner_id, 'coupon', o.id, o.customer_id, o.email, market.affiliate_order_base(o), o.currency)
    ON CONFLICT DO NOTHING;
  RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER affiliate_order_coupon AFTER INSERT OR UPDATE OF status, discount_code_id ON commerce.orders
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION market.affiliate_on_order();

-- A new subscription for a customer an affiliate brought in (within the cookie window of that first sale)
CREATE FUNCTION market.affiliate_on_subscription()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s billing.subscriptions;
  prev market.affiliate_conversions;
  st market.affiliate_settings;
BEGIN
  SELECT * INTO s FROM billing.subscriptions WHERE id = NEW.id;
  IF NOT FOUND OR s.customer_id IS NULL OR s.status NOT IN ('trial', 'active') THEN RETURN NULL; END IF;
  IF EXISTS (SELECT 1 FROM market.affiliate_conversions WHERE subscription_id = s.id) THEN RETURN NULL; END IF;
  st := market.affiliate_settings_for(s.tenant_id);
  SELECT v.* INTO prev FROM market.affiliate_conversions v
    JOIN market.affiliate_links l ON l.id = v.link_id AND l.active
    JOIN market.partners p ON p.id = v.partner_id AND p.status = 'active'
    WHERE v.tenant_id = s.tenant_id AND v.customer_id = s.customer_id AND v.status <> 'reversed'
      AND v.created_at > now() - make_interval(days => st.cookie_days)
    ORDER BY v.created_at DESC LIMIT 1;
  IF NOT FOUND THEN RETURN NULL; END IF;
  INSERT INTO market.affiliate_conversions (tenant_id, link_id, partner_id, click_id, via, subscription_id, customer_id, email, currency)
    VALUES (s.tenant_id, prev.link_id, prev.partner_id, prev.click_id, 'customer', s.id, s.customer_id, prev.email, s.currency)
    ON CONFLICT DO NOTHING;
  RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER affiliate_subscription_new AFTER INSERT OR UPDATE OF status ON billing.subscriptions
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION market.affiliate_on_subscription();

-- Affiliates: public -----------------------------------------------------------------------------------------------

-- /api/a/<code>: record the click and say where to go. No token back when the visitor clicks too much.
CREATE FUNCTION marketing.affiliate_click(p_code TEXT, p_ip_hash TEXT, p_user_agent TEXT, p_referrer TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  l market.affiliate_links;
  st market.affiliate_settings;
  v_dest TEXT;
  v_slug TEXT;
  v_token TEXT;
  v_hash TEXT := left(nullif(btrim(coalesce(p_ip_hash, '')), ''), 64);
BEGIN
  IF p_code IS NULL OR lower(p_code) !~ '^[a-z0-9][a-z0-9-]{2,39}$' THEN RETURN json_build_object('ok', false); END IF;
  SELECT al.* INTO l FROM market.affiliate_links al JOIN market.partners p ON p.id = al.partner_id AND p.status = 'active'
    WHERE al.code = lower(p_code) AND al.active;
  IF NOT FOUND THEN RETURN json_build_object('ok', false); END IF;
  st := market.affiliate_settings_for(l.tenant_id);
  SELECT slug INTO v_slug FROM commerce.settings WHERE tenant_id = l.tenant_id AND enabled;
  v_dest := coalesce(l.destination, CASE WHEN v_slug IS NOT NULL THEN '/shop/' || v_slug END, '/');

  IF v_hash IS NOT NULL THEN
    -- Same visitor on the same link within 30 minutes: one click
    SELECT token INTO v_token FROM market.affiliate_clicks
      WHERE link_id = l.id AND ip_hash = v_hash AND created_at > now() - interval '30 minutes'
      ORDER BY created_at DESC LIMIT 1;
    IF v_token IS NULL AND (SELECT count(*) FROM market.affiliate_clicks WHERE ip_hash = v_hash AND created_at > now() - interval '1 hour') >= 30 THEN
      RETURN json_build_object('ok', true, 'destination', v_dest, 'token', NULL, 'days', st.cookie_days);
    END IF;
  END IF;
  IF v_token IS NULL THEN
    v_token := encode(extensions.gen_random_bytes(16), 'hex');
    INSERT INTO market.affiliate_clicks (tenant_id, link_id, token, ip_hash, user_agent, referrer)
      VALUES (l.tenant_id, l.id, v_token, v_hash, left(p_user_agent, 200), left(p_referrer, 300));
  END IF;
  RETURN json_build_object('ok', true, 'destination', v_dest, 'token', v_token, 'days', st.cookie_days);
END;
$$;

-- /api/a/attach, called by the storefront right after checkout with the order number and email the buyer just saw.
-- The cookie's click must be inside the cookie window and older than the order, the order at most 2 hours old and
-- not claimed yet. Always answers { ok } without saying why, so it can't be used to probe orders.
CREATE FUNCTION marketing.affiliate_attach(p_token TEXT, p_slug TEXT, p_number INT, p_email TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c market.affiliate_clicks;
  l market.affiliate_links;
  p market.partners;
  o commerce.orders;
  st market.affiliate_settings;
  v_tenant UUID;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{32}$' OR p_slug IS NULL OR p_number IS NULL OR p_email IS NULL THEN
    RETURN json_build_object('ok', false);
  END IF;
  SELECT tenant_id INTO v_tenant FROM commerce.settings WHERE slug = lower(p_slug);
  SELECT * INTO c FROM market.affiliate_clicks WHERE token = p_token;
  IF NOT FOUND OR v_tenant IS NULL OR c.tenant_id <> v_tenant THEN RETURN json_build_object('ok', false); END IF;
  st := market.affiliate_settings_for(c.tenant_id);
  IF c.created_at < now() - make_interval(days => st.cookie_days) THEN RETURN json_build_object('ok', false); END IF;
  SELECT * INTO l FROM market.affiliate_links WHERE id = c.link_id AND active;
  IF NOT FOUND THEN RETURN json_build_object('ok', false); END IF;
  SELECT * INTO p FROM market.partners WHERE id = l.partner_id AND status = 'active';
  IF NOT FOUND THEN RETURN json_build_object('ok', false); END IF;
  SELECT * INTO o FROM commerce.orders
    WHERE tenant_id = c.tenant_id AND number = p_number AND lower(email) = lower(btrim(p_email))
      AND created_at > now() - interval '2 hours' AND created_at >= c.created_at;
  IF NOT FOUND OR o.status IN ('cancelled', 'refunded') THEN RETURN json_build_object('ok', false); END IF;
  IF p.email IS NOT NULL AND lower(p.email) = lower(o.email) THEN RETURN json_build_object('ok', false); END IF;
  INSERT INTO market.affiliate_conversions (tenant_id, link_id, partner_id, click_id, via, order_id, customer_id, email, amount, currency)
    VALUES (c.tenant_id, l.id, l.partner_id, c.id, 'cookie', o.id, o.customer_id, o.email, market.affiliate_order_base(o), o.currency)
    ON CONFLICT DO NOTHING;
  IF NOT FOUND THEN RETURN json_build_object('ok', false); END IF;
  UPDATE market.affiliate_clicks SET order_id = o.id WHERE id = c.id;
  RETURN json_build_object('ok', true);
END;
$$;

-- Affiliates: staff RPCs -------------------------------------------------------------------------------------------

CREATE FUNCTION market.affiliate_data(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  st market.affiliate_settings;
  v_role TEXT;
  result JSON;
BEGIN
  PERFORM market.require_reader(p_tenant);
  v_role := (SELECT role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid());
  st := market.affiliate_settings_for(p_tenant);
  SELECT json_build_object(
    'settings', json_build_object('cookie_days', st.cookie_days, 'hold_days', st.hold_days),
    'currency', accounting.base_currency(p_tenant),
    'shop_slug', (SELECT slug FROM commerce.settings WHERE tenant_id = p_tenant AND enabled),
    'links', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT l.id, l.code, l.name, l.destination, l.commission_pct, l.discount_code_id, d.code AS coupon, l.active, l.created_at,
        l.partner_id, p.name AS partner, p.status AS partner_status,
        coalesce(l.commission_pct, market.rate_for(l.partner_id, NULL)) AS rate,
        (SELECT count(*) FROM market.affiliate_clicks c WHERE c.link_id = l.id) AS clicks,
        (SELECT count(*) FROM market.affiliate_clicks c WHERE c.link_id = l.id AND c.created_at > now() - interval '30 days') AS clicks_30d,
        (SELECT count(*) FROM market.affiliate_conversions v WHERE v.link_id = l.id AND v.status <> 'reversed') AS sales,
        (SELECT count(*) FROM market.affiliate_conversions v WHERE v.link_id = l.id AND v.status = 'pending') AS pending,
        (SELECT coalesce(sum(v.amount), 0) FROM market.affiliate_conversions v WHERE v.link_id = l.id AND v.status <> 'reversed') AS revenue,
        (SELECT coalesce(sum(v.commission), 0) FROM market.affiliate_conversions v WHERE v.link_id = l.id AND v.status = 'approved') AS commission
      FROM market.affiliate_links l JOIN market.partners p ON p.id = l.partner_id
      LEFT JOIN commerce.discount_codes d ON d.id = l.discount_code_id
      WHERE l.tenant_id = p_tenant LIMIT 1000) x), '[]'::json),
    'conversions', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT v.id, v.link_id, l.code, l.name AS link, v.partner_id, p.name AS partner, v.via, v.order_id, o.number AS order_number,
        o.status AS order_status, v.subscription_id, s.number AS subscription_number, s.status AS subscription_status,
        v.email, v.amount, v.currency, v.commission_pct, v.commission, v.status, v.reason, v.created_at, v.decided_at,
        v.created_at + make_interval(days => st.hold_days) AS hold_until,
        c.statement_id, ms.number AS statement_number
      FROM market.affiliate_conversions v JOIN market.affiliate_links l ON l.id = v.link_id
      JOIN market.partners p ON p.id = v.partner_id
      LEFT JOIN commerce.orders o ON o.id = v.order_id
      LEFT JOIN billing.subscriptions s ON s.id = v.subscription_id
      LEFT JOIN market.commissions c ON c.affiliate_conversion_id = v.id
      LEFT JOIN market.statements ms ON ms.id = c.statement_id
      WHERE v.tenant_id = p_tenant ORDER BY v.created_at DESC LIMIT 500) x), '[]'::json),
    'daily', coalesce((SELECT json_agg(json_build_object('day', d::date, 'clicks',
        (SELECT count(*) FROM market.affiliate_clicks c WHERE c.tenant_id = p_tenant AND c.created_at >= d AND c.created_at < d + interval '1 day'),
        'sales', (SELECT count(*) FROM market.affiliate_conversions v WHERE v.tenant_id = p_tenant AND v.status <> 'reversed'
          AND v.created_at >= d AND v.created_at < d + interval '1 day')) ORDER BY d)
      FROM generate_series(date_trunc('day', now()) - interval '29 days', date_trunc('day', now()), interval '1 day') d), '[]'::json),
    'partners', coalesce((SELECT json_agg(json_build_object('id', p.id, 'name', p.name, 'status', p.status,
        'rate', market.rate_for(p.id, NULL)) ORDER BY p.name)
      FROM market.partners p WHERE p.tenant_id = p_tenant), '[]'::json),
    'coupons', coalesce((SELECT json_agg(json_build_object('id', d.id, 'code', d.code, 'kind', d.kind, 'value', d.value) ORDER BY d.code)
      FROM commerce.discount_codes d WHERE d.tenant_id = p_tenant AND d.active
        AND NOT EXISTS (SELECT 1 FROM marketing.referral_codes rc WHERE rc.discount_code_id = d.id)
        AND NOT EXISTS (SELECT 1 FROM marketing.referrals r WHERE r.reward_discount_code_id = d.id)), '[]'::json),
    'can_edit', coalesce(v_role, 'viewer') <> 'viewer',
    'can_manage', v_role IN ('owner', 'admin')
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION market.affiliate_save_link(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_partner UUID := nullif(p_data->>'partner_id', '')::uuid;
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_code TEXT := lower(btrim(coalesce(p_data->>'code', '')));
  v_dest TEXT := nullif(btrim(coalesce(p_data->>'destination', '')), '');
  v_pct NUMERIC := nullif(p_data->>'commission_pct', '')::numeric;
  v_coupon UUID := nullif(p_data->>'discount_code_id', '')::uuid;
  v_active BOOLEAN := coalesce((p_data->>'active')::boolean, true);
  v_pname TEXT;
  v_base TEXT;
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT name INTO v_pname FROM market.partners WHERE id = v_partner AND tenant_id = p_tenant;
  IF v_pname IS NULL THEN RAISE EXCEPTION 'Choose the partner'; END IF;
  IF v_name = '' THEN v_name := v_pname; END IF;
  IF char_length(v_name) > 120 THEN RAISE EXCEPTION 'Keep the link name under 120 characters'; END IF;
  IF v_code = '' THEN
    v_base := trim(BOTH '-' FROM left(regexp_replace(lower(v_pname), '[^a-z0-9]+', '-', 'g'), 24));
    IF char_length(v_base) < 3 THEN v_base := 'partner'; END IF;
    LOOP
      v_code := v_base || '-' || lower(marketing.ref_random(4));
      EXIT WHEN NOT EXISTS (SELECT 1 FROM market.affiliate_links WHERE code = v_code);
    END LOOP;
  END IF;
  IF v_code !~ '^[a-z0-9][a-z0-9-]{2,39}$' THEN RAISE EXCEPTION 'Use 3 to 40 lowercase letters, numbers or dashes for the code'; END IF;
  IF v_dest IS NOT NULL AND NOT (v_dest ~ '^/[^/\\]' OR v_dest = '/' OR v_dest ~* '^https://[^\s/]+\.[^\s]+$') THEN
    RAISE EXCEPTION 'Send people to a page of this app (starting with /) or a full https:// address';
  END IF;
  IF v_pct IS NOT NULL AND (v_pct < 0 OR v_pct > 100) THEN RAISE EXCEPTION 'Enter a commission rate from 0 to 100'; END IF;
  IF v_coupon IS NOT NULL AND NOT EXISTS (SELECT 1 FROM commerce.discount_codes WHERE id = v_coupon AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Coupon not found';
  END IF;
  IF v_coupon IS NOT NULL AND EXISTS (SELECT 1 FROM market.affiliate_links WHERE discount_code_id = v_coupon AND active
      AND id IS DISTINCT FROM p_id) THEN
    RAISE EXCEPTION 'That coupon is already on another affiliate link';
  END IF;
  IF v_coupon IS NOT NULL AND EXISTS (SELECT 1 FROM marketing.referral_codes WHERE discount_code_id = v_coupon) THEN
    RAISE EXCEPTION 'Referral codes can''t be used on affiliate links';
  END IF;

  BEGIN
    IF p_id IS NULL THEN
      INSERT INTO market.affiliate_links (tenant_id, partner_id, code, name, destination, commission_pct, discount_code_id, active, created_by)
        VALUES (p_tenant, v_partner, v_code, v_name, v_dest, v_pct, v_coupon, v_active, auth.uid())
        RETURNING id INTO v_id;
    ELSE
      UPDATE market.affiliate_links SET partner_id = v_partner, code = v_code, name = v_name, destination = v_dest,
          commission_pct = v_pct, discount_code_id = v_coupon, active = v_active, updated_at = now()
        WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
      IF v_id IS NULL THEN RAISE EXCEPTION 'Link not found'; END IF;
    END IF;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'The code % is taken. Try another one', v_code;
  END;
  RETURN v_id;
END;
$$;

-- No clicks or sales yet: deleted. Otherwise switched off, so the history and commission stay.
CREATE FUNCTION market.affiliate_delete_link(p_tenant UUID, p_id UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM market.affiliate_links WHERE id = p_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Link not found'; END IF;
  IF EXISTS (SELECT 1 FROM market.affiliate_clicks WHERE link_id = p_id) OR EXISTS (SELECT 1 FROM market.affiliate_conversions WHERE link_id = p_id) THEN
    UPDATE market.affiliate_links SET active = false, updated_at = now() WHERE id = p_id AND tenant_id = p_tenant;
    RETURN json_build_object('deleted', false, 'switched_off', true);
  END IF;
  DELETE FROM market.affiliate_links WHERE id = p_id AND tenant_id = p_tenant;
  RETURN json_build_object('deleted', true, 'switched_off', false);
END;
$$;

CREATE FUNCTION market.affiliate_save_settings(p_tenant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_cookie INT := nullif(p_data->>'cookie_days', '')::int;
  v_hold INT := nullif(p_data->>'hold_days', '')::int;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_cookie IS NULL OR v_cookie < 1 OR v_cookie > 365 THEN RAISE EXCEPTION 'Keep the cookie from 1 to 365 days'; END IF;
  IF v_hold IS NULL OR v_hold < 0 OR v_hold > 120 THEN RAISE EXCEPTION 'Set the hold from 0 to 120 days'; END IF;
  INSERT INTO market.affiliate_settings (tenant_id, cookie_days, hold_days, updated_by, updated_at)
    VALUES (p_tenant, v_cookie, v_hold, auth.uid(), now())
    ON CONFLICT (tenant_id) DO UPDATE SET cookie_days = EXCLUDED.cookie_days, hold_days = EXCLUDED.hold_days,
      updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN json_build_object('cookie_days', v_cookie, 'hold_days', v_hold);
END;
$$;

-- Staff credit a sale to a link by shop order number or subscription number
CREATE FUNCTION market.affiliate_add_conversion(p_tenant UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  l market.affiliate_links;
  v_kind TEXT := coalesce(p_data->>'kind', 'order');
  v_number INT := nullif(regexp_replace(coalesce(p_data->>'number', ''), '\D', '', 'g'), '')::int;
  o commerce.orders;
  s billing.subscriptions;
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO l FROM market.affiliate_links WHERE id = nullif(p_data->>'link_id', '')::uuid AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose the affiliate link'; END IF;
  IF v_number IS NULL THEN RAISE EXCEPTION 'Enter the order or subscription number'; END IF;
  IF v_kind = 'order' THEN
    SELECT * INTO o FROM commerce.orders WHERE tenant_id = p_tenant AND number = v_number;
    IF NOT FOUND THEN RAISE EXCEPTION 'Order #% not found', v_number; END IF;
    IF o.status IN ('cancelled', 'refunded') THEN RAISE EXCEPTION 'Order #% is cancelled or refunded', v_number; END IF;
    IF EXISTS (SELECT 1 FROM market.affiliate_conversions WHERE order_id = o.id) THEN RAISE EXCEPTION 'Order #% is already credited to a link', v_number; END IF;
    INSERT INTO market.affiliate_conversions (tenant_id, link_id, partner_id, via, order_id, customer_id, email, amount, currency, created_by)
      VALUES (p_tenant, l.id, l.partner_id, 'manual', o.id, o.customer_id, o.email, market.affiliate_order_base(o), o.currency, auth.uid())
      RETURNING id INTO v_id;
  ELSIF v_kind = 'subscription' THEN
    SELECT * INTO s FROM billing.subscriptions WHERE tenant_id = p_tenant AND number = v_number;
    IF NOT FOUND THEN RAISE EXCEPTION 'Subscription % not found', v_number; END IF;
    IF s.status IN ('cancelled', 'expired') THEN RAISE EXCEPTION 'Subscription % has ended', v_number; END IF;
    IF EXISTS (SELECT 1 FROM market.affiliate_conversions WHERE subscription_id = s.id) THEN RAISE EXCEPTION 'Subscription % is already credited to a link', v_number; END IF;
    INSERT INTO market.affiliate_conversions (tenant_id, link_id, partner_id, via, subscription_id, customer_id, email, amount, currency, created_by)
      VALUES (p_tenant, l.id, l.partner_id, 'manual', s.id, s.customer_id,
        (SELECT email FROM accounting.customers WHERE id = s.customer_id), market.affiliate_sub_base(s.id), s.currency, auth.uid())
      RETURNING id INTO v_id;
  ELSE
    RAISE EXCEPTION 'Choose order or subscription';
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION market.affiliate_reverse(p_tenant UUID, p_id UUID, p_reason TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v market.affiliate_conversions;
  v_reason TEXT := nullif(btrim(coalesce(p_reason, '')), '');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO v FROM market.affiliate_conversions WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Sale not found'; END IF;
  IF v.status = 'reversed' THEN RAISE EXCEPTION 'This sale is already reversed'; END IF;
  IF v_reason IS NULL THEN RAISE EXCEPTION 'Say why this sale doesn''t count'; END IF;
  IF char_length(v_reason) > 300 THEN RAISE EXCEPTION 'Keep the reason under 300 characters'; END IF;
  IF EXISTS (SELECT 1 FROM market.commissions WHERE affiliate_conversion_id = v.id AND statement_id IS NOT NULL) THEN
    RAISE EXCEPTION 'Its commission is on a statement already. Void the statement first.';
  END IF;
  DELETE FROM market.commissions WHERE affiliate_conversion_id = v.id AND statement_id IS NULL;
  UPDATE market.affiliate_conversions SET status = 'reversed', reason = v_reason, decided_at = now() WHERE id = v.id;
END;
$$;

-- Shared market functions: affiliate rows --------------------------------------------------------------------------

-- Same as migration 065, except: the clean-up only looks at invoice and deal rows, and affiliate sales are settled.
CREATE OR REPLACE FUNCTION market.calc_commissions(p_tenant uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  st market.settings := market.settings_for(p_tenant);
  home TEXT := accounting.base_currency(p_tenant);
  removed INT;
  added INT := 0;
  v_count INT;
  aff JSON;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || 'commissions', 65));

  DELETE FROM market.commissions c
  WHERE c.tenant_id = p_tenant AND c.statement_id IS NULL AND c.basis IN ('invoice', 'deal') AND (
    NOT EXISTS (SELECT 1 FROM market.registrations r WHERE r.id = c.registration_id AND r.status = 'approved')
    OR (c.basis = 'invoice' AND NOT EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.id = c.invoice_id AND i.status = 'paid'))
    OR (c.basis = 'deal' AND NOT EXISTS (
      SELECT 1 FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id WHERE d.id = c.deal_id AND s.kind = 'won'))
    OR c.basis <> (SELECT p.commission_basis FROM market.partners p WHERE p.id = c.partner_id)
  );
  GET DIAGNOSTICS removed = ROW_COUNT;

  INSERT INTO market.commissions (tenant_id, partner_id, registration_id, deal_id, basis, base_amount, commission_pct, amount, currency, earned_on)
  SELECT p_tenant, r.partner_id, r.id, d.id, 'deal', d.value, market.rate_for(r.partner_id, NULL),
    round(d.value * market.rate_for(r.partner_id, NULL) / 100, 2), home, coalesce(d.closed_at::date, current_date)
  FROM market.registrations r
  JOIN market.partners p ON p.id = r.partner_id AND p.commission_basis = 'deal'
  JOIN crm.deals d ON d.id = r.deal_id
  JOIN crm.stages s ON s.id = d.stage_id AND s.kind = 'won'
  WHERE r.tenant_id = p_tenant AND r.status = 'approved' AND coalesce(d.value, 0) > 0
    AND market.rate_for(r.partner_id, NULL) > 0
    AND NOT EXISTS (SELECT 1 FROM market.commissions c WHERE c.registration_id = r.id AND c.basis = 'deal');
  GET DIAGNOSTICS v_count = ROW_COUNT;
  added := added + v_count;

  WITH cand AS (
    SELECT DISTINCT ON (i.id) r.id AS registration_id, r.partner_id, r.deal_id, i.id AS invoice_id,
      i.subtotal, i.exchange_rate, i.line_items, coalesce(i.paid_at::date, i.invoice_date) AS earned_on
    FROM market.registrations r
    JOIN market.partners p ON p.id = r.partner_id AND p.commission_basis = 'invoice'
    JOIN crm.deals d ON d.id = r.deal_id
    LEFT JOIN crm.companies co ON co.id = d.company_id
    JOIN accounting.invoices i ON i.tenant_id = p_tenant AND i.status = 'paid' AND (
      EXISTS (SELECT 1 FROM crm.quotes q WHERE q.deal_id = d.id AND q.invoice_id = i.id)
      OR (co.customer_id IS NOT NULL AND i.customer_id = co.customer_id
          AND i.invoice_date >= r.approved_on
          AND i.invoice_date < (r.approved_on + make_interval(months => coalesce(p.attribution_months, st.attribution_months)))::date)
    )
    WHERE r.tenant_id = p_tenant AND r.status = 'approved' AND r.approved_on IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM market.commissions c WHERE c.invoice_id = i.id)
    ORDER BY i.id, r.approved_on, r.created_at
  ),
  lines AS (
    SELECT cand.invoice_id, l.n AS line_no,
      coalesce(l.v->>'description', '') AS description,
      nullif(l.v->>'item_id', '')::uuid AS item_id,
      coalesce(nullif(l.v->>'amount', '')::numeric, coalesce(nullif(l.v->>'quantity', '')::numeric, 1) * coalesce(nullif(l.v->>'unit_price', '')::numeric, 0)) AS raw
    FROM cand CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(cand.line_items) = 'array' THEN cand.line_items ELSE '[]'::jsonb END)
      WITH ORDINALITY l(v, n)
  ),
  scaled AS (
    SELECT c.invoice_id, l.line_no, l.description, l.item_id,
      CASE WHEN sum(l.raw) OVER w > 0 THEN l.raw * c.subtotal / sum(l.raw) OVER w ELSE 0 END * c.exchange_rate AS base,
      market.rate_for(c.partner_id, l.item_id) AS pct
    FROM lines l JOIN cand c ON c.invoice_id = l.invoice_id
    WINDOW w AS (PARTITION BY l.invoice_id)
  ),
  per_invoice AS (
    SELECT invoice_id, round(sum(base), 2) AS base_amount, round(sum(base * pct / 100), 2) AS amount,
      CASE WHEN sum(base) > 0 THEN round(sum(base * pct) / sum(base), 3) ELSE 0 END AS pct,
      jsonb_agg(jsonb_build_object('description', description, 'item_id', item_id, 'base', round(base, 2), 'pct', pct,
        'commission', round(base * pct / 100, 2)) ORDER BY line_no) AS detail
    FROM scaled GROUP BY invoice_id
  )
  INSERT INTO market.commissions (tenant_id, partner_id, registration_id, deal_id, invoice_id, basis, base_amount, commission_pct, amount, currency, earned_on, detail)
  SELECT p_tenant, c.partner_id, c.registration_id, c.deal_id, c.invoice_id, 'invoice', pi.base_amount,
    pi.pct, pi.amount, home, c.earned_on, pi.detail
  FROM cand c JOIN per_invoice pi ON pi.invoice_id = c.invoice_id
  WHERE pi.amount > 0
  ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  added := added + v_count;

  aff := market.affiliate_settle(p_tenant);
  added := added + (aff->>'added')::int;
  removed := removed + (aff->>'removed')::int;

  RETURN json_build_object('added', added, 'removed', removed);
END;
$function$;

-- Same as before, with affiliate lines (no registration) included
CREATE OR REPLACE FUNCTION market.commission_data(p_tenant uuid)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  result JSON;
BEGIN
  PERFORM market.require_reader(p_tenant);
  SELECT json_build_object(
    'currency', accounting.base_currency(p_tenant),
    'lines', coalesce((SELECT json_agg(x ORDER BY x.earned_on DESC) FROM (
      SELECT c.id, c.partner_id, p.name AS partner, c.registration_id,
        coalesce(r.company_name, CASE WHEN c.basis = 'affiliate' THEN 'Affiliate: ' || al.name END) AS company_name,
        c.deal_id, d.title AS deal_title,
        c.invoice_id, i.invoice_number, c.basis, c.base_amount, c.commission_pct, c.amount, c.currency, c.earned_on, c.detail,
        c.statement_id, s.number AS statement_number, c.affiliate_conversion_id
      FROM market.commissions c
      JOIN market.partners p ON p.id = c.partner_id
      LEFT JOIN market.registrations r ON r.id = c.registration_id
      LEFT JOIN market.affiliate_conversions av ON av.id = c.affiliate_conversion_id
      LEFT JOIN market.affiliate_links al ON al.id = av.link_id
      LEFT JOIN crm.deals d ON d.id = c.deal_id
      LEFT JOIN accounting.invoices i ON i.id = c.invoice_id
      LEFT JOIN market.statements s ON s.id = c.statement_id
      WHERE c.tenant_id = p_tenant ORDER BY c.earned_on DESC LIMIT 1000) x), '[]'::json),
    'statements', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT s.id, s.partner_id, p.name AS partner, s.number, s.period_start, s.period_end, s.currency, s.total, s.status, s.note,
        s.bill_id, b.bill_number, b.status AS bill_status, s.created_at, s.billed_at,
        (SELECT count(*) FROM market.commissions c WHERE c.statement_id = s.id) AS lines
      FROM market.statements s JOIN market.partners p ON p.id = s.partner_id
      LEFT JOIN accounting.bills b ON b.id = s.bill_id
      WHERE s.tenant_id = p_tenant ORDER BY s.created_at DESC LIMIT 300) x), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$function$;

-- Partner portal: as before, plus affiliate lines in commission and an 'affiliate' block (links and their numbers)
CREATE OR REPLACE FUNCTION market.portal(p_token text)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  p market.partners := market.portal_partner(p_token);
  st market.settings;
  ast market.affiliate_settings;
  result JSON;
BEGIN
  st := market.settings_for(p.tenant_id);
  ast := market.affiliate_settings_for(p.tenant_id);
  SELECT json_build_object(
    'partner', json_build_object('name', p.name, 'kind', p.kind, 'status', p.status,
      'tier', (SELECT name FROM market.tiers WHERE id = p.tier_id),
      'commission_pct', coalesce(p.commission_pct, (SELECT commission_pct FROM market.tiers WHERE id = p.tier_id), 0),
      'commission_basis', p.commission_basis),
    'company', (SELECT name FROM public.tenants WHERE id = p.tenant_id),
    'currency', accounting.base_currency(p.tenant_id),
    'protection_days', st.protection_days,
    'can_register', p.status = 'active',
    'registrations', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT r.id, r.title, r.company_name, r.value, r.expected_close, r.created_at, r.decided_at, r.expires_on,
        CASE WHEN r.status = 'approved' AND s.kind = 'won' THEN 'won'
             WHEN r.status = 'approved' AND s.kind = 'lost' THEN 'lost'
             ELSE r.status END AS status,
        CASE WHEN r.status = 'rejected' THEN r.decision_note END AS reason
      FROM market.registrations r
      LEFT JOIN crm.deals d ON d.id = r.deal_id
      LEFT JOIN crm.stages s ON s.id = d.stage_id
      WHERE r.partner_id = p.id ORDER BY r.created_at DESC LIMIT 200) x), '[]'::json),
    'earned', (SELECT coalesce(sum(amount), 0) FROM market.commissions WHERE partner_id = p.id),
    'earned_year', (SELECT coalesce(sum(amount), 0) FROM market.commissions WHERE partner_id = p.id AND earned_on >= date_trunc('year', current_date)),
    'paid', (SELECT coalesce(sum(s.total), 0) FROM market.statements s JOIN accounting.bills b ON b.id = s.bill_id
      WHERE s.partner_id = p.id AND s.status = 'billed' AND b.status = 'paid'),
    'commissions', coalesce((SELECT json_agg(x ORDER BY x.earned_on DESC) FROM (
      SELECT c.earned_on, coalesce(r.company_name, CASE WHEN c.basis = 'affiliate' THEN 'Affiliate sale' END) AS company_name,
        c.basis, c.base_amount, c.commission_pct, c.amount, s.number AS statement
      FROM market.commissions c LEFT JOIN market.registrations r ON r.id = c.registration_id
      LEFT JOIN market.statements s ON s.id = c.statement_id
      WHERE c.partner_id = p.id ORDER BY c.earned_on DESC LIMIT 100) x), '[]'::json),
    'statements', coalesce((SELECT json_agg(x ORDER BY x.period_end DESC) FROM (
      SELECT s.number, s.period_start, s.period_end, s.total, s.currency,
        CASE WHEN s.status = 'billed' AND b.status = 'paid' THEN 'paid'
             WHEN s.status = 'billed' THEN 'approved'
             ELSE s.status END AS status
      FROM market.statements s LEFT JOIN accounting.bills b ON b.id = s.bill_id
      WHERE s.partner_id = p.id AND s.status <> 'void' ORDER BY s.period_end DESC LIMIT 50) x), '[]'::json),
    'affiliate', json_build_object(
      'cookie_days', ast.cookie_days, 'hold_days', ast.hold_days,
      'links', coalesce((SELECT json_agg(x ORDER BY x.name) FROM (
        SELECT l.code, l.name, d.code AS coupon,
          coalesce(l.commission_pct, market.rate_for(p.id, NULL)) AS rate,
          (SELECT count(*) FROM market.affiliate_clicks c WHERE c.link_id = l.id) AS clicks,
          (SELECT count(*) FROM market.affiliate_conversions v WHERE v.link_id = l.id AND v.status <> 'reversed') AS sales,
          (SELECT count(*) FROM market.affiliate_conversions v WHERE v.link_id = l.id AND v.status = 'pending') AS pending,
          (SELECT coalesce(sum(v.commission), 0) FROM market.affiliate_conversions v WHERE v.link_id = l.id AND v.status = 'approved') AS commission
        FROM market.affiliate_links l LEFT JOIN commerce.discount_codes d ON d.id = l.discount_code_id
        WHERE l.partner_id = p.id AND l.active) x), '[]'::json))
  ) INTO result;
  RETURN result;
END;
$function$;

-- Grants -----------------------------------------------------------------------------------------------------------

REVOKE ALL ON FUNCTION marketing.ref_email_key(text), marketing.ref_phone_key(text), marketing.ref_random(int),
  marketing.referral_settings_for(uuid), marketing.referral_issue(uuid), marketing.referral_take_back(uuid, text),
  marketing.referral_on_redemption(), marketing.referral_on_order(), marketing.referral_make_code(uuid, uuid),
  market.affiliate_settings_for(uuid), market.affiliate_order_base(commerce.orders), market.affiliate_sub_base(uuid),
  market.affiliate_settle(uuid), market.affiliate_on_order(), market.affiliate_on_subscription()
  FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION marketing.referral_overview(uuid), marketing.referral_save_settings(uuid, jsonb),
  marketing.referral_code_create(uuid, uuid), marketing.referral_codes_bulk(uuid), marketing.referral_code_delete(uuid, uuid),
  marketing.referral_action(uuid, uuid, text),
  market.affiliate_data(uuid), market.affiliate_save_link(uuid, uuid, jsonb), market.affiliate_delete_link(uuid, uuid),
  market.affiliate_save_settings(uuid, jsonb), market.affiliate_add_conversion(uuid, jsonb), market.affiliate_reverse(uuid, uuid, text)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION marketing.referral_overview(uuid), marketing.referral_save_settings(uuid, jsonb),
  marketing.referral_code_create(uuid, uuid), marketing.referral_codes_bulk(uuid), marketing.referral_code_delete(uuid, uuid),
  marketing.referral_action(uuid, uuid, text),
  market.affiliate_data(uuid), market.affiliate_save_link(uuid, uuid, jsonb), market.affiliate_delete_link(uuid, uuid),
  market.affiliate_save_settings(uuid, jsonb), market.affiliate_add_conversion(uuid, jsonb), market.affiliate_reverse(uuid, uuid, text)
  TO authenticated;

REVOKE ALL ON FUNCTION marketing.affiliate_click(text, text, text, text), marketing.affiliate_attach(text, text, int, text),
  marketing.referral_visit(text) FROM public;
GRANT EXECUTE ON FUNCTION marketing.affiliate_click(text, text, text, text), marketing.affiliate_attach(text, text, int, text),
  marketing.referral_visit(text) TO anon, authenticated;
