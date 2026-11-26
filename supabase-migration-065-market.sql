-- Run after supabase-migration-064.
-- Partners: channel partners, a multi-seller marketplace, and the app marketplace, in schema market.
--
-- Partners
-- * A partner is a reseller, a referral partner or an agency, optionally on a tier. The commission
--   rate is the partner's own rate, else the tier's rate. A rate per product (inventory item) can be
--   set for a partner or a tier and wins over the general rate on that invoice line.
-- * A partner registers a deal (in their portal, or staff do it for them). Each registration is
--   checked against open and recently won CRM deals and against other partners' live registrations
--   (same company name, ignoring Ltd/Inc and punctuation, or the same contact email). Approving one
--   that clashes needs a choice: link it to the existing deal, or approve it as new anyway.
-- * An approved registration gets a CRM deal (new or linked) and protection for N days.
-- * Commission is worked out from paid invoices: invoices made from a quote on that deal, plus the
--   deal company's invoices dated in the attribution window (12 months by default) after approval.
--   A partner can instead be paid on the won deal value. Each invoice pays one partner only.
--   Commission that is not on a statement yet follows the invoice: if it is no longer paid, it goes.
-- * Commission statements gather a partner's commission for a period. Billing a statement creates a
--   draft vendor bill in Accounting (the partner becomes a vendor), which is approved and paid there.
--
-- Seller marketplace
-- * Sellers go through onboarding (details, agreement, payout details) before they can sell.
--   Payout details are a short note only. Full bank or card numbers are refused.
-- * Orders are recorded per buyer and split per seller line. The marketplace fee is the seller's
--   fee % at the time of the order. A payout run puts each seller's unpaid net on one payout and
--   creates a draft bill for it. Taking card payments from buyers and paying sellers automatically
--   needs Stripe Connect, which is not connected: this is the ledger side.
--
-- App marketplace
-- * market.apps is the catalogue Get-ly offers (the same for every company). Only what the app
--   really has is "available"; "needs_setup" works once something outside is connected.
-- * Each company switches apps on and off (who and when are kept), keeps a setup note, and can ask
--   for an app that is coming soon.
--
-- Portal: /partner/<token> is public. market.portal and market.portal_register take the partner's
-- 64-character token and are the only functions anon can run.

-- Settings ---------------------------------------------------------------------------------------

CREATE TABLE market.settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  commission_account_id UUID REFERENCES accounting.accounts(id) ON DELETE SET NULL,
  payout_account_id UUID REFERENCES accounting.accounts(id) ON DELETE SET NULL,
  protection_days INT NOT NULL DEFAULT 90 CHECK (protection_days BETWEEN 7 AND 730),
  attribution_months INT NOT NULL DEFAULT 12 CHECK (attribution_months BETWEEN 1 AND 60),
  default_fee_pct NUMERIC(5, 2) NOT NULL DEFAULT 10 CHECK (default_fee_pct BETWEEN 0 AND 100),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Partners ---------------------------------------------------------------------------------------

CREATE TABLE market.tiers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(btrim(name)) BETWEEN 1 AND 60),
  commission_pct NUMERIC(5, 2) NOT NULL CHECK (commission_pct BETWEEN 0 AND 100),
  position INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX uq_market_tiers_name ON market.tiers (tenant_id, lower(name));

CREATE TABLE market.partners (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(btrim(name)) BETWEEN 1 AND 160),
  kind TEXT NOT NULL DEFAULT 'reseller' CHECK (kind IN ('reseller', 'referral', 'agency')),
  tier_id UUID REFERENCES market.tiers(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'paused', 'ended')),
  contact_name TEXT CHECK (char_length(contact_name) <= 160),
  email TEXT CHECK (email IS NULL OR email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  phone TEXT CHECK (char_length(phone) <= 40),
  website TEXT CHECK (char_length(website) <= 300),
  commission_pct NUMERIC(5, 2) CHECK (commission_pct BETWEEN 0 AND 100),
  commission_basis TEXT NOT NULL DEFAULT 'invoice' CHECK (commission_basis IN ('invoice', 'deal')),
  attribution_months INT CHECK (attribution_months BETWEEN 1 AND 60),
  vendor_id UUID REFERENCES accounting.vendors(id) ON DELETE SET NULL,
  portal_token TEXT NOT NULL UNIQUE CHECK (portal_token ~ '^[0-9a-f]{64}$'),
  portal_enabled BOOLEAN NOT NULL DEFAULT true,
  notes TEXT CHECK (char_length(notes) <= 2000),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_market_partners_tenant ON market.partners (tenant_id, name);

-- A rate for one product, for one partner or for everyone on a tier
CREATE TABLE market.product_rates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  partner_id UUID REFERENCES market.partners(id) ON DELETE CASCADE,
  tier_id UUID REFERENCES market.tiers(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  commission_pct NUMERIC(5, 2) NOT NULL CHECK (commission_pct BETWEEN 0 AND 100),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK ((partner_id IS NULL) <> (tier_id IS NULL))
);
CREATE UNIQUE INDEX uq_market_product_rates ON market.product_rates
  (tenant_id, coalesce(partner_id, tier_id), item_id);

CREATE TABLE market.registrations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  partner_id UUID NOT NULL REFERENCES market.partners(id) ON DELETE CASCADE,
  company_name TEXT NOT NULL CHECK (char_length(btrim(company_name)) BETWEEN 1 AND 200),
  contact_name TEXT CHECK (char_length(contact_name) <= 160),
  contact_email TEXT CHECK (contact_email IS NULL OR contact_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  contact_phone TEXT CHECK (char_length(contact_phone) <= 40),
  title TEXT NOT NULL CHECK (char_length(btrim(title)) BETWEEN 1 AND 200),
  value NUMERIC(14, 2) CHECK (value >= 0),
  expected_close DATE,
  notes TEXT CHECK (char_length(notes) <= 2000),
  source TEXT NOT NULL DEFAULT 'staff' CHECK (source IN ('portal', 'staff')),
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
  conflicts JSONB NOT NULL DEFAULT '[]',
  deal_id UUID REFERENCES crm.deals(id) ON DELETE SET NULL,
  approved_on DATE,
  expires_on DATE,
  decided_by UUID,
  decided_at TIMESTAMPTZ,
  decision_note TEXT CHECK (char_length(decision_note) <= 500),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_market_registrations_tenant ON market.registrations (tenant_id, status, created_at DESC);
CREATE INDEX idx_market_registrations_partner ON market.registrations (partner_id, created_at DESC);
-- One partner per deal
CREATE UNIQUE INDEX uq_market_registrations_deal ON market.registrations (deal_id) WHERE status = 'approved' AND deal_id IS NOT NULL;

CREATE TABLE market.statements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  partner_id UUID NOT NULL REFERENCES market.partners(id) ON DELETE CASCADE,
  number TEXT NOT NULL,
  period_start DATE NOT NULL,
  period_end DATE NOT NULL CHECK (period_end >= period_start),
  currency TEXT NOT NULL,
  total NUMERIC(14, 2) NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'billed', 'void')),
  bill_id UUID REFERENCES accounting.bills(id) ON DELETE SET NULL,
  note TEXT CHECK (char_length(note) <= 500),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  billed_by UUID,
  billed_at TIMESTAMPTZ,
  UNIQUE (tenant_id, number)
);
CREATE INDEX idx_market_statements_partner ON market.statements (partner_id, period_end DESC);

CREATE TABLE market.commissions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  partner_id UUID NOT NULL REFERENCES market.partners(id) ON DELETE CASCADE,
  registration_id UUID NOT NULL REFERENCES market.registrations(id) ON DELETE CASCADE,
  deal_id UUID REFERENCES crm.deals(id) ON DELETE SET NULL,
  invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE CASCADE,
  basis TEXT NOT NULL CHECK (basis IN ('invoice', 'deal')),
  base_amount NUMERIC(14, 2) NOT NULL,
  commission_pct NUMERIC(7, 3) NOT NULL,
  amount NUMERIC(14, 2) NOT NULL,
  currency TEXT NOT NULL,
  earned_on DATE NOT NULL,
  detail JSONB NOT NULL DEFAULT '[]',
  statement_id UUID REFERENCES market.statements(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK ((basis = 'invoice') = (invoice_id IS NOT NULL))
);
CREATE UNIQUE INDEX uq_market_commissions_invoice ON market.commissions (invoice_id) WHERE invoice_id IS NOT NULL;
CREATE UNIQUE INDEX uq_market_commissions_deal ON market.commissions (registration_id) WHERE basis = 'deal';
CREATE INDEX idx_market_commissions_partner ON market.commissions (partner_id, earned_on DESC);

-- Seller marketplace -----------------------------------------------------------------------------

CREATE TABLE market.sellers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(btrim(name)) BETWEEN 1 AND 160),
  contact_name TEXT CHECK (char_length(contact_name) <= 160),
  email TEXT CHECK (email IS NULL OR email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  phone TEXT CHECK (char_length(phone) <= 40),
  status TEXT NOT NULL DEFAULT 'onboarding' CHECK (status IN ('onboarding', 'active', 'paused', 'removed')),
  details_done BOOLEAN NOT NULL DEFAULT false,
  agreement_signed BOOLEAN NOT NULL DEFAULT false,
  payout_ready BOOLEAN NOT NULL DEFAULT false,
  fee_pct NUMERIC(5, 2) NOT NULL CHECK (fee_pct BETWEEN 0 AND 100),
  payout_method TEXT CHECK (payout_method IN ('bank_transfer', 'paypal', 'cheque', 'other')),
  payout_note TEXT CHECK (char_length(payout_note) <= 200),
  vendor_id UUID REFERENCES accounting.vendors(id) ON DELETE SET NULL,
  notes TEXT CHECK (char_length(notes) <= 2000),
  activated_at TIMESTAMPTZ,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_market_sellers_tenant ON market.sellers (tenant_id, name);

CREATE TABLE market.listings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  seller_id UUID NOT NULL REFERENCES market.sellers(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (char_length(btrim(title)) BETWEEN 1 AND 200),
  sku TEXT CHECK (char_length(sku) <= 60),
  price NUMERIC(14, 2) NOT NULL CHECK (price >= 0),
  stock INT CHECK (stock >= 0),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'live', 'paused')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_market_listings_tenant ON market.listings (tenant_id, seller_id);

CREATE TABLE market.payouts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  seller_id UUID NOT NULL REFERENCES market.sellers(id) ON DELETE CASCADE,
  number TEXT NOT NULL,
  run_date DATE NOT NULL DEFAULT current_date,
  period_end DATE NOT NULL,
  gross NUMERIC(14, 2) NOT NULL,
  fees NUMERIC(14, 2) NOT NULL,
  net NUMERIC(14, 2) NOT NULL,
  currency TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'billed' CHECK (status IN ('billed', 'void')),
  bill_id UUID REFERENCES accounting.bills(id) ON DELETE SET NULL,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);

