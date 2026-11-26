-- 1600: Affiliate/Referral Program
--      Tracks affiliate registrations, referral links, commission earnings, and payouts.
--      Integrates with Today inbox for approvals. Stores commission rules per company.

-- ============================================================
-- Affiliate registrations and settings
-- ============================================================

CREATE TABLE IF NOT EXISTS market.affiliates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL,
  name TEXT NOT NULL,
  email TEXT NOT NULL,
  phone TEXT,
  status TEXT NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'active', 'suspended', 'rejected')),
  commission_rate NUMERIC(5,2) NOT NULL DEFAULT 10,  -- percentage
  tier TEXT DEFAULT 'standard',  -- standard, gold, platinum
  notes TEXT,
  applied_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  approved_at TIMESTAMPTZ,
  approved_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS affiliates_email_tenant ON market.affiliates (tenant_id, lower(email));
CREATE INDEX IF NOT EXISTS affiliates_status ON market.affiliates (tenant_id, status);
CREATE INDEX IF NOT EXISTS affiliates_user ON market.affiliates (tenant_id, user_id);

-- Referral links unique to each affiliate
CREATE TABLE IF NOT EXISTS market.referral_links (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  affiliate_id UUID NOT NULL REFERENCES market.affiliates(id) ON DELETE CASCADE,
  token TEXT NOT NULL UNIQUE,  -- 16-char token for URLs
  utm_source TEXT,
  utm_campaign TEXT,
  clicks INT NOT NULL DEFAULT 0,
  conversions INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS referral_links_affiliate ON market.referral_links (affiliate_id);
CREATE INDEX IF NOT EXISTS referral_links_token ON market.referral_links (token);

-- Track each click on a referral link (spam detection)
CREATE TABLE IF NOT EXISTS market.referral_clicks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  link_id UUID NOT NULL REFERENCES market.referral_links(id) ON DELETE CASCADE,
  ip_address INET,
  user_agent TEXT,
  clicked_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS referral_clicks_link ON market.referral_clicks (link_id, clicked_at);
CREATE INDEX IF NOT EXISTS referral_clicks_ip ON market.referral_clicks (tenant_id, ip_address);

-- Commission ledger: tracks earnings per conversion
CREATE TABLE IF NOT EXISTS market.commissions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  affiliate_id UUID NOT NULL REFERENCES market.affiliates(id) ON DELETE CASCADE,
  source_type TEXT NOT NULL,  -- 'invoice', 'subscription', 'product'
  source_id UUID,  -- reference to invoice, subscription, or order
  amount NUMERIC(12,2) NOT NULL,
  rate NUMERIC(5,2) NOT NULL,  -- the rate applied
  status TEXT NOT NULL DEFAULT 'earned'
    CHECK (status IN ('earned', 'pending_payout', 'paid', 'disputed', 'reversed')),
  payout_id UUID,  -- link to payout batch
  notes TEXT,
  earned_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  paid_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS commissions_affiliate ON market.commissions (tenant_id, affiliate_id, status);
CREATE INDEX IF NOT EXISTS commissions_earned ON market.commissions (tenant_id, earned_at);
CREATE INDEX IF NOT EXISTS commissions_payout ON market.commissions (payout_id);

-- Payout batches
CREATE TABLE IF NOT EXISTS market.payouts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  total_amount NUMERIC(12,2) NOT NULL,
  num_affiliates INT NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'processing', 'completed', 'failed', 'cancelled')),
  payment_method TEXT,  -- 'stripe', 'wise', 'paypal'
  processor_id TEXT,  -- batch ID from payment processor
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  sent_at TIMESTAMPTZ,
  created_by UUID
);
CREATE INDEX IF NOT EXISTS payouts_status ON market.payouts (tenant_id, status);

-- Commission rules per company (can have multiple tiers or products)
CREATE TABLE IF NOT EXISTS market.commission_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  description TEXT,
  source_type TEXT NOT NULL,  -- 'invoice', 'subscription', 'product'
  source_id UUID,  -- specific product/subscription, or NULL for all
  tier TEXT,  -- 'standard', 'gold', 'platinum', or NULL for all
  rate NUMERIC(5,2) NOT NULL,
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS commission_rules_tenant ON market.commission_rules (tenant_id, active);