CREATE TABLE market.orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number TEXT NOT NULL,
  buyer_name TEXT NOT NULL CHECK (char_length(btrim(buyer_name)) BETWEEN 1 AND 160),
  buyer_email TEXT CHECK (buyer_email IS NULL OR buyer_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  order_date DATE NOT NULL DEFAULT current_date,
  status TEXT NOT NULL DEFAULT 'paid' CHECK (status IN ('paid', 'refunded')),
  total NUMERIC(14, 2) NOT NULL DEFAULT 0,
  currency TEXT NOT NULL,
  note TEXT CHECK (char_length(note) <= 500),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  refunded_at TIMESTAMPTZ,
  UNIQUE (tenant_id, number)
);
CREATE INDEX idx_market_orders_tenant ON market.orders (tenant_id, order_date DESC);

CREATE TABLE market.order_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES market.orders(id) ON DELETE CASCADE,
  seller_id UUID NOT NULL REFERENCES market.sellers(id) ON DELETE CASCADE,
  listing_id UUID REFERENCES market.listings(id) ON DELETE SET NULL,
  description TEXT NOT NULL,
  quantity INT NOT NULL CHECK (quantity > 0),
  unit_price NUMERIC(14, 2) NOT NULL CHECK (unit_price >= 0),
  amount NUMERIC(14, 2) NOT NULL,
  fee_pct NUMERIC(5, 2) NOT NULL,
  fee NUMERIC(14, 2) NOT NULL,
  seller_net NUMERIC(14, 2) NOT NULL,
  payout_id UUID REFERENCES market.payouts(id) ON DELETE SET NULL
);
CREATE INDEX idx_market_order_lines_order ON market.order_lines (order_id);
CREATE INDEX idx_market_order_lines_seller ON market.order_lines (seller_id) WHERE payout_id IS NULL;

-- App marketplace --------------------------------------------------------------------------------

CREATE TABLE market.apps (
  key TEXT PRIMARY KEY CHECK (key ~ '^[a-z0-9-]{2,40}$'),
  name TEXT NOT NULL,
  category TEXT NOT NULL,
  summary TEXT NOT NULL,
  details TEXT,
  status TEXT NOT NULL CHECK (status IN ('available', 'needs_setup', 'coming_soon')),
  setup_path TEXT,
  setup_label TEXT,
  needs TEXT,
  position INT NOT NULL DEFAULT 0
);

CREATE TABLE market.installs (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  app_key TEXT NOT NULL REFERENCES market.apps(key) ON DELETE CASCADE,
  status TEXT NOT NULL CHECK (status IN ('installed', 'removed', 'requested')),
  note TEXT CHECK (char_length(note) <= 1000),
  installed_by UUID,
  installed_at TIMESTAMPTZ,
  removed_by UUID,
  removed_at TIMESTAMPTZ,
  requested_by UUID,
  requested_at TIMESTAMPTZ,
  PRIMARY KEY (tenant_id, app_key)
);

INSERT INTO market.apps (key, name, category, summary, details, status, setup_path, setup_label, needs, position) VALUES
  ('quickbooks-import', 'QuickBooks import', 'Accounting', 'Bring customers, vendors, products and your chart of accounts over from QuickBooks Online.',
   'Export each list from QuickBooks as a CSV and upload it. Columns are matched for you and you can change any of them.', 'available', '/saas/import', 'Open import', NULL, 10),
  ('xero-import', 'Xero import', 'Accounting', 'Move contacts, items and accounts from Xero with its standard exports.',
   'Export from Xero (Contacts, Chart of accounts, Products and services) and upload the files.', 'available', '/saas/import', 'Open import', NULL, 20),
  ('zoho-import', 'Zoho import', 'Accounting', 'Move records from Zoho CRM, Books or Inventory.', NULL, 'available', '/saas/import', 'Open import', NULL, 30),
  ('bank-statements', 'Bank statement import', 'Banking', 'Upload a CSV or OFX statement from any bank and match it to your books.', NULL,
   'available', '/saas/accounting/banking', 'Open banking', NULL, 40),
  ('webhooks', 'Webhooks', 'Developer', 'Send invoices, payments, deals and more to any web address the moment they happen.',
   'Signed with a secret, retried when the other side is down, with a delivery log.', 'available', '/saas/integrations', 'Open webhooks', NULL, 50),
  ('rest-api', 'REST API', 'Developer', 'Read and write your data from your own code with API keys.', NULL,
   'available', '/saas/integrations/keys', 'Open API keys', NULL, 60),
  ('zapier', 'Zapier', 'Automation', 'Connect thousands of apps through Zapier using incoming and outgoing webhooks.',
   'Use a Zapier webhook step: incoming webhooks create leads here, outgoing webhooks start a Zap.', 'available', '/saas/integrations/inbound', 'Open incoming webhooks', NULL, 70),
  ('calendars', 'Google, Outlook and Apple calendars', 'Scheduling', 'Block busy times from each person''s calendar and see bookings in it.',
   'Each person adds the private calendar address from Google, Outlook or Apple. Only start and end times are read.', 'available', '/saas/scheduler/settings', 'Open scheduler settings', NULL, 80),
  ('stripe-payments', 'Stripe card payments', 'Payments', 'Let customers pay invoices by card from a pay-now link.',
   'Choose the account card payments land in from an invoice''s pay link. Payments are recorded on the invoice automatically.', 'needs_setup', '/saas/accounting', 'Open invoices', 'A Stripe account connected to Get-ly', 90),
  ('whatsapp', 'WhatsApp Business', 'Messaging', 'Answer WhatsApp messages in the chat inbox and send booking reminders.',
   'Save your WhatsApp phone number id in chat settings.', 'needs_setup', '/saas/chat/settings', 'Open chat settings', 'A WhatsApp Business Platform account from Meta', 100),
  ('resend-email', 'Email sending (Resend)', 'Messaging', 'Send CRM emails and automatic payment reminders from your own domain.',
   NULL, 'needs_setup', '/saas/accounting/reminders', 'Open reminders', 'A Resend account and a verified sending domain', 110),
  ('ai-assistants', 'Claude and other AI assistants (MCP)', 'AI', 'Let your AI assistant read your numbers and suggest next steps through the Brain.',
   NULL, 'needs_setup', '/saas/brain', 'Open Brain', 'The Brain MCP server switched on for your workspace', 120),
  ('stripe-connect', 'Stripe Connect payouts', 'Payments', 'Collect marketplace orders by card and pay sellers automatically.',
   'Today you record orders and payouts here and pay sellers from the bills Get-ly creates.', 'coming_soon', NULL, NULL, 'A Stripe Connect platform account', 130),
  ('shopify', 'Shopify', 'Commerce', 'Bring Shopify orders, customers and stock into Get-ly.', NULL, 'coming_soon', NULL, NULL, NULL, 140),
  ('slack', 'Slack', 'Messaging', 'Post new deals, paid invoices and alerts to a Slack channel.',
   'Until then, a Zapier step can forward any webhook to Slack.', 'coming_soon', NULL, NULL, NULL, 150),
  ('plaid', 'Plaid bank feeds', 'Banking', 'Pull bank transactions in every day without uploading statements.', NULL, 'coming_soon', NULL, NULL, NULL, 160),
  ('zatca', 'ZATCA e-invoicing', 'Tax', 'Issue Saudi e-invoices (Fatoora) with the QR code and clearance.', NULL, 'coming_soon', NULL, NULL, NULL, 170);

-- Security ---------------------------------------------------------------------------------------

ALTER TABLE market.settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.tiers ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.partners ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.product_rates ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.registrations ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.statements ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.commissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.sellers ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.listings ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.payouts ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.order_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.apps ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.installs ENABLE ROW LEVEL SECURITY;

DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['settings', 'tiers', 'partners', 'product_rates', 'registrations', 'statements', 'commissions',
    'sellers', 'listings', 'payouts', 'orders', 'order_lines', 'installs'] LOOP
    EXECUTE format('CREATE POLICY tenant_rows ON market.%I FOR SELECT TO authenticated
      USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())))', t);
    EXECUTE format('REVOKE ALL ON market.%I FROM public, anon', t);
    EXECUTE format('GRANT SELECT ON market.%I TO authenticated', t);
  END LOOP;
END $$;
CREATE POLICY everyone ON market.apps FOR SELECT TO authenticated USING (true);
REVOKE ALL ON market.apps FROM public, anon;
GRANT SELECT ON market.apps TO authenticated;

-- Helpers ----------------------------------------------------------------------------------------

CREATE FUNCTION market.require_reader(p_tenant UUID)
RETURNS VOID
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
END;
$$;

-- "Acme Ltd." and "ACME limited" are the same company. Only a leading "the" and trailing company
-- words are dropped, so "Riverside Co-working" keeps its "co".
CREATE FUNCTION market.norm_name(p_name TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT nullif(btrim(regexp_replace(regexp_replace(
    ' ' || regexp_replace(replace(lower(coalesce(p_name, '')), '&', ' and '), '[^a-z0-9]+', ' ', 'g') || ' ',
    '^ +the ', ' '),
    '( (ltd|limited|inc|incorporated|llc|llp|plc|co|corp|corporation|company|group|gmbh|sa|pty|holdings))+ *$', ' ')), '')
$$;
CREATE FUNCTION market.norm_key(p_name TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT nullif(replace(coalesce(market.norm_name(p_name), ''), ' ', ''), '') $$;

CREATE FUNCTION market.settings_for(p_tenant UUID)
RETURNS market.settings
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(
    (SELECT s FROM market.settings s WHERE s.tenant_id = p_tenant),
    ROW(p_tenant, NULL, NULL, 90, 12, 10, now())::market.settings)
$$;

CREATE FUNCTION market.next_number(p_tenant UUID, p_table TEXT, p_prefix TEXT)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  n BIGINT;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || p_table, 65));
  EXECUTE format('SELECT coalesce(max(substring(number FROM ''\d+$'')::bigint), 0) + 1 FROM market.%I WHERE tenant_id = $1', p_table)
    INTO n USING p_tenant;
  RETURN p_prefix || lpad(n::text, 4, '0');
END;
$$;

-- Turns a partner or seller into an accounting vendor once, so their bills have someone to pay
CREATE FUNCTION market.vendor_for(p_tenant UUID, p_name TEXT, p_email TEXT, p_phone TEXT)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v UUID;
BEGIN
  SELECT id INTO v FROM accounting.vendors WHERE tenant_id = p_tenant AND lower(name) = lower(btrim(p_name)) AND is_active LIMIT 1;
  IF v IS NULL THEN
    INSERT INTO accounting.vendors (tenant_id, name, email, phone) VALUES (p_tenant, btrim(p_name), p_email, p_phone) RETURNING id INTO v;
  END IF;
  RETURN v;
END;
$$;

CREATE FUNCTION market.require_expense_account(p_tenant UUID, p_account UUID, p_what TEXT)
RETURNS VOID
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF p_account IS NULL OR NOT EXISTS (
    SELECT 1 FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant AND type = 'expense' AND is_active AND NOT is_cash
  ) THEN
    RAISE EXCEPTION 'Choose the expense account for % in Partners settings first', p_what;
  END IF;
END;
$$;

-- Everything a registration may clash with: open or recently won CRM deals for the same company or
-- contact email, and other partners' pending or protected registrations
CREATE FUNCTION market.find_conflicts(p_tenant UUID, p_registration UUID, p_partner UUID, p_company TEXT, p_email TEXT)
RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH me AS (SELECT market.norm_key(p_company) AS k, lower(nullif(btrim(p_email), '')) AS e),
  own AS (SELECT deal_id FROM market.registrations WHERE id = p_registration)
  SELECT coalesce(jsonb_agg(x ORDER BY x->>'kind', x->>'title'), '[]'::jsonb) FROM (
    SELECT DISTINCT jsonb_build_object('kind', 'deal', 'id', d.id, 'title', d.title, 'company', c.name, 'stage', s.name,
      'stage_kind', s.kind, 'value', d.value, 'match', CASE WHEN market.norm_key(c.name) = me.k THEN 'company' ELSE 'email' END) AS x
    FROM crm.deals d
    JOIN crm.stages s ON s.id = d.stage_id
    LEFT JOIN crm.companies c ON c.id = d.company_id
    LEFT JOIN crm.contacts ct ON ct.id = d.contact_id
    CROSS JOIN me
    WHERE d.tenant_id = p_tenant
      AND (s.kind = 'open' OR (s.kind = 'won' AND d.closed_at > now() - interval '12 months'))
      AND d.id IS DISTINCT FROM (SELECT deal_id FROM own)
      AND ((me.k IS NOT NULL AND market.norm_key(c.name) = me.k) OR (me.e IS NOT NULL AND lower(ct.email) = me.e))
    UNION ALL
    SELECT jsonb_build_object('kind', 'registration', 'id', r.id, 'title', r.title, 'company', r.company_name,
      'partner', p.name, 'status', r.status, 'expires_on', r.expires_on,
      'match', CASE WHEN market.norm_key(r.company_name) = me.k THEN 'company' ELSE 'email' END)
    FROM market.registrations r
    JOIN market.partners p ON p.id = r.partner_id
    CROSS JOIN me
    WHERE r.tenant_id = p_tenant AND r.id IS DISTINCT FROM p_registration AND r.partner_id IS DISTINCT FROM p_partner
      AND (r.status = 'pending' OR (r.status = 'approved' AND (r.expires_on IS NULL OR r.expires_on >= current_date)))
      AND ((me.k IS NOT NULL AND market.norm_key(r.company_name) = me.k) OR (me.e IS NOT NULL AND lower(r.contact_email) = me.e))
  ) q
$$;

-- The commission % for one invoice line: partner's product rate, tier's product rate, partner rate, tier rate
CREATE FUNCTION market.rate_for(p_partner UUID, p_item UUID)
RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(
    (SELECT r.commission_pct FROM market.product_rates r WHERE r.partner_id = p.id AND r.item_id = p_item),
    (SELECT r.commission_pct FROM market.product_rates r WHERE r.tier_id = p.tier_id AND r.item_id = p_item),
    p.commission_pct,
    (SELECT t.commission_pct FROM market.tiers t WHERE t.id = p.tier_id),
    0)
  FROM market.partners p WHERE p.id = p_partner
$$;

-- Works commission out again from paid invoices and won deals. Lines already on a statement never change.
CREATE FUNCTION market.calc_commissions(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  st market.settings := market.settings_for(p_tenant);
  home TEXT := accounting.base_currency(p_tenant);
  removed INT;
  added INT := 0;
  v_count INT;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || 'commissions', 65));

  -- Commission whose invoice is no longer paid, or whose registration is no longer approved
  DELETE FROM market.commissions c
  WHERE c.tenant_id = p_tenant AND c.statement_id IS NULL AND (
    NOT EXISTS (SELECT 1 FROM market.registrations r WHERE r.id = c.registration_id AND r.status = 'approved')
    OR (c.basis = 'invoice' AND NOT EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.id = c.invoice_id AND i.status = 'paid'))
    OR (c.basis = 'deal' AND NOT EXISTS (
      SELECT 1 FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id WHERE d.id = c.deal_id AND s.kind = 'won'))
    OR c.basis <> (SELECT p.commission_basis FROM market.partners p WHERE p.id = c.partner_id)
  );
  GET DIAGNOSTICS removed = ROW_COUNT;

  -- Paid on the won deal value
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

  -- Paid on invoices: from a quote on the deal, or the deal company's invoices in the window.
  -- Lines are scaled to the invoice subtotal (before tax) and turned into the home currency.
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

  RETURN json_build_object('added', added, 'removed', removed);
END;
$$;

-- Partners: reads --------------------------------------------------------------------------------