ALTER TABLE market.affiliates ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.referral_links ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.referral_clicks ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.commissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.payouts ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.commission_rules ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON market.affiliates, market.referral_links, market.referral_clicks,
  market.commissions, market.payouts, market.commission_rules FROM PUBLIC, anon, authenticated;

-- ============================================================
-- Functions
-- ============================================================

-- Generate a unique 16-char token for referral links
CREATE OR REPLACE FUNCTION market.gen_link_token()
RETURNS TEXT LANGUAGE sql AS $$
  SELECT substring(md5(random()::text || clock_timestamp()::text), 1, 16);
$$;

-- Apply for the affiliate program
CREATE OR REPLACE FUNCTION market.apply_affiliate(p_tenant UUID, p_name TEXT, p_email TEXT, p_phone TEXT, p_notes TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(btrim(coalesce(p_name, ''))) < 2 THEN RAISE EXCEPTION 'Name required'; END IF;
  IF length(btrim(coalesce(p_email, ''))) < 5 THEN RAISE EXCEPTION 'Valid email required'; END IF;
  IF EXISTS (SELECT 1 FROM market.affiliates WHERE tenant_id = p_tenant AND lower(email) = lower(btrim(p_email))) THEN
    RAISE EXCEPTION 'Already applied';
  END IF;
  INSERT INTO market.affiliates (tenant_id, user_id, name, email, phone, notes)
  VALUES (p_tenant, auth.uid(), btrim(p_name), lower(btrim(p_email)), btrim(coalesce(p_phone, '')), btrim(coalesce(p_notes, '')))
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

-- List all affiliates with earnings summary (owner only)
CREATE OR REPLACE FUNCTION market.list_affiliates(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM market.require_owner(p_tenant);
  RETURN coalesce((SELECT json_agg(x ORDER BY x.applied_at DESC) FROM (
    SELECT a.id, a.name, a.email, a.status, a.commission_rate, a.tier, a.applied_at, a.approved_at,
      coalesce(sum(c.amount) FILTER (WHERE c.status = 'earned'), 0) AS earned,
      coalesce(sum(c.amount) FILTER (WHERE c.status IN ('pending_payout', 'paid')), 0) AS paid,
      coalesce(count(DISTINCT l.id), 0) AS num_links,
      coalesce(sum(l.clicks), 0) AS total_clicks
    FROM market.affiliates a
    LEFT JOIN market.commissions c ON c.affiliate_id = a.id
    LEFT JOIN market.referral_links l ON l.affiliate_id = a.id
    WHERE a.tenant_id = p_tenant
    GROUP BY a.id
  ) x), '[]'::json);
END;
$$;

-- Approve affiliate (add to Today inbox first)
CREATE OR REPLACE FUNCTION market.approve_affiliate(p_tenant UUID, p_affiliate_id UUID, p_commission_rate NUMERIC)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a market.affiliates;
BEGIN
  PERFORM market.require_owner(p_tenant);
  IF p_commission_rate < 1 OR p_commission_rate > 50 THEN RAISE EXCEPTION 'Commission must be 1-50%'; END IF;
  SELECT * INTO a FROM market.affiliates WHERE id = p_affiliate_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF a.status <> 'pending' THEN RAISE EXCEPTION 'Already ' || a.status; END IF;
  UPDATE market.affiliates SET status = 'active', commission_rate = p_commission_rate, approved_at = now(), approved_by = auth.uid() WHERE id = p_affiliate_id;
END;
$$;

-- Reject affiliate
CREATE OR REPLACE FUNCTION market.reject_affiliate(p_tenant UUID, p_affiliate_id UUID, p_reason TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a market.affiliates;
BEGIN
  PERFORM market.require_owner(p_tenant);
  SELECT * INTO a FROM market.affiliates WHERE id = p_affiliate_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF a.status <> 'pending' THEN RAISE EXCEPTION 'Already ' || a.status; END IF;
  UPDATE market.affiliates SET status = 'rejected', notes = coalesce(p_reason, notes) WHERE id = p_affiliate_id;
END;
$$;

-- Create a referral link for an affiliate
CREATE OR REPLACE FUNCTION market.create_referral_link(p_tenant UUID, p_affiliate_id UUID, p_utm_campaign TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  a market.affiliates;
  v_token TEXT;
  v_id UUID;
BEGIN
  PERFORM market.require_owner(p_tenant);
  SELECT * INTO a FROM market.affiliates WHERE id = p_affiliate_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Affiliate not found'; END IF;
  IF a.status <> 'active' THEN RAISE EXCEPTION 'Only active affiliates can get links'; END IF;
  v_token := market.gen_link_token();
  INSERT INTO market.referral_links (tenant_id, affiliate_id, token, utm_campaign)
  VALUES (p_tenant, p_affiliate_id, v_token, btrim(coalesce(p_utm_campaign, '')))
  RETURNING id INTO v_id;
  RETURN json_build_object('id', v_id, 'token', v_token, 'url', '/ref/' || v_token);
END;
$$;

-- Track a click on a referral link
CREATE OR REPLACE FUNCTION market.track_referral_click(p_token TEXT, p_ip_address INET, p_user_agent TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l market.referral_links;
BEGIN
  SELECT * INTO l FROM market.referral_links WHERE token = p_token FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  INSERT INTO market.referral_clicks (tenant_id, link_id, ip_address, user_agent) VALUES (l.tenant_id, l.id, p_ip_address, p_user_agent);
  UPDATE market.referral_links SET clicks = clicks + 1 WHERE id = l.id;
  RETURN json_build_object('token', p_token);
END;
$$;

-- Get affiliate dashboard (earnings, links, payouts)
CREATE OR REPLACE FUNCTION market.affiliate_dashboard(p_tenant UUID, p_affiliate_id UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  me UUID := auth.uid();
  a market.affiliates;
  v_earned NUMERIC;
  v_pending NUMERIC;
  v_paid NUMERIC;
BEGIN
  SELECT * INTO a FROM market.affiliates WHERE id = p_affiliate_id AND tenant_id = p_tenant;
  IF NOT FOUND OR (a.user_id <> me AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = me AND role IN ('owner', 'admin'))) THEN
    RAISE EXCEPTION 'Not authorized';
  END IF;

  SELECT
    coalesce(sum(amount) FILTER (WHERE status = 'earned'), 0),
    coalesce(sum(amount) FILTER (WHERE status = 'pending_payout'), 0),
    coalesce(sum(amount) FILTER (WHERE status = 'paid'), 0)
  INTO v_earned, v_pending, v_paid
  FROM market.commissions WHERE affiliate_id = p_affiliate_id;

  RETURN json_build_object(
    'affiliate', json_build_object('id', a.id, 'name', a.name, 'email', a.email, 'status', a.status, 'commission_rate', a.commission_rate),
    'earnings', json_build_object('earned', v_earned, 'pending', v_pending, 'paid', v_paid),
    'links', coalesce((SELECT json_agg(json_build_object('id', l.id, 'token', l.token, 'url', '/ref/' || l.token, 'clicks', l.clicks, 'conversions', l.conversions))
      FROM market.referral_links l WHERE l.affiliate_id = a.id), '[]'::json)
  );
END;
$$;

-- List pending affiliate approvals (for Today inbox)
CREATE OR REPLACE FUNCTION market.pending_affiliates(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM market.require_owner(p_tenant);
  RETURN coalesce((SELECT json_agg(json_build_object('id', a.id, 'name', a.name, 'email', a.email, 'applied_at', a.applied_at, 'notes', a.notes))
    FROM market.affiliates a WHERE a.tenant_id = p_tenant AND a.status = 'pending' ORDER BY a.applied_at DESC), '[]'::json);
END;
$$;

-- Revoke access on functions
REVOKE ALL ON FUNCTION market.gen_link_token(), market.apply_affiliate(UUID, TEXT, TEXT, TEXT, TEXT),
  market.list_affiliates(UUID), market.approve_affiliate(UUID, UUID, NUMERIC),
  market.reject_affiliate(UUID, UUID, TEXT), market.create_referral_link(UUID, UUID, TEXT),
  market.track_referral_click(TEXT, INET, TEXT), market.affiliate_dashboard(UUID, UUID),
  market.pending_affiliates(UUID) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION market.apply_affiliate(UUID, TEXT, TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION market.track_referral_click(TEXT, INET, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION market.list_affiliates(UUID), market.approve_affiliate(UUID, UUID, NUMERIC),
  market.reject_affiliate(UUID, UUID, TEXT), market.create_referral_link(UUID, UUID, TEXT),
  market.affiliate_dashboard(UUID, UUID), market.pending_affiliates(UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