CREATE FUNCTION market.partner_data(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  st market.settings := market.settings_for(p_tenant);
  result JSON;
BEGIN
  PERFORM market.require_reader(p_tenant);
  SELECT json_build_object(
    'currency', accounting.base_currency(p_tenant),
    'settings', json_build_object('commission_account_id', st.commission_account_id, 'payout_account_id', st.payout_account_id,
      'protection_days', st.protection_days, 'attribution_months', st.attribution_months, 'default_fee_pct', st.default_fee_pct),
    'tiers', coalesce((SELECT json_agg(json_build_object('id', t.id, 'name', t.name, 'commission_pct', t.commission_pct, 'position', t.position,
        'partners', (SELECT count(*) FROM market.partners p WHERE p.tier_id = t.id)) ORDER BY t.position, t.commission_pct DESC, t.name)
      FROM market.tiers t WHERE t.tenant_id = p_tenant), '[]'::json),
    'partners', coalesce((SELECT json_agg(x ORDER BY x.status = 'ended', x.name) FROM (
      SELECT p.id, p.name, p.kind, p.tier_id, t.name AS tier, p.status, p.contact_name, p.email, p.phone, p.website,
        p.commission_pct, p.commission_basis, p.attribution_months, p.vendor_id, p.portal_token, p.portal_enabled, p.notes, p.created_at,
        coalesce(p.commission_pct, t.commission_pct, 0) AS effective_pct,
        (SELECT count(*) FROM market.registrations r WHERE r.partner_id = p.id) AS registrations,
        (SELECT count(*) FROM market.registrations r WHERE r.partner_id = p.id AND r.status = 'pending') AS pending,
        (SELECT count(*) FROM market.registrations r WHERE r.partner_id = p.id AND r.status = 'approved') AS approved,
        (SELECT coalesce(sum(c.base_amount), 0) FROM market.commissions c WHERE c.partner_id = p.id) AS revenue,
        (SELECT coalesce(sum(c.amount), 0) FROM market.commissions c WHERE c.partner_id = p.id) AS earned,
        (SELECT coalesce(sum(c.amount), 0) FROM market.commissions c LEFT JOIN market.statements s ON s.id = c.statement_id
          LEFT JOIN accounting.bills b ON b.id = s.bill_id
          WHERE c.partner_id = p.id AND (c.statement_id IS NULL OR s.status = 'open' OR b.status IS DISTINCT FROM 'paid')) AS due
      FROM market.partners p LEFT JOIN market.tiers t ON t.id = p.tier_id
      WHERE p.tenant_id = p_tenant) x), '[]'::json),
    'product_rates', coalesce((SELECT json_agg(json_build_object('id', r.id, 'partner_id', r.partner_id, 'tier_id', r.tier_id,
        'item_id', r.item_id, 'item', i.name, 'commission_pct', r.commission_pct,
        'who', coalesce(p.name, t.name || ' tier')) ORDER BY coalesce(p.name, t.name), i.name)
      FROM market.product_rates r JOIN inventory.items i ON i.id = r.item_id
      LEFT JOIN market.partners p ON p.id = r.partner_id LEFT JOIN market.tiers t ON t.id = r.tier_id
      WHERE r.tenant_id = p_tenant), '[]'::json),
    'items', coalesce((SELECT json_agg(json_build_object('id', i.id, 'name', i.name) ORDER BY i.name)
      FROM inventory.items i WHERE i.tenant_id = p_tenant), '[]'::json),
    'expense_accounts', coalesce((SELECT json_agg(json_build_object('id', a.id, 'code', a.code, 'name', a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.type = 'expense' AND a.is_active AND NOT a.is_cash), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION market.registrations(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM market.require_reader(p_tenant);
  RETURN coalesce((SELECT json_agg(x ORDER BY x.status <> 'pending', x.created_at DESC) FROM (
    SELECT r.id, r.partner_id, p.name AS partner, p.kind AS partner_kind, r.company_name, r.contact_name, r.contact_email, r.contact_phone,
      r.title, r.value, r.expected_close, r.notes, r.source, r.status, r.deal_id, d.title AS deal_title, s.name AS deal_stage, s.kind AS deal_kind,
      r.approved_on, r.expires_on, r.decided_at, r.decision_note, r.created_at,
      discuss.display_name(p_tenant, r.decided_by) AS decided_by_name,
      -- Pending ones are checked again now, as the pipeline may have changed since
      CASE WHEN r.status = 'pending' THEN market.find_conflicts(p_tenant, r.id, r.partner_id, r.company_name, r.contact_email) ELSE r.conflicts END AS conflicts
    FROM market.registrations r
    JOIN market.partners p ON p.id = r.partner_id
    LEFT JOIN crm.deals d ON d.id = r.deal_id
    LEFT JOIN crm.stages s ON s.id = d.stage_id
    WHERE r.tenant_id = p_tenant
    ORDER BY r.created_at DESC LIMIT 500) x), '[]'::json);
END;
$$;

CREATE FUNCTION market.commission_data(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM market.require_reader(p_tenant);
  SELECT json_build_object(
    'currency', accounting.base_currency(p_tenant),
    'lines', coalesce((SELECT json_agg(x ORDER BY x.earned_on DESC) FROM (
      SELECT c.id, c.partner_id, p.name AS partner, c.registration_id, r.company_name, c.deal_id, d.title AS deal_title,
        c.invoice_id, i.invoice_number, c.basis, c.base_amount, c.commission_pct, c.amount, c.currency, c.earned_on, c.detail,
        c.statement_id, s.number AS statement_number
      FROM market.commissions c
      JOIN market.partners p ON p.id = c.partner_id
      JOIN market.registrations r ON r.id = c.registration_id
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
$$;

-- Partners: writes -------------------------------------------------------------------------------

CREATE FUNCTION market.save_settings(p_tenant UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_comm UUID := nullif(p_data->>'commission_account_id', '')::uuid;
  v_pay UUID := nullif(p_data->>'payout_account_id', '')::uuid;
  v_days INT := coalesce(nullif(p_data->>'protection_days', '')::int, 90);
  v_months INT := coalesce(nullif(p_data->>'attribution_months', '')::int, 12);
  v_fee NUMERIC := coalesce(nullif(p_data->>'default_fee_pct', '')::numeric, 10);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_comm IS NOT NULL THEN PERFORM market.require_expense_account(p_tenant, v_comm, 'partner commissions'); END IF;
  IF v_pay IS NOT NULL THEN PERFORM market.require_expense_account(p_tenant, v_pay, 'seller payouts'); END IF;
  IF v_days NOT BETWEEN 7 AND 730 THEN RAISE EXCEPTION 'Protect registered deals for between 7 and 730 days'; END IF;
  IF v_months NOT BETWEEN 1 AND 60 THEN RAISE EXCEPTION 'Pay commission for between 1 and 60 months'; END IF;
  IF v_fee NOT BETWEEN 0 AND 100 THEN RAISE EXCEPTION 'The marketplace fee must be between 0 and 100%%'; END IF;
  INSERT INTO market.settings (tenant_id, commission_account_id, payout_account_id, protection_days, attribution_months, default_fee_pct)
  VALUES (p_tenant, v_comm, v_pay, v_days, v_months, v_fee)
  ON CONFLICT (tenant_id) DO UPDATE SET commission_account_id = excluded.commission_account_id, payout_account_id = excluded.payout_account_id,
    protection_days = excluded.protection_days, attribution_months = excluded.attribution_months,
    default_fee_pct = excluded.default_fee_pct, updated_at = now();
END;
$$;

CREATE FUNCTION market.save_tier(p_tenant UUID, p_tier UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
  v_name TEXT := left(btrim(coalesce(p_data->>'name', '')), 60);
  v_pct NUMERIC := nullif(p_data->>'commission_pct', '')::numeric;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_name = '' THEN RAISE EXCEPTION 'Give the tier a name'; END IF;
  IF v_pct IS NULL OR v_pct NOT BETWEEN 0 AND 100 THEN RAISE EXCEPTION 'Enter a commission between 0 and 100%%'; END IF;
  IF EXISTS (SELECT 1 FROM market.tiers WHERE tenant_id = p_tenant AND lower(name) = lower(v_name) AND id IS DISTINCT FROM p_tier) THEN
    RAISE EXCEPTION 'There is already a tier called %', v_name;
  END IF;
  IF p_tier IS NULL THEN
    INSERT INTO market.tiers (tenant_id, name, commission_pct, position)
    VALUES (p_tenant, v_name, v_pct, coalesce(nullif(p_data->>'position', '')::int, (SELECT count(*) FROM market.tiers WHERE tenant_id = p_tenant)::int))
    RETURNING id INTO v_id;
  ELSE
    UPDATE market.tiers SET name = v_name, commission_pct = v_pct, position = coalesce(nullif(p_data->>'position', '')::int, position)
    WHERE id = p_tier AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION market.delete_tier(p_tenant UUID, p_tier UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF EXISTS (SELECT 1 FROM market.partners WHERE tier_id = p_tier) THEN
    RAISE EXCEPTION 'Move the partners on this tier to another tier first';
  END IF;
  DELETE FROM market.tiers WHERE id = p_tier AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

CREATE FUNCTION market.save_partner(p_tenant UUID, p_partner UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
  v_name TEXT := left(btrim(coalesce(p_data->>'name', '')), 160);
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'reseller');
  v_tier UUID := nullif(p_data->>'tier_id', '')::uuid;
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'active');
  v_email TEXT := nullif(lower(btrim(coalesce(p_data->>'email', ''))), '');
  v_pct NUMERIC := nullif(p_data->>'commission_pct', '')::numeric;
  v_basis TEXT := coalesce(nullif(p_data->>'commission_basis', ''), 'invoice');
  v_months INT := nullif(p_data->>'attribution_months', '')::int;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_name = '' THEN RAISE EXCEPTION 'Enter the partner''s name'; END IF;
  IF v_kind NOT IN ('reseller', 'referral', 'agency') THEN RAISE EXCEPTION 'Choose reseller, referral or agency'; END IF;
  IF v_status NOT IN ('active', 'paused', 'ended') THEN RAISE EXCEPTION 'Choose active, paused or ended'; END IF;
  IF v_basis NOT IN ('invoice', 'deal') THEN RAISE EXCEPTION 'Choose how commission is worked out'; END IF;
  IF v_email IS NOT NULL AND v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  IF v_pct IS NOT NULL AND v_pct NOT BETWEEN 0 AND 100 THEN RAISE EXCEPTION 'Enter a commission between 0 and 100%%'; END IF;
  IF v_months IS NOT NULL AND v_months NOT BETWEEN 1 AND 60 THEN RAISE EXCEPTION 'Pay commission for between 1 and 60 months'; END IF;
  IF v_tier IS NOT NULL AND NOT EXISTS (SELECT 1 FROM market.tiers WHERE id = v_tier AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Tier not found';
  END IF;
  IF v_tier IS NULL AND v_pct IS NULL THEN RAISE EXCEPTION 'Choose a tier or enter the partner''s own commission'; END IF;

  IF p_partner IS NULL THEN
    INSERT INTO market.partners (tenant_id, name, kind, tier_id, status, contact_name, email, phone, website, commission_pct,
      commission_basis, attribution_months, portal_token, notes, created_by)
    VALUES (p_tenant, v_name, v_kind, v_tier, v_status, nullif(left(btrim(coalesce(p_data->>'contact_name', '')), 160), ''), v_email,
      nullif(left(btrim(coalesce(p_data->>'phone', '')), 40), ''), nullif(left(btrim(coalesce(p_data->>'website', '')), 300), ''),
      v_pct, v_basis, v_months, encode(extensions.gen_random_bytes(32), 'hex'),
      nullif(left(btrim(coalesce(p_data->>'notes', '')), 2000), ''), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE market.partners SET name = v_name, kind = v_kind, tier_id = v_tier, status = v_status,
      contact_name = nullif(left(btrim(coalesce(p_data->>'contact_name', '')), 160), ''), email = v_email,
      phone = nullif(left(btrim(coalesce(p_data->>'phone', '')), 40), ''), website = nullif(left(btrim(coalesce(p_data->>'website', '')), 300), ''),
      commission_pct = v_pct, commission_basis = v_basis, attribution_months = v_months,
      portal_enabled = coalesce((p_data->>'portal_enabled')::boolean, portal_enabled),
      notes = nullif(left(btrim(coalesce(p_data->>'notes', '')), 2000), ''), updated_at = now()
    WHERE id = p_partner AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- A new portal address; the old one stops working at once
CREATE FUNCTION market.new_portal_link(p_tenant UUID, p_partner UUID)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  t TEXT := encode(extensions.gen_random_bytes(32), 'hex');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE market.partners SET portal_token = t, updated_at = now() WHERE id = p_partner AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN t;
END;
$$;

CREATE FUNCTION market.save_product_rate(p_tenant UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
  v_partner UUID := nullif(p_data->>'partner_id', '')::uuid;
  v_tier UUID := nullif(p_data->>'tier_id', '')::uuid;
  v_item UUID := nullif(p_data->>'item_id', '')::uuid;
  v_pct NUMERIC := nullif(p_data->>'commission_pct', '')::numeric;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF (v_partner IS NULL) = (v_tier IS NULL) THEN RAISE EXCEPTION 'Choose a partner or a tier'; END IF;
  IF v_partner IS NOT NULL AND NOT EXISTS (SELECT 1 FROM market.partners WHERE id = v_partner AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Partner not found'; END IF;
  IF v_tier IS NOT NULL AND NOT EXISTS (SELECT 1 FROM market.tiers WHERE id = v_tier AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Tier not found'; END IF;
  IF v_item IS NULL OR NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = v_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a product'; END IF;
  IF v_pct IS NULL OR v_pct NOT BETWEEN 0 AND 100 THEN RAISE EXCEPTION 'Enter a commission between 0 and 100%%'; END IF;
  INSERT INTO market.product_rates (tenant_id, partner_id, tier_id, item_id, commission_pct)
  VALUES (p_tenant, v_partner, v_tier, v_item, v_pct)
  ON CONFLICT (tenant_id, coalesce(partner_id, tier_id), item_id) DO UPDATE SET commission_pct = excluded.commission_pct
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE FUNCTION market.delete_product_rate(p_tenant UUID, p_rate UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM market.product_rates WHERE id = p_rate AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

-- Shared by staff and the portal. Returns the new registration.
CREATE FUNCTION market.add_registration(p_tenant UUID, p_partner UUID, p_data JSONB, p_source TEXT, p_user UUID)
RETURNS market.registrations
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  reg market.registrations;
  v_company TEXT := left(btrim(coalesce(p_data->>'company_name', '')), 200);
  v_email TEXT := nullif(lower(btrim(coalesce(p_data->>'contact_email', ''))), '');
  v_title TEXT := left(btrim(coalesce(p_data->>'title', '')), 200);
  v_value NUMERIC := nullif(p_data->>'value', '')::numeric;
  v_close DATE := nullif(p_data->>'expected_close', '')::date;
BEGIN
  IF v_company = '' THEN RAISE EXCEPTION 'Enter the customer''s company name'; END IF;
  IF v_email IS NOT NULL AND v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  IF v_value IS NOT NULL AND (v_value < 0 OR v_value > 999999999999) THEN RAISE EXCEPTION 'Enter a deal value of zero or more'; END IF;
  IF v_close IS NOT NULL AND v_close < current_date - 365 THEN RAISE EXCEPTION 'The expected close date is too far in the past'; END IF;
  IF v_title = '' THEN v_title := v_company; END IF;

  INSERT INTO market.registrations (tenant_id, partner_id, company_name, contact_name, contact_email, contact_phone, title, value,
    expected_close, notes, source, conflicts, created_by)
  VALUES (p_tenant, p_partner, v_company, nullif(left(btrim(coalesce(p_data->>'contact_name', '')), 160), ''), v_email,
    nullif(left(btrim(coalesce(p_data->>'contact_phone', '')), 40), ''), v_title, round(v_value, 2), v_close,
    nullif(left(btrim(coalesce(p_data->>'notes', '')), 2000), ''), p_source,
    market.find_conflicts(p_tenant, NULL, p_partner, v_company, v_email), p_user)
  RETURNING * INTO reg;

  -- Let owners and admins know there is something to review
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT p_tenant, m.user_id, 'New deal registration',
    (SELECT name FROM market.partners WHERE id = p_partner) || ' registered ' || v_company
      || CASE WHEN jsonb_array_length(reg.conflicts) > 0 THEN '. It may clash with a deal you already have.' ELSE '.' END,
    '/saas/partners/registrations', 'market-registration-' || reg.id
  FROM public.tenant_members m
  WHERE m.tenant_id = p_tenant AND m.role IN ('owner', 'admin') AND m.user_id IS DISTINCT FROM p_user;
  RETURN reg;
END;
$$;

CREATE FUNCTION market.register_deal(p_tenant UUID, p_partner UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  reg market.registrations;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM market.partners WHERE id = p_partner AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Partner not found'; END IF;
  reg := market.add_registration(p_tenant, p_partner, p_data, 'staff', auth.uid());
  RETURN json_build_object('id', reg.id, 'conflicts', reg.conflicts);
END;
$$;

-- Approve: link the registration to an existing deal (p_deal), or make a new CRM deal.
-- If it clashes with something and no deal is given, p_override must be true.
CREATE FUNCTION market.approve_registration(p_tenant UUID, p_registration UUID, p_deal UUID, p_override BOOLEAN, p_note TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  reg market.registrations;
  partner market.partners;
  st market.settings := market.settings_for(p_tenant);
  clash JSONB;
  first_clash JSONB;
  v_deal UUID := p_deal;
  v_company UUID;
  v_contact UUID;
  v_customer UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO reg FROM market.registrations WHERE id = p_registration AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF reg.status <> 'pending' THEN RAISE EXCEPTION 'This registration has already been decided'; END IF;
  SELECT * INTO partner FROM market.partners WHERE id = reg.partner_id;

  clash := market.find_conflicts(p_tenant, reg.id, reg.partner_id, reg.company_name, reg.contact_email);
  -- Another partner already protects this customer: only a person can decide, with eyes open
  IF v_deal IS NULL AND jsonb_array_length(clash) > 0 AND NOT coalesce(p_override, false) THEN
    first_clash := clash->0;
    IF first_clash->>'kind' = 'deal' THEN
      RAISE EXCEPTION 'This may already be in your pipeline: % (%). Link it to that deal, or approve it as a new deal anyway.',
        first_clash->>'title', coalesce(first_clash->>'company', 'same contact');
    ELSE
      RAISE EXCEPTION '% has also registered %. Reject one of them, or approve this one anyway.',
        first_clash->>'partner', first_clash->>'company';
    END IF;
  END IF;

  IF v_deal IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM crm.deals WHERE id = v_deal AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Deal not found'; END IF;
    IF EXISTS (SELECT 1 FROM market.registrations WHERE deal_id = v_deal AND status = 'approved') THEN
      RAISE EXCEPTION 'That deal already belongs to another partner registration';
    END IF;
  ELSE
    -- A new deal for the company (found by name, or added), with the contact if an email was given
    SELECT id, customer_id INTO v_company, v_customer FROM crm.companies
      WHERE tenant_id = p_tenant AND market.norm_key(name) = market.norm_key(reg.company_name) ORDER BY created_at LIMIT 1;
    IF v_company IS NULL THEN
      INSERT INTO crm.companies (tenant_id, name, notes) VALUES (p_tenant, reg.company_name, 'From partner ' || partner.name)
      RETURNING id INTO v_company;
    END IF;
    IF reg.contact_email IS NOT NULL THEN
      SELECT id INTO v_contact FROM crm.contacts WHERE tenant_id = p_tenant AND lower(email) = reg.contact_email LIMIT 1;
    END IF;
    IF v_contact IS NULL AND coalesce(reg.contact_name, reg.contact_email) IS NOT NULL THEN
      INSERT INTO crm.contacts (tenant_id, name, email, phone, company_id, source)
      VALUES (p_tenant, coalesce(reg.contact_name, split_part(reg.contact_email, '@', 1)), reg.contact_email, reg.contact_phone, v_company, 'Partner')
      RETURNING id INTO v_contact;
    END IF;
    INSERT INTO crm.deals (tenant_id, title, value, company_id, contact_id, expected_close, source)
    VALUES (p_tenant, reg.title, reg.value, v_company, v_contact, reg.expected_close, 'Partner: ' || left(partner.name, 80))
    RETURNING id INTO v_deal;
  END IF;

  UPDATE market.registrations SET status = 'approved', deal_id = v_deal, conflicts = clash, approved_on = current_date,
    expires_on = current_date + st.protection_days, decided_by = auth.uid(), decided_at = now(),
    decision_note = nullif(left(btrim(coalesce(p_note, '')), 500), '')
  WHERE id = reg.id;
  RETURN json_build_object('deal_id', v_deal, 'expires_on', current_date + st.protection_days);
END;
$$;

CREATE FUNCTION market.reject_registration(p_tenant UUID, p_registration UUID, p_reason TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_reason TEXT := nullif(left(btrim(coalesce(p_reason, '')), 500), '');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_reason IS NULL THEN RAISE EXCEPTION 'Say why, so the partner knows. For example: already a customer.'; END IF;
  UPDATE market.registrations SET status = 'rejected', decided_by = auth.uid(), decided_at = now(), decision_note = v_reason
  WHERE id = p_registration AND tenant_id = p_tenant AND status = 'pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'This registration has already been decided'; END IF;
END;
$$;

CREATE FUNCTION market.calculate_commissions(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN market.calc_commissions(p_tenant);
END;
$$;

CREATE FUNCTION market.create_statement(p_tenant UUID, p_partner UUID, p_from DATE, p_to DATE)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
  v_total NUMERIC;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM market.partners WHERE id = p_partner AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Partner not found'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a start date on or before the end date'; END IF;
  PERFORM market.calc_commissions(p_tenant);
  SELECT sum(amount) INTO v_total FROM market.commissions
    WHERE partner_id = p_partner AND statement_id IS NULL AND earned_on BETWEEN p_from AND p_to;
  IF v_total IS NULL THEN RAISE EXCEPTION 'There is no commission for this partner between these dates that isn''t on a statement already'; END IF;
  INSERT INTO market.statements (tenant_id, partner_id, number, period_start, period_end, currency, total, created_by)
  VALUES (p_tenant, p_partner, market.next_number(p_tenant, 'statements', 'PS-'), p_from, p_to, accounting.base_currency(p_tenant), v_total, auth.uid())
  RETURNING id INTO v_id;
  UPDATE market.commissions SET statement_id = v_id
    WHERE partner_id = p_partner AND statement_id IS NULL AND earned_on BETWEEN p_from AND p_to;
  RETURN v_id;
END;
$$;

-- A draft bill in Accounting for the statement. It is approved and paid there, like any bill.
CREATE FUNCTION market.bill_statement(p_tenant UUID, p_statement UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s market.statements;
  p market.partners;
  st market.settings := market.settings_for(p_tenant);
  v_bill UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO s FROM market.statements WHERE id = p_statement AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF s.status <> 'open' THEN RAISE EXCEPTION 'Only an open statement can be billed'; END IF;
  IF s.total <= 0 THEN RAISE EXCEPTION 'There is nothing to pay on this statement'; END IF;
  PERFORM market.require_expense_account(p_tenant, st.commission_account_id, 'partner commissions');
  SELECT * INTO p FROM market.partners WHERE id = s.partner_id;
  IF p.vendor_id IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = p.vendor_id) THEN
    p.vendor_id := market.vendor_for(p_tenant, p.name, p.email, p.phone);
    UPDATE market.partners SET vendor_id = p.vendor_id WHERE id = p.id;
  END IF;
  INSERT INTO accounting.bills (tenant_id, vendor_id, vendor_ref, bill_date, due_date, currency, exchange_rate, line_items, amount, notes)
  VALUES (p_tenant, p.vendor_id, s.number, current_date, current_date + 30, s.currency, 1,
    jsonb_build_array(jsonb_build_object('description',
      'Partner commission ' || s.number || ', ' || to_char(s.period_start, 'FMDD Mon YYYY') || ' to ' || to_char(s.period_end, 'FMDD Mon YYYY'),
      'account_id', st.commission_account_id, 'amount', s.total)),
    s.total, 'Commission statement ' || s.number || ' for ' || p.name)
  RETURNING id INTO v_bill;
  UPDATE market.statements SET status = 'billed', bill_id = v_bill, billed_by = auth.uid(), billed_at = now() WHERE id = s.id;
  RETURN v_bill;
END;
$$;

-- Voiding puts its commission back to be put on another statement. A draft bill is voided with it.
CREATE FUNCTION market.void_statement(p_tenant UUID, p_statement UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s market.statements;
  b_status TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO s FROM market.statements WHERE id = p_statement AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF s.status = 'void' THEN RAISE EXCEPTION 'This statement is already void'; END IF;
  IF s.bill_id IS NOT NULL THEN
    SELECT status INTO b_status FROM accounting.bills WHERE id = s.bill_id;
    IF b_status = 'draft' THEN
      UPDATE accounting.bills SET status = 'void' WHERE id = s.bill_id;
    ELSIF b_status IS NOT NULL AND b_status <> 'void' THEN
      RAISE EXCEPTION 'Its bill is already approved in Accounting. Void the bill there first.';
    END IF;
  END IF;
  UPDATE market.commissions SET statement_id = NULL WHERE statement_id = s.id;
  UPDATE market.statements SET status = 'void' WHERE id = s.id;
END;
$$;

-- Seller marketplace -----------------------------------------------------------------------------

-- Payout notes are for people. Long runs of digits look like account or card numbers.
CREATE FUNCTION market.check_payout_note(p_note TEXT)
RETURNS TEXT
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  v TEXT := nullif(left(btrim(coalesce(p_note, '')), 200), '');
BEGIN
  IF v IS NOT NULL AND (regexp_replace(v, '[\s-]', '', 'g') ~ '\d{7,}' OR v ~* '\m[A-Z]{2}\d{2}[A-Z0-9]{10,}') THEN
    RAISE EXCEPTION 'Don''t store full bank or card numbers here. Keep a short note, for example: Barclays account ending 4821.';
  END IF;
  RETURN v;
END;
$$;

CREATE FUNCTION market.seller_data(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  st market.settings := market.settings_for(p_tenant);
  result JSON;
BEGIN
  PERFORM market.require_reader(p_tenant);
  SELECT json_build_object(
    'currency', accounting.base_currency(p_tenant),
    'default_fee_pct', st.default_fee_pct,
    'payout_account_id', st.payout_account_id,
    'sellers', coalesce((SELECT json_agg(x ORDER BY x.status = 'removed', x.name) FROM (
      SELECT sl.id, sl.name, sl.contact_name, sl.email, sl.phone, sl.status, sl.details_done, sl.agreement_signed, sl.payout_ready,
        sl.fee_pct, sl.payout_method, sl.payout_note, sl.notes, sl.activated_at, sl.created_at,
        (SELECT count(*) FROM market.listings l WHERE l.seller_id = sl.id AND l.status = 'live') AS live_listings,
        (SELECT count(*) FROM market.listings l WHERE l.seller_id = sl.id) AS listings,
        (SELECT coalesce(sum(ol.amount), 0) FROM market.order_lines ol JOIN market.orders o ON o.id = ol.order_id
          WHERE ol.seller_id = sl.id AND o.status = 'paid') AS gmv,
        (SELECT coalesce(sum(ol.fee), 0) FROM market.order_lines ol JOIN market.orders o ON o.id = ol.order_id
          WHERE ol.seller_id = sl.id AND o.status = 'paid') AS fees,
        (SELECT coalesce(sum(ol.seller_net), 0) FROM market.order_lines ol JOIN market.orders o ON o.id = ol.order_id
          WHERE ol.seller_id = sl.id AND o.status = 'paid' AND ol.payout_id IS NULL) AS balance,
        (SELECT coalesce(sum(po.net), 0) FROM market.payouts po WHERE po.seller_id = sl.id AND po.status = 'billed') AS paid_out
      FROM market.sellers sl WHERE sl.tenant_id = p_tenant) x), '[]'::json),
    'listings', coalesce((SELECT json_agg(json_build_object('id', l.id, 'seller_id', l.seller_id, 'seller', sl.name, 'title', l.title, 'sku', l.sku,
        'price', l.price, 'stock', l.stock, 'status', l.status, 'seller_status', sl.status) ORDER BY sl.name, l.title)
      FROM market.listings l JOIN market.sellers sl ON sl.id = l.seller_id WHERE l.tenant_id = p_tenant), '[]'::json),
    'orders', coalesce((SELECT json_agg(x ORDER BY x.order_date DESC, x.number DESC) FROM (
      SELECT o.id, o.number, o.buyer_name, o.buyer_email, o.order_date, o.status, o.total, o.currency, o.note, o.refunded_at,
        (SELECT coalesce(sum(fee), 0) FROM market.order_lines WHERE order_id = o.id) AS fees,
        (SELECT bool_or(payout_id IS NOT NULL) FROM market.order_lines WHERE order_id = o.id) AS paid_out,
        (SELECT json_agg(json_build_object('seller_id', g.seller_id, 'seller', g.seller, 'amount', g.amount, 'fee', g.fee, 'net', g.net,
            'lines', g.lines, 'paid_out', g.paid_out) ORDER BY g.seller)
          FROM (SELECT ol.seller_id, sl.name AS seller, sum(ol.amount) AS amount, sum(ol.fee) AS fee, sum(ol.seller_net) AS net,
              bool_and(ol.payout_id IS NOT NULL) AS paid_out,
              json_agg(json_build_object('description', ol.description, 'quantity', ol.quantity, 'unit_price', ol.unit_price, 'amount', ol.amount)) AS lines
            FROM market.order_lines ol JOIN market.sellers sl ON sl.id = ol.seller_id WHERE ol.order_id = o.id GROUP BY ol.seller_id, sl.name) g) AS split
      FROM market.orders o WHERE o.tenant_id = p_tenant ORDER BY o.order_date DESC LIMIT 500) x), '[]'::json),
    'payouts', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT po.id, po.number, po.seller_id, sl.name AS seller, po.run_date, po.period_end, po.gross, po.fees, po.net, po.currency, po.status,
        po.bill_id, b.bill_number, b.status AS bill_status, po.created_at
      FROM market.payouts po JOIN market.sellers sl ON sl.id = po.seller_id LEFT JOIN accounting.bills b ON b.id = po.bill_id
      WHERE po.tenant_id = p_tenant ORDER BY po.created_at DESC LIMIT 300) x), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION market.save_seller(p_tenant UUID, p_seller UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
  v_name TEXT := left(btrim(coalesce(p_data->>'name', '')), 160);
  v_email TEXT := nullif(lower(btrim(coalesce(p_data->>'email', ''))), '');
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'onboarding');
  v_fee NUMERIC := coalesce(nullif(p_data->>'fee_pct', '')::numeric, (market.settings_for(p_tenant)).default_fee_pct);
  v_method TEXT := nullif(p_data->>'payout_method', '');
  v_note TEXT := market.check_payout_note(p_data->>'payout_note');
  v_details BOOLEAN := coalesce((p_data->>'details_done')::boolean, false);
  v_agreement BOOLEAN := coalesce((p_data->>'agreement_signed')::boolean, false);
  v_payout BOOLEAN := coalesce((p_data->>'payout_ready')::boolean, false);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_name = '' THEN RAISE EXCEPTION 'Enter the seller''s name'; END IF;
  IF v_email IS NOT NULL AND v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  IF v_status NOT IN ('onboarding', 'active', 'paused', 'removed') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  IF v_fee NOT BETWEEN 0 AND 100 THEN RAISE EXCEPTION 'The marketplace fee must be between 0 and 100%%'; END IF;
  IF v_method IS NOT NULL AND v_method NOT IN ('bank_transfer', 'paypal', 'cheque', 'other') THEN RAISE EXCEPTION 'Choose how the seller is paid'; END IF;
  IF v_status = 'active' AND NOT (v_details AND v_agreement AND v_payout AND v_method IS NOT NULL) THEN
    RAISE EXCEPTION 'Finish onboarding first: details checked, agreement signed and payout details on file';
  END IF;

  IF p_seller IS NULL THEN
    INSERT INTO market.sellers (tenant_id, name, contact_name, email, phone, status, details_done, agreement_signed, payout_ready, fee_pct,
      payout_method, payout_note, notes, activated_at, created_by)
    VALUES (p_tenant, v_name, nullif(left(btrim(coalesce(p_data->>'contact_name', '')), 160), ''), v_email,
      nullif(left(btrim(coalesce(p_data->>'phone', '')), 40), ''), v_status, v_details, v_agreement, v_payout, v_fee, v_method, v_note,
      nullif(left(btrim(coalesce(p_data->>'notes', '')), 2000), ''), CASE WHEN v_status = 'active' THEN now() END, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE market.sellers SET name = v_name, contact_name = nullif(left(btrim(coalesce(p_data->>'contact_name', '')), 160), ''), email = v_email,
      phone = nullif(left(btrim(coalesce(p_data->>'phone', '')), 40), ''), status = v_status, details_done = v_details,
      agreement_signed = v_agreement, payout_ready = v_payout, fee_pct = v_fee, payout_method = v_method, payout_note = v_note,
      notes = nullif(left(btrim(coalesce(p_data->>'notes', '')), 2000), ''),
      activated_at = CASE WHEN v_status = 'active' THEN coalesce(activated_at, now()) ELSE activated_at END, updated_at = now()
    WHERE id = p_seller AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION market.save_listing(p_tenant UUID, p_listing UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
  v_seller UUID := nullif(p_data->>'seller_id', '')::uuid;
  v_title TEXT := left(btrim(coalesce(p_data->>'title', '')), 200);
  v_price NUMERIC := nullif(p_data->>'price', '')::numeric;
  v_stock INT := nullif(p_data->>'stock', '')::int;
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'draft');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_seller IS NULL OR NOT EXISTS (SELECT 1 FROM market.sellers WHERE id = v_seller AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a seller'; END IF;
  IF v_title = '' THEN RAISE EXCEPTION 'Give the listing a title'; END IF;
  IF v_price IS NULL OR v_price < 0 THEN RAISE EXCEPTION 'Enter a price of zero or more'; END IF;
  IF v_stock IS NOT NULL AND v_stock < 0 THEN RAISE EXCEPTION 'Stock can''t be below zero'; END IF;
  IF v_status NOT IN ('draft', 'live', 'paused') THEN RAISE EXCEPTION 'Choose draft, live or paused'; END IF;
  IF v_status = 'live' AND (SELECT status FROM market.sellers WHERE id = v_seller) <> 'active' THEN
    RAISE EXCEPTION 'Only an active seller''s listings can go live. Finish their onboarding first.';
  END IF;
  IF p_listing IS NULL THEN
    INSERT INTO market.listings (tenant_id, seller_id, title, sku, price, stock, status)
    VALUES (p_tenant, v_seller, v_title, nullif(left(btrim(coalesce(p_data->>'sku', '')), 60), ''), round(v_price, 2), v_stock, v_status)
    RETURNING id INTO v_id;
  ELSE
    UPDATE market.listings SET seller_id = v_seller, title = v_title, sku = nullif(left(btrim(coalesce(p_data->>'sku', '')), 60), ''),
      price = round(v_price, 2), stock = v_stock, status = v_status, updated_at = now()
    WHERE id = p_listing AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- An order paid by a buyer. p_data.lines: [{listing_id, quantity, unit_price (optional, defaults to the listing price)}]
CREATE FUNCTION market.record_order(p_tenant UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
  v_buyer TEXT := left(btrim(coalesce(p_data->>'buyer_name', '')), 160);
  v_email TEXT := nullif(lower(btrim(coalesce(p_data->>'buyer_email', ''))), '');
  v_date DATE := coalesce(nullif(p_data->>'order_date', '')::date, current_date);
  l JSONB;
  li RECORD;
  v_qty INT;
  v_price NUMERIC;
  v_amount NUMERIC;
  v_fee NUMERIC;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_buyer = '' THEN RAISE EXCEPTION 'Enter the buyer''s name'; END IF;
  IF v_email IS NOT NULL AND v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  IF v_date > current_date + 1 THEN RAISE EXCEPTION 'The order date can''t be in the future'; END IF;
  IF jsonb_typeof(p_data->'lines') <> 'array' OR jsonb_array_length(p_data->'lines') = 0 THEN RAISE EXCEPTION 'Add at least one listing'; END IF;
  IF jsonb_array_length(p_data->'lines') > 100 THEN RAISE EXCEPTION 'An order can have up to 100 lines'; END IF;

  INSERT INTO market.orders (tenant_id, number, buyer_name, buyer_email, order_date, currency, note, created_by)
  VALUES (p_tenant, market.next_number(p_tenant, 'orders', 'MO-'), v_buyer, v_email, v_date, accounting.base_currency(p_tenant),
    nullif(left(btrim(coalesce(p_data->>'note', '')), 500), ''), auth.uid())
  RETURNING id INTO v_id;

  FOR l IN SELECT * FROM jsonb_array_elements(p_data->'lines') LOOP
    SELECT ls.id, ls.title, ls.price, ls.stock, ls.status, ls.seller_id, sl.fee_pct, sl.status AS seller_status, sl.name AS seller
      INTO li FROM market.listings ls JOIN market.sellers sl ON sl.id = ls.seller_id
      WHERE ls.id = nullif(l->>'listing_id', '')::uuid AND ls.tenant_id = p_tenant FOR UPDATE OF ls;
    IF NOT FOUND THEN RAISE EXCEPTION 'Choose a listing on every line'; END IF;
    IF li.status <> 'live' OR li.seller_status <> 'active' THEN RAISE EXCEPTION '% isn''t live, so it can''t be sold', li.title; END IF;
    v_qty := coalesce(nullif(l->>'quantity', '')::int, 1);
    IF v_qty < 1 OR v_qty > 100000 THEN RAISE EXCEPTION 'Enter a quantity of 1 or more'; END IF;
    IF li.stock IS NOT NULL AND li.stock < v_qty THEN RAISE EXCEPTION 'Only % of % left in stock', li.stock, li.title; END IF;
    v_price := round(coalesce(nullif(l->>'unit_price', '')::numeric, li.price), 2);
    IF v_price < 0 THEN RAISE EXCEPTION 'Prices can''t be below zero'; END IF;
    v_amount := round(v_qty * v_price, 2);
    v_fee := round(v_amount * li.fee_pct / 100, 2);
    INSERT INTO market.order_lines (tenant_id, order_id, seller_id, listing_id, description, quantity, unit_price, amount, fee_pct, fee, seller_net)
    VALUES (p_tenant, v_id, li.seller_id, li.id, li.title, v_qty, v_price, v_amount, li.fee_pct, v_fee, v_amount - v_fee);
    IF li.stock IS NOT NULL THEN UPDATE market.listings SET stock = stock - v_qty WHERE id = li.id; END IF;
  END LOOP;

  UPDATE market.orders SET total = (SELECT sum(amount) FROM market.order_lines WHERE order_id = v_id) WHERE id = v_id;
  RETURN v_id;
END;
$$;

CREATE FUNCTION market.refund_order(p_tenant UUID, p_order UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM market.orders WHERE id = p_order AND tenant_id = p_tenant AND status = 'paid') THEN
    RAISE EXCEPTION 'Only a paid order can be refunded';
  END IF;
  IF EXISTS (SELECT 1 FROM market.order_lines WHERE order_id = p_order AND payout_id IS NOT NULL) THEN
    RAISE EXCEPTION 'Part of this order is already on a seller payout. Void that payout first, or settle the refund with the seller.';
  END IF;
  UPDATE market.orders SET status = 'refunded', refunded_at = now() WHERE id = p_order;
  -- Stock goes back on the shelf
  UPDATE market.listings l SET stock = l.stock + x.qty
  FROM (SELECT listing_id, sum(quantity) AS qty FROM market.order_lines WHERE order_id = p_order GROUP BY listing_id) x
  WHERE l.id = x.listing_id AND l.stock IS NOT NULL;
END;
$$;

-- One payout per seller for everything paid and not paid out up to p_until, each with a draft bill
CREATE FUNCTION market.run_payouts(p_tenant UUID, p_until DATE)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  st market.settings := market.settings_for(p_tenant);
  v_until DATE := coalesce(p_until, current_date);
  home TEXT := accounting.base_currency(p_tenant);
  r RECORD;
  v_vendor UUID;
  v_payout UUID;
  v_number TEXT;
  v_bill UUID;
  made INT := 0;
  total NUMERIC := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM market.require_expense_account(p_tenant, st.payout_account_id, 'seller payouts');
  FOR r IN
    SELECT sl.id, sl.name, sl.email, sl.phone, sl.vendor_id, sl.payout_note, sum(ol.amount) AS gross, sum(ol.fee) AS fees, sum(ol.seller_net) AS net
    FROM market.order_lines ol
    JOIN market.orders o ON o.id = ol.order_id AND o.status = 'paid' AND o.order_date <= v_until
    JOIN market.sellers sl ON sl.id = ol.seller_id
    WHERE ol.tenant_id = p_tenant AND ol.payout_id IS NULL
    GROUP BY sl.id
    HAVING sum(ol.seller_net) > 0
    ORDER BY sl.name
  LOOP
    v_vendor := r.vendor_id;
    IF v_vendor IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = v_vendor) THEN
      v_vendor := market.vendor_for(p_tenant, r.name, r.email, r.phone);
      UPDATE market.sellers SET vendor_id = v_vendor WHERE id = r.id;
    END IF;
    v_number := market.next_number(p_tenant, 'payouts', 'SP-');
    INSERT INTO accounting.bills (tenant_id, vendor_id, vendor_ref, bill_date, due_date, currency, exchange_rate, line_items, amount, notes)
    VALUES (p_tenant, v_vendor, v_number, current_date, current_date + 7, home, 1,
      jsonb_build_array(jsonb_build_object('description',
        'Marketplace payout ' || v_number || ': sales ' || to_char(r.gross, 'FM999,999,990.00') || ' less fees ' || to_char(r.fees, 'FM999,999,990.00'),
        'account_id', st.payout_account_id, 'amount', r.net)),
      r.net, 'Seller payout ' || v_number || coalesce('. Pay to: ' || r.payout_note, ''))
    RETURNING id INTO v_bill;
    INSERT INTO market.payouts (tenant_id, seller_id, number, period_end, gross, fees, net, currency, bill_id, created_by)
    VALUES (p_tenant, r.id, v_number, v_until, r.gross, r.fees, r.net, home, v_bill, auth.uid())
    RETURNING id INTO v_payout;
    UPDATE market.order_lines ol SET payout_id = v_payout
    FROM market.orders o
    WHERE o.id = ol.order_id AND o.status = 'paid' AND o.order_date <= v_until AND ol.seller_id = r.id AND ol.payout_id IS NULL;
    made := made + 1;
    total := total + r.net;
  END LOOP;
  RETURN json_build_object('payouts', made, 'total', total);
END;
$$;

CREATE FUNCTION market.void_payout(p_tenant UUID, p_payout UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  po market.payouts;
  b_status TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO po FROM market.payouts WHERE id = p_payout AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF po.status = 'void' THEN RAISE EXCEPTION 'This payout is already void'; END IF;
  SELECT status INTO b_status FROM accounting.bills WHERE id = po.bill_id;
  IF b_status = 'draft' THEN
    UPDATE accounting.bills SET status = 'void' WHERE id = po.bill_id;
  ELSIF b_status IS NOT NULL AND b_status <> 'void' THEN
    RAISE EXCEPTION 'Its bill is already approved in Accounting. Void the bill there first.';
  END IF;
  UPDATE market.order_lines SET payout_id = NULL WHERE payout_id = po.id;
  UPDATE market.payouts SET status = 'void' WHERE id = po.id;
END;
$$;

-- App marketplace --------------------------------------------------------------------------------

CREATE FUNCTION market.app_catalogue(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM market.require_reader(p_tenant);
  RETURN coalesce((SELECT json_agg(json_build_object('key', a.key, 'name', a.name, 'category', a.category, 'summary', a.summary,
      'details', a.details, 'status', a.status, 'setup_path', a.setup_path, 'setup_label', a.setup_label, 'needs', a.needs,
      'state', i.status, 'note', i.note, 'installed_at', i.installed_at, 'installed_by', discuss.display_name(p_tenant, i.installed_by),
      'removed_at', i.removed_at, 'removed_by', discuss.display_name(p_tenant, i.removed_by),
      'requested_at', i.requested_at, 'requested_by', discuss.display_name(p_tenant, i.requested_by)) ORDER BY a.position)
    FROM market.apps a LEFT JOIN market.installs i ON i.app_key = a.key AND i.tenant_id = p_tenant), '[]'::json);
END;
$$;

CREATE FUNCTION market.install_app(p_tenant UUID, p_key TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  app market.apps;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO app FROM market.apps WHERE key = p_key;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF app.status = 'coming_soon' THEN RAISE EXCEPTION '% isn''t ready yet. Ask for it and we''ll tell you when it is.', app.name; END IF;
  INSERT INTO market.installs (tenant_id, app_key, status, installed_by, installed_at)
  VALUES (p_tenant, p_key, 'installed', auth.uid(), now())
  ON CONFLICT (tenant_id, app_key) DO UPDATE SET status = 'installed', installed_by = auth.uid(), installed_at = now()
    WHERE market.installs.status <> 'installed';
END;
$$;

CREATE FUNCTION market.uninstall_app(p_tenant UUID, p_key TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE market.installs SET status = 'removed', removed_by = auth.uid(), removed_at = now()
  WHERE tenant_id = p_tenant AND app_key = p_key AND status = 'installed';
  IF NOT FOUND THEN RAISE EXCEPTION 'This app isn''t switched on'; END IF;
END;
$$;

CREATE FUNCTION market.request_app(p_tenant UUID, p_key TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM market.apps WHERE key = p_key AND status = 'coming_soon') THEN
    RAISE EXCEPTION 'This app is already available. Switch it on instead.';
  END IF;
  INSERT INTO market.installs (tenant_id, app_key, status, requested_by, requested_at)
  VALUES (p_tenant, p_key, 'requested', auth.uid(), now())
  ON CONFLICT (tenant_id, app_key) DO NOTHING;
END;
$$;

CREATE FUNCTION market.save_app_note(p_tenant UUID, p_key TEXT, p_note TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE market.installs SET note = nullif(left(btrim(coalesce(p_note, '')), 1000), '')
  WHERE tenant_id = p_tenant AND app_key = p_key;
  IF NOT FOUND THEN RAISE EXCEPTION 'Switch the app on first'; END IF;
END;
$$;

-- Overview ---------------------------------------------------------------------------------------

CREATE FUNCTION market.overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM market.require_reader(p_tenant);
  SELECT json_build_object(
    'currency', accounting.base_currency(p_tenant),
    'partners', (SELECT count(*) FROM market.partners WHERE tenant_id = p_tenant AND status = 'active'),
    'partner_revenue', (SELECT coalesce(sum(base_amount), 0) FROM market.commissions WHERE tenant_id = p_tenant AND earned_on > current_date - 365),
    'partner_revenue_90', (SELECT coalesce(sum(base_amount), 0) FROM market.commissions WHERE tenant_id = p_tenant AND earned_on > current_date - 90),
    'pending', (SELECT count(*) FROM market.registrations WHERE tenant_id = p_tenant AND status = 'pending'),
    'pending_conflicts', (SELECT count(*) FROM market.registrations r WHERE r.tenant_id = p_tenant AND r.status = 'pending'
      AND jsonb_array_length(market.find_conflicts(p_tenant, r.id, r.partner_id, r.company_name, r.contact_email)) > 0),
    'protected', (SELECT count(*) FROM market.registrations WHERE tenant_id = p_tenant AND status = 'approved' AND expires_on >= current_date),
    'commission_unstated', (SELECT coalesce(sum(amount), 0) FROM market.commissions WHERE tenant_id = p_tenant AND statement_id IS NULL),
    'commission_due', (SELECT coalesce(sum(c.amount), 0) FROM market.commissions c LEFT JOIN market.statements s ON s.id = c.statement_id
      LEFT JOIN accounting.bills b ON b.id = s.bill_id
      WHERE c.tenant_id = p_tenant AND (c.statement_id IS NULL OR s.status = 'open' OR b.status IS DISTINCT FROM 'paid')),
    'open_statements', (SELECT count(*) FROM market.statements WHERE tenant_id = p_tenant AND status = 'open'),
    'sellers', (SELECT count(*) FROM market.sellers WHERE tenant_id = p_tenant AND status = 'active'),
    'sellers_onboarding', (SELECT count(*) FROM market.sellers WHERE tenant_id = p_tenant AND status = 'onboarding'),
    'gmv_30', (SELECT coalesce(sum(total), 0) FROM market.orders WHERE tenant_id = p_tenant AND status = 'paid' AND order_date > current_date - 30),
    'gmv', (SELECT coalesce(sum(total), 0) FROM market.orders WHERE tenant_id = p_tenant AND status = 'paid'),
    'fees_30', (SELECT coalesce(sum(ol.fee), 0) FROM market.order_lines ol JOIN market.orders o ON o.id = ol.order_id
      WHERE o.tenant_id = p_tenant AND o.status = 'paid' AND o.order_date > current_date - 30),
    'seller_balance', (SELECT coalesce(sum(ol.seller_net), 0) FROM market.order_lines ol JOIN market.orders o ON o.id = ol.order_id
      WHERE o.tenant_id = p_tenant AND o.status = 'paid' AND ol.payout_id IS NULL),
    'apps_on', (SELECT count(*) FROM market.installs WHERE tenant_id = p_tenant AND status = 'installed'),
    'apps_available', (SELECT count(*) FROM market.apps WHERE status <> 'coming_soon'),
    'top_partners', coalesce((SELECT json_agg(x ORDER BY x.revenue DESC) FROM (
      SELECT p.id, p.name, p.kind, sum(c.base_amount) AS revenue, sum(c.amount) AS commission
      FROM market.commissions c JOIN market.partners p ON p.id = c.partner_id
      WHERE c.tenant_id = p_tenant AND c.earned_on > current_date - 365 GROUP BY p.id ORDER BY sum(c.base_amount) DESC LIMIT 5) x), '[]'::json),
    'recent', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT r.id, r.title, r.company_name, r.status, r.value, r.created_at, p.name AS partner
      FROM market.registrations r JOIN market.partners p ON p.id = r.partner_id
      WHERE r.tenant_id = p_tenant ORDER BY r.created_at DESC LIMIT 6) x), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

-- Partner portal (public, by token) --------------------------------------------------------------

CREATE FUNCTION market.portal_partner(p_token TEXT)
RETURNS market.partners
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  p market.partners;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'This partner link is not available'; END IF;
  SELECT * INTO p FROM market.partners WHERE portal_token = p_token AND portal_enabled AND status <> 'ended';
  IF NOT FOUND THEN RAISE EXCEPTION 'This partner link is not available'; END IF;
  RETURN p;
END;
$$;

CREATE FUNCTION market.portal(p_token TEXT)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  p market.partners := market.portal_partner(p_token);
  st market.settings;
  result JSON;
BEGIN
  st := market.settings_for(p.tenant_id);
  SELECT json_build_object(
    'partner', json_build_object('name', p.name, 'kind', p.kind, 'status', p.status,
      'tier', (SELECT name FROM market.tiers WHERE id = p.tier_id),
      'commission_pct', coalesce(p.commission_pct, (SELECT commission_pct FROM market.tiers WHERE id = p.tier_id), 0),
      'commission_basis', p.commission_basis),
    'company', (SELECT name FROM public.tenants WHERE id = p.tenant_id),
    'currency', accounting.base_currency(p.tenant_id),
    'protection_days', st.protection_days,
    'can_register', p.status = 'active',
    -- Only the partner's own records, and nothing about the company's other deals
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
      SELECT c.earned_on, r.company_name, c.basis, c.base_amount, c.commission_pct, c.amount, s.number AS statement
      FROM market.commissions c JOIN market.registrations r ON r.id = c.registration_id
      LEFT JOIN market.statements s ON s.id = c.statement_id
      WHERE c.partner_id = p.id ORDER BY c.earned_on DESC LIMIT 100) x), '[]'::json),
    'statements', coalesce((SELECT json_agg(x ORDER BY x.period_end DESC) FROM (
      SELECT s.number, s.period_start, s.period_end, s.total, s.currency,
        CASE WHEN s.status = 'billed' AND b.status = 'paid' THEN 'paid'
             WHEN s.status = 'billed' THEN 'approved'
             ELSE s.status END AS status
      FROM market.statements s LEFT JOIN accounting.bills b ON b.id = s.bill_id
      WHERE s.partner_id = p.id AND s.status <> 'void' ORDER BY s.period_end DESC LIMIT 50) x), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION market.portal_register(p_token TEXT, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  p market.partners := market.portal_partner(p_token);
  reg market.registrations;
BEGIN
  IF p.status <> 'active' THEN RAISE EXCEPTION 'Registering deals is paused for your account. Please contact us.'; END IF;
  -- The link is public, so keep any one partner to a sensible number a day
  IF (SELECT count(*) FROM market.registrations WHERE partner_id = p.id AND created_at > now() - interval '1 day') >= 20 THEN
    RAISE EXCEPTION 'You have registered 20 deals today. Please try again tomorrow, or contact us.';
  END IF;
  reg := market.add_registration(p.tenant_id, p.id, p_data, 'portal', NULL);
  RETURN json_build_object('id', reg.id, 'status', 'pending');
END;
$$;

-- Grants -----------------------------------------------------------------------------------------

DO $$
DECLARE
  fn TEXT;
BEGIN
  -- Everything starts closed
  FOR fn IN SELECT p.oid::regprocedure::text FROM pg_proc p WHERE p.pronamespace = 'market'::regnamespace LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM public, anon, authenticated', fn);
  END LOOP;
END $$;

GRANT EXECUTE ON FUNCTION
  market.partner_data(UUID), market.registrations(UUID), market.commission_data(UUID), market.save_settings(UUID, JSONB),
  market.save_tier(UUID, UUID, JSONB), market.delete_tier(UUID, UUID), market.save_partner(UUID, UUID, JSONB),
  market.new_portal_link(UUID, UUID), market.save_product_rate(UUID, JSONB), market.delete_product_rate(UUID, UUID),
  market.register_deal(UUID, UUID, JSONB), market.approve_registration(UUID, UUID, UUID, BOOLEAN, TEXT),
  market.reject_registration(UUID, UUID, TEXT), market.calculate_commissions(UUID), market.create_statement(UUID, UUID, DATE, DATE),
  market.bill_statement(UUID, UUID), market.void_statement(UUID, UUID),
  market.seller_data(UUID), market.save_seller(UUID, UUID, JSONB), market.save_listing(UUID, UUID, JSONB),
  market.record_order(UUID, JSONB), market.refund_order(UUID, UUID), market.run_payouts(UUID, DATE), market.void_payout(UUID, UUID),
  market.app_catalogue(UUID), market.install_app(UUID, TEXT), market.uninstall_app(UUID, TEXT), market.request_app(UUID, TEXT),
  market.save_app_note(UUID, TEXT, TEXT), market.overview(UUID)
  TO authenticated;
GRANT EXECUTE ON FUNCTION market.portal(TEXT), market.portal_register(TEXT, JSONB) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
