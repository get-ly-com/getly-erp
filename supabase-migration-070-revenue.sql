-- Run after supabase-migration-063.
-- Revenue: quote to cash with price books and pricing rules, revenue recognition (ASC 606 / IFRS 15),
-- contract lifecycle, and travel requests. Everything lives in the revenue schema.
--
-- 1. Pricing (CPQ)
--    * Price books per currency, optionally for one customer group, with a list price and a floor price
--      per product. One default book per currency.
--    * Pricing rules: volume tiers (from a quantity), bundles (all products on the quote) and discounts
--      (for a customer group or everyone). Rules never stack: each line gets its best rule, and a rule
--      can never take a price below the floor.
--    * Discounts beyond the rules need approval above the company's thresholds (manager, then owner).
--      A trigger on crm.quotes stops a quote being sent while it needs approval or is below a floor.
--      An approval covers the exact lines approved; changing a line asks again.
--    * Every saved change to a quote's lines is kept as a numbered version (trigger on crm.quotes).
--    * Quote to order to invoice: accepting a quote here creates a sales order and a draft revenue
--      contract; invoicing the order drafts the invoice in Accounting.
-- 2. Revenue recognition
--    * Revenue contracts with several performance obligations. The transaction price is allocated by
--      relative standalone selling price (SSP): share = price x SSP of the obligation / total SSP,
--      rounded to cents, with the rounding left over going to the obligation with the largest SSP.
--    * Over time (ratable, evenly by month, earned at month end) or at a point in time (on delivery).
--    * Linking a posted invoice moves its net amount into Deferred Revenue (Dr 4000, Cr 2200), as
--      accounting.create_revenue_schedule does; recognising posts Dr 2200, Cr 4000 through
--      accounting.insert_entry with source 'revenue'. An invoice can't be in both this and an
--      Accounting revenue schedule.
--    * Contract modifications are prospective: what is not yet earned plus the price change is
--      reallocated over the remaining obligations (and any added) by their remaining SSP.
--    * A waterfall report: earned and deferred by month.
--    * Usage: subscriptions already bill recorded usage at the add-on price on the next invoice
--      (billing.usage, billing.run_due). Tiered usage prices are kept here and shown next to what
--      billing will charge; billing.run_due does not read them yet (see revenue.usage_unit_price).
-- 3. Contracts (CLM)
--    * Clause library, templates with variables, contracts linked to a customer, vendor or deal,
--      version history, approval in order, e-signature through Documents (docs.sign_requests),
--      key dates (expiry, notice deadline, renewal), auto-renew, obligations and a renewals calendar.
--    * Every morning (pg_cron) contracts that auto-renew are extended, the rest expire, and the owner
--      gets an in-app alert the set number of days before each key date. Nothing is emailed.
-- 4. Travel
--    * A policy per company (class of travel, hotel cap per city tier, per-diem rates by country,
--      advance booking), trip requests with estimates, policy checks with reasons, approval by the
--      traveller's manager or an owner or admin, a booking reference, and after the trip the HR
--      expense claims linked and compared with the estimate. Booking through a travel supplier is
--      out of scope: the app links out and keeps the reference.

-- =====================================================================================
-- Shared helpers
-- =====================================================================================

CREATE FUNCTION revenue.require_reader(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
END;
$$;

CREATE FUNCTION revenue.my_role(p_tenant UUID)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
$$;

-- Owners and admins, optionally owners only
CREATE FUNCTION revenue.manager_ids(p_tenant UUID, p_owners_only BOOLEAN)
RETURNS UUID[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(array_agg(user_id ORDER BY created_at), '{}') FROM public.tenant_members
  WHERE tenant_id = p_tenant AND (role = 'owner' OR (NOT p_owners_only AND role = 'admin'));
$$;

-- In-app alert (the bell). The dedupe key stops the same alert twice. Never emails.
CREATE FUNCTION revenue.notify(p_tenant UUID, p_users UUID[], p_title TEXT, p_body TEXT, p_link TEXT, p_dedupe TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT p_tenant, u, left(p_title, 200), left(p_body, 1000), p_link, p_dedupe
  FROM unnest(p_users) u
  WHERE u IS NOT NULL AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = u)
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
END;
$$;

CREATE FUNCTION revenue.money_text(p_amount NUMERIC, p_currency TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT coalesce(p_currency, '') || ' ' || to_char(coalesce(p_amount, 0), 'FM999,999,999,990.00');
$$;

-- Months from one first-of-month to another, both counted
CREATE FUNCTION revenue.months_between(p_from DATE, p_to DATE)
RETURNS INT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT ((extract(year FROM p_to) - extract(year FROM p_from)) * 12 + extract(month FROM p_to) - extract(month FROM p_from))::int + 1;
$$;

-- Splits an amount by weights, rounded to cents. The cent or two left over by rounding goes to the
-- largest weight, so the parts always add up to the amount exactly.
CREATE FUNCTION revenue.allocate_amount(p_amount NUMERIC, p_weights NUMERIC[])
RETURNS NUMERIC[] LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE
  total NUMERIC := 0;
  parts NUMERIC[] := '{}';
  biggest INT := 1;
  i INT;
BEGIN
  FOR i IN 1..coalesce(array_length(p_weights, 1), 0) LOOP
    total := total + p_weights[i];
    IF p_weights[i] > p_weights[biggest] THEN biggest := i; END IF;
  END LOOP;
  IF total <= 0 THEN
    RAISE EXCEPTION 'Every obligation needs a standalone selling price above zero';
  END IF;
  FOR i IN 1..array_length(p_weights, 1) LOOP
    parts := parts || round(p_amount * p_weights[i] / total, 2);
  END LOOP;
  parts[biggest] := parts[biggest] + (p_amount - (SELECT sum(x) FROM unnest(parts) x));
  RETURN parts;
END;
$$;

-- =====================================================================================
-- 1. Pricing (CPQ)
-- =====================================================================================

CREATE TABLE revenue.customer_groups (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

CREATE TABLE revenue.customer_group_members (
  customer_id UUID PRIMARY KEY REFERENCES accounting.customers(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  group_id UUID NOT NULL REFERENCES revenue.customer_groups(id) ON DELETE CASCADE
);

CREATE TABLE revenue.price_books (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  group_id UUID REFERENCES revenue.customer_groups(id) ON DELETE SET NULL,
  is_default BOOLEAN NOT NULL DEFAULT false,
  is_active BOOLEAN NOT NULL DEFAULT true,
  valid_from DATE,
  valid_to DATE,
  notes TEXT CHECK (length(notes) <= 1000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name),
  CHECK (valid_to IS NULL OR valid_from IS NULL OR valid_to >= valid_from)
);
CREATE UNIQUE INDEX uq_revenue_default_book ON revenue.price_books (tenant_id, currency) WHERE is_default;

CREATE TABLE revenue.price_book_entries (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  price_book_id UUID NOT NULL REFERENCES revenue.price_books(id) ON DELETE CASCADE,
  item_id UUID REFERENCES inventory.items(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  unit_price NUMERIC(14,2) NOT NULL CHECK (unit_price >= 0),
  floor_price NUMERIC(14,2) CHECK (floor_price >= 0),
  UNIQUE (price_book_id, name),
  CHECK (floor_price IS NULL OR floor_price <= unit_price)
);
CREATE UNIQUE INDEX uq_revenue_book_item ON revenue.price_book_entries (price_book_id, item_id) WHERE item_id IS NOT NULL;

CREATE TABLE revenue.pricing_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  kind TEXT NOT NULL CHECK (kind IN ('volume', 'bundle', 'discount')),
  price_book_id UUID REFERENCES revenue.price_books(id) ON DELETE CASCADE,
  entry_id UUID REFERENCES revenue.price_book_entries(id) ON DELETE CASCADE,
  min_quantity NUMERIC(14,2) CHECK (min_quantity > 0),
  bundle_entries UUID[] NOT NULL DEFAULT '{}',
  group_id UUID REFERENCES revenue.customer_groups(id) ON DELETE CASCADE,
  discount_percent NUMERIC(5,2) NOT NULL CHECK (discount_percent > 0 AND discount_percent <= 100),
  priority INT NOT NULL DEFAULT 100,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (kind <> 'volume' OR (entry_id IS NOT NULL AND min_quantity IS NOT NULL)),
  CHECK (kind <> 'bundle' OR cardinality(bundle_entries) >= 2)
);
CREATE INDEX idx_revenue_rules_tenant ON revenue.pricing_rules (tenant_id) WHERE is_active;

CREATE TABLE revenue.pricing_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  approvals_on BOOLEAN NOT NULL DEFAULT true,
  manager_percent NUMERIC(5,2) NOT NULL DEFAULT 10 CHECK (manager_percent BETWEEN 0 AND 100),
  owner_percent NUMERIC(5,2) NOT NULL DEFAULT 25 CHECK (owner_percent BETWEEN 0 AND 100),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (owner_percent >= manager_percent)
);

CREATE TABLE revenue.quote_pricing (
  quote_id UUID PRIMARY KEY REFERENCES crm.quotes(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  price_book_id UUID REFERENCES revenue.price_books(id) ON DELETE SET NULL,
  approval TEXT NOT NULL DEFAULT 'not_needed' CHECK (approval IN ('not_needed', 'pending', 'approved', 'rejected')),
  needs TEXT CHECK (needs IN ('manager', 'owner')),
  max_extra_discount NUMERIC(6,2) NOT NULL DEFAULT 0,
  lines_hash TEXT,
  request_note TEXT CHECK (length(request_note) <= 1000),
  requested_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  requested_at TIMESTAMPTZ,
  decided_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  decided_at TIMESTAMPTZ,
  decision_note TEXT CHECK (length(decision_note) <= 1000),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE revenue.quote_versions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  quote_id UUID NOT NULL REFERENCES crm.quotes(id) ON DELETE CASCADE,
  version INT NOT NULL,
  line_items JSONB NOT NULL,
  subtotal NUMERIC(14,2) NOT NULL,
  tax_amount NUMERIC(14,2) NOT NULL,
  total NUMERIC(14,2) NOT NULL,
  valid_until DATE,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (quote_id, version)
);

CREATE TABLE revenue.orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  quote_id UUID UNIQUE REFERENCES crm.quotes(id) ON DELETE SET NULL,
  customer_id UUID NOT NULL REFERENCES accounting.customers(id),
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'invoiced', 'cancelled')),
  order_date DATE NOT NULL DEFAULT current_date,
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  line_items JSONB NOT NULL,
  subtotal NUMERIC(14,2) NOT NULL,
  tax_amount NUMERIC(14,2) NOT NULL,
  total NUMERIC(14,2) NOT NULL,
  due_days INT NOT NULL DEFAULT 30,
  invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);

-- The customer behind a quote's company or contact, if there is one yet
CREATE FUNCTION revenue.quote_customer(p_quote crm.quotes)
RETURNS UUID LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(
    (SELECT customer_id FROM crm.companies WHERE id = p_quote.company_id),
    (SELECT customer_id FROM crm.contacts WHERE id = p_quote.contact_id));
$$;

-- The book a customer gets: their group's book, else the default book for the currency
CREATE FUNCTION revenue.pick_book(p_tenant UUID, p_customer UUID, p_currency TEXT)
RETURNS UUID LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT b.id FROM revenue.price_books b
  WHERE b.tenant_id = p_tenant AND b.is_active AND b.currency = p_currency
    AND (b.valid_from IS NULL OR b.valid_from <= current_date) AND (b.valid_to IS NULL OR b.valid_to >= current_date)
    AND (b.is_default OR (b.group_id IS NOT NULL AND b.group_id = (SELECT group_id FROM revenue.customer_group_members WHERE customer_id = p_customer)))
  ORDER BY (b.group_id IS NOT NULL) DESC, b.is_default DESC, b.name
  LIMIT 1;
$$;

-- The pricing engine. For each line: the book entry it matches (by stock item, else by name),
-- the list and floor price, and the best rule that applies. Rules never stack and never go
-- below the floor.
CREATE FUNCTION revenue.price_engine(p_tenant UUID, p_book UUID, p_customer UUID, p_lines JSONB)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  grp UUID := (SELECT group_id FROM revenue.customer_group_members WHERE customer_id = p_customer AND tenant_id = p_tenant);
  matched JSONB := '[]';
  priced JSONB := '[]';
  present UUID[] := '{}';
  l JSONB;
  ent revenue.price_book_entries;
  best NUMERIC;
  best_name TEXT;
  held BOOLEAN;
  list NUMERIC;
  fl NUMERIC;
BEGIN
  FOR l IN SELECT value FROM jsonb_array_elements(coalesce(p_lines, '[]')) LOOP
    ent := NULL;
    IF p_book IS NOT NULL THEN
      SELECT e.* INTO ent FROM revenue.price_book_entries e
      WHERE e.price_book_id = p_book
        AND (e.item_id = nullif(l->>'item_id', '')::uuid OR lower(e.name) = lower(btrim(coalesce(l->>'description', ''))))
      ORDER BY (e.item_id IS NOT DISTINCT FROM nullif(l->>'item_id', '')::uuid) DESC
      LIMIT 1;
    END IF;
    IF ent.id IS NOT NULL THEN present := present || ent.id; END IF;
    matched := matched || jsonb_build_array(l || jsonb_build_object(
      'entry_id', ent.id, 'list_price', ent.unit_price, 'floor_price', ent.floor_price));
  END LOOP;

  FOR l IN SELECT value FROM jsonb_array_elements(matched) LOOP
    best := 0; best_name := NULL; held := false;
    SELECT pr.discount_percent, pr.name INTO best, best_name FROM revenue.pricing_rules pr
    WHERE pr.tenant_id = p_tenant AND pr.is_active
      AND (pr.price_book_id IS NULL OR pr.price_book_id = p_book)
      AND (
        (pr.kind = 'volume' AND pr.entry_id = nullif(l->>'entry_id', '')::uuid
          AND coalesce(nullif(l->>'quantity', '')::numeric, 0) >= pr.min_quantity)
        OR (pr.kind = 'bundle' AND nullif(l->>'entry_id', '')::uuid = ANY (pr.bundle_entries) AND pr.bundle_entries <@ present)
        OR (pr.kind = 'discount' AND (pr.entry_id IS NULL OR pr.entry_id = nullif(l->>'entry_id', '')::uuid)
          AND (pr.group_id IS NULL OR pr.group_id = grp))
      )
    ORDER BY pr.discount_percent DESC, pr.priority, pr.name
    LIMIT 1;
    best := coalesce(best, 0);
    list := nullif(l->>'list_price', '')::numeric;
    fl := nullif(l->>'floor_price', '')::numeric;
    IF list > 0 AND fl IS NOT NULL AND list * (100 - best) / 100 < fl THEN
      best := trunc((1 - fl / list) * 100, 2);
      held := true;
    END IF;
    priced := priced || jsonb_build_array(l || jsonb_build_object('rule_discount', best, 'rule', best_name, 'floor_held', held));
  END LOOP;
  RETURN priced;
END;
$$;

-- How a quote stands against its book and rules: each line's list price, rule discount, the
-- discount beyond the rules, floor breaches, and which approval it needs
CREATE FUNCTION revenue.quote_check(p_quote crm.quotes)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  qp revenue.quote_pricing;
  st revenue.pricing_settings;
  customer UUID := revenue.quote_customer(p_quote);
  base TEXT := accounting.base_currency(p_quote.tenant_id);
  book UUID;
  priced JSONB;
  l JSONB;
  v_out JSONB := '[]';
  qty NUMERIC; net NUMERIC; list NUMERIC; eff NUMERIC; extra NUMERIC; rule NUMERIC; fl NUMERIC;
  max_extra NUMERIC := 0;
  breaches INT := 0;
  needs TEXT;
BEGIN
  SELECT * INTO qp FROM revenue.quote_pricing WHERE quote_id = p_quote.id;
  SELECT * INTO st FROM revenue.pricing_settings WHERE tenant_id = p_quote.tenant_id;
  book := coalesce(qp.price_book_id, revenue.pick_book(p_quote.tenant_id, customer, base));
  priced := revenue.price_engine(p_quote.tenant_id, book, customer, p_quote.line_items);
  FOR l IN SELECT value FROM jsonb_array_elements(priced) LOOP
    qty := coalesce(nullif(l->>'quantity', '')::numeric, 0);
    net := coalesce(nullif(l->>'net', '')::numeric, 0);
    list := nullif(l->>'list_price', '')::numeric;
    fl := nullif(l->>'floor_price', '')::numeric;
    rule := coalesce((l->>'rule_discount')::numeric, 0);
    eff := CASE WHEN list > 0 AND qty > 0 THEN round((1 - net / (qty * list)) * 100, 2) ELSE coalesce(nullif(l->>'discount', '')::numeric, 0) END;
    extra := greatest(eff - rule, 0);
    max_extra := greatest(max_extra, extra);
    IF fl IS NOT NULL AND qty > 0 AND net / qty < fl - 0.005 THEN breaches := breaches + 1; END IF;
    v_out := v_out || jsonb_build_array(l || jsonb_build_object('effective_discount', eff, 'extra_discount', extra,
      'below_floor', fl IS NOT NULL AND qty > 0 AND net / qty < fl - 0.005));
  END LOOP;
  IF coalesce(st.approvals_on, false) THEN
    needs := CASE WHEN max_extra > st.owner_percent THEN 'owner' WHEN max_extra > st.manager_percent THEN 'manager' END;
  END IF;
  RETURN jsonb_build_object(
    'book_id', book, 'book_name', (SELECT name FROM revenue.price_books WHERE id = book),
    'currency', coalesce((SELECT currency FROM revenue.price_books WHERE id = book), base),
    'customer_id', customer, 'lines', v_out, 'max_extra', max_extra, 'needs', needs, 'floor_breaches', breaches,
    'approval', coalesce(qp.approval, 'not_needed'),
    'approved_current', qp.approval = 'approved' AND qp.lines_hash = md5(p_quote.line_items::text)
      AND (needs IS NULL OR needs = 'manager' OR qp.needs = 'owner'),
    'settings', jsonb_build_object('approvals_on', coalesce(st.approvals_on, false),
      'manager_percent', coalesce(st.manager_percent, 10), 'owner_percent', coalesce(st.owner_percent, 25)));
END;
$$;

-- Stops a quote going out below a floor price or with a discount waiting for approval
CREATE FUNCTION revenue.guard_quote_send()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  chk JSONB;
BEGIN
  IF NEW.status = 'sent' AND OLD.status = 'draft' THEN
    chk := revenue.quote_check(NEW);
    IF (chk->>'floor_breaches')::int > 0 THEN
      RAISE EXCEPTION 'A line is below its floor price. Raise the price or lower the discount before sending.';
    END IF;
    IF chk->>'needs' IS NOT NULL AND NOT coalesce((chk->>'approved_current')::boolean, false) THEN
      RAISE EXCEPTION 'This quote gives % percent more discount than the pricing rules allow, so it needs % approval before it is sent. Ask for approval on the quote.',
        chk->>'max_extra', CASE WHEN chk->>'needs' = 'owner' THEN 'an owner''s' ELSE 'a manager''s' END;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER revenue_guard_send BEFORE UPDATE OF status ON crm.quotes
  FOR EACH ROW EXECUTE FUNCTION revenue.guard_quote_send();

-- Keeps each saved set of lines as a version, and drops an approval for lines that changed
CREATE FUNCTION revenue.keep_quote_version()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF TG_OP = 'INSERT' OR NEW.line_items IS DISTINCT FROM OLD.line_items OR NEW.valid_until IS DISTINCT FROM OLD.valid_until THEN
    INSERT INTO revenue.quote_versions (tenant_id, quote_id, version, line_items, subtotal, tax_amount, total, valid_until, created_by)
    VALUES (NEW.tenant_id, NEW.id, coalesce((SELECT max(version) FROM revenue.quote_versions WHERE quote_id = NEW.id), 0) + 1,
      NEW.line_items, NEW.subtotal, NEW.tax_amount, NEW.total, NEW.valid_until, auth.uid());
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.line_items IS DISTINCT FROM OLD.line_items THEN
    UPDATE revenue.quote_pricing SET approval = 'not_needed', needs = NULL, lines_hash = NULL, updated_at = now()
    WHERE quote_id = NEW.id AND approval <> 'not_needed' AND lines_hash IS DISTINCT FROM md5(NEW.line_items::text);
  END IF;
  RETURN NULL;
END;
$$;
CREATE TRIGGER revenue_quote_version AFTER INSERT OR UPDATE ON crm.quotes
  FOR EACH ROW EXECUTE FUNCTION revenue.keep_quote_version();

-- Existing quotes start at version 1
INSERT INTO revenue.quote_versions (tenant_id, quote_id, version, line_items, subtotal, tax_amount, total, valid_until, created_by, created_at)
SELECT tenant_id, id, 1, line_items, subtotal, tax_amount, total, valid_until, created_by, coalesce(updated_at, created_at)
FROM crm.quotes;

-- What the Pricing screen shows
CREATE FUNCTION revenue.pricing_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM revenue.require_reader(p_tenant);
  RETURN json_build_object(
    'base_currency', accounting.base_currency(p_tenant),
    'role', revenue.my_role(p_tenant),
    'settings', (SELECT json_build_object('approvals_on', coalesce(s.approvals_on, false), 'manager_percent', coalesce(s.manager_percent, 10),
      'owner_percent', coalesce(s.owner_percent, 25), 'saved', s.tenant_id IS NOT NULL)
      FROM (SELECT 1) one LEFT JOIN revenue.pricing_settings s ON s.tenant_id = p_tenant),
    'books', coalesce((SELECT json_agg(json_build_object('id', b.id, 'name', b.name, 'currency', b.currency, 'group_id', b.group_id,
        'group_name', g.name, 'is_default', b.is_default, 'is_active', b.is_active, 'valid_from', b.valid_from, 'valid_to', b.valid_to,
        'notes', b.notes,
        'entries', coalesce((SELECT json_agg(json_build_object('id', e.id, 'item_id', e.item_id, 'name', e.name, 'unit_price', e.unit_price,
          'floor_price', e.floor_price, 'sku', i.sku) ORDER BY e.name)
          FROM revenue.price_book_entries e LEFT JOIN inventory.items i ON i.id = e.item_id WHERE e.price_book_id = b.id), '[]'::json))
        ORDER BY b.is_default DESC, b.currency, b.name)
      FROM revenue.price_books b LEFT JOIN revenue.customer_groups g ON g.id = b.group_id WHERE b.tenant_id = p_tenant), '[]'::json),
    'rules', coalesce((SELECT json_agg(json_build_object('id', r.id, 'name', r.name, 'kind', r.kind, 'price_book_id', r.price_book_id,
        'entry_id', r.entry_id, 'entry_name', e.name, 'min_quantity', r.min_quantity, 'bundle_entries', r.bundle_entries,
        'bundle_names', (SELECT json_agg(x.name ORDER BY x.name) FROM revenue.price_book_entries x WHERE x.id = ANY (r.bundle_entries)),
        'group_id', r.group_id, 'group_name', g.name, 'discount_percent', r.discount_percent, 'priority', r.priority, 'is_active', r.is_active)
        ORDER BY r.kind, e.name NULLS FIRST, r.min_quantity NULLS FIRST, r.name)
      FROM revenue.pricing_rules r LEFT JOIN revenue.price_book_entries e ON e.id = r.entry_id
      LEFT JOIN revenue.customer_groups g ON g.id = r.group_id WHERE r.tenant_id = p_tenant), '[]'::json),
    'groups', coalesce((SELECT json_agg(json_build_object('id', g.id, 'name', g.name,
        'customers', coalesce((SELECT json_agg(json_build_object('id', c.id, 'name', c.name) ORDER BY c.name)
          FROM revenue.customer_group_members m JOIN accounting.customers c ON c.id = m.customer_id WHERE m.group_id = g.id), '[]'::json))
        ORDER BY g.name) FROM revenue.customer_groups g WHERE g.tenant_id = p_tenant), '[]'::json),
    'customers', coalesce((SELECT json_agg(json_build_object('id', c.id, 'name', c.name, 'group_id', m.group_id) ORDER BY c.name)
      FROM accounting.customers c LEFT JOIN revenue.customer_group_members m ON m.customer_id = c.id
      WHERE c.tenant_id = p_tenant AND c.is_active), '[]'::json),
    'items', coalesce((SELECT json_agg(json_build_object('id', i.id, 'name', i.name, 'sku', i.sku, 'price', i.price) ORDER BY i.name)
      FROM inventory.items i WHERE i.tenant_id = p_tenant), '[]'::json),
    'approvals', coalesce((SELECT json_agg(json_build_object('quote_id', q.id, 'quote_number', q.quote_number, 'total', q.total,
        'needs', p.needs, 'max_extra_discount', p.max_extra_discount, 'request_note', p.request_note, 'requested_at', p.requested_at,
        'requested_by', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = p.requested_by),
        'party', coalesce((SELECT name FROM crm.companies WHERE id = q.company_id), (SELECT name FROM crm.contacts WHERE id = q.contact_id)))
        ORDER BY p.requested_at)
      FROM revenue.quote_pricing p JOIN crm.quotes q ON q.id = p.quote_id
      WHERE p.tenant_id = p_tenant AND p.approval = 'pending'), '[]'::json)
  );
END;
$$;

CREATE FUNCTION revenue.save_pricing_settings(p_tenant UUID, p_data JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  mgr NUMERIC := coalesce(nullif(p_data->>'manager_percent', '')::numeric, 10);
  own NUMERIC := coalesce(nullif(p_data->>'owner_percent', '')::numeric, 25);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF mgr < 0 OR mgr > 100 OR own < 0 OR own > 100 THEN RAISE EXCEPTION 'Enter percentages between 0 and 100'; END IF;
  IF own < mgr THEN RAISE EXCEPTION 'The owner threshold can''t be lower than the manager threshold'; END IF;
  INSERT INTO revenue.pricing_settings (tenant_id, approvals_on, manager_percent, owner_percent)
  VALUES (p_tenant, coalesce((p_data->>'approvals_on')::boolean, true), mgr, own)
  ON CONFLICT (tenant_id) DO UPDATE SET approvals_on = excluded.approvals_on, manager_percent = excluded.manager_percent,
    owner_percent = excluded.owner_percent, updated_at = now();
END;
$$;

CREATE FUNCTION revenue.save_price_book(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_currency TEXT := upper(btrim(coalesce(p_data->>'currency', '')));
  v_group UUID := nullif(p_data->>'group_id', '')::uuid;
  v_default BOOLEAN := coalesce((p_data->>'is_default')::boolean, false);
  new_id UUID := p_id;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_name = '' THEN RAISE EXCEPTION 'Give the price book a name'; END IF;
  IF v_currency !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Enter a three-letter currency code, such as USD'; END IF;
  IF v_group IS NOT NULL AND NOT EXISTS (SELECT 1 FROM revenue.customer_groups WHERE id = v_group AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Customer group not found';
  END IF;
  IF v_default THEN
    UPDATE revenue.price_books SET is_default = false WHERE tenant_id = p_tenant AND currency = v_currency AND id IS DISTINCT FROM p_id;
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO revenue.price_books (tenant_id, name, currency, group_id, is_default, is_active, valid_from, valid_to, notes)
    VALUES (p_tenant, v_name, v_currency, v_group, v_default, coalesce((p_data->>'is_active')::boolean, true),
      nullif(p_data->>'valid_from', '')::date, nullif(p_data->>'valid_to', '')::date, nullif(btrim(coalesce(p_data->>'notes', '')), ''))
    RETURNING id INTO new_id;
  ELSE
    UPDATE revenue.price_books SET name = v_name, currency = v_currency, group_id = v_group, is_default = v_default,
      is_active = coalesce((p_data->>'is_active')::boolean, true), valid_from = nullif(p_data->>'valid_from', '')::date,
      valid_to = nullif(p_data->>'valid_to', '')::date, notes = nullif(btrim(coalesce(p_data->>'notes', '')), '')
    WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Price book not found'; END IF;
  END IF;
  RETURN new_id;
END;
$$;

CREATE FUNCTION revenue.delete_price_book(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF EXISTS (SELECT 1 FROM revenue.quote_pricing WHERE price_book_id = p_id) THEN
    RAISE EXCEPTION 'Quotes use this price book. Turn it off instead.';
  END IF;
  DELETE FROM revenue.price_books WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Price book not found'; END IF;
END;
$$;

CREATE FUNCTION revenue.save_price_entry(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_book UUID := nullif(p_data->>'price_book_id', '')::uuid;
  v_item UUID := nullif(p_data->>'item_id', '')::uuid;
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_price NUMERIC := nullif(p_data->>'unit_price', '')::numeric;
  v_floor NUMERIC := nullif(p_data->>'floor_price', '')::numeric;
  new_id UUID := p_id;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM revenue.price_books WHERE id = v_book AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Price book not found'; END IF;
  IF v_item IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = v_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
    IF v_name = '' THEN v_name := (SELECT name FROM inventory.items WHERE id = v_item); END IF;
  END IF;
  IF v_name = '' THEN RAISE EXCEPTION 'Name the product or service'; END IF;
  IF v_price IS NULL OR v_price < 0 THEN RAISE EXCEPTION 'Enter a list price of zero or more'; END IF;
  IF v_floor IS NOT NULL AND (v_floor < 0 OR v_floor > v_price) THEN RAISE EXCEPTION 'The floor price must be between zero and the list price'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO revenue.price_book_entries (tenant_id, price_book_id, item_id, name, unit_price, floor_price)
    VALUES (p_tenant, v_book, v_item, v_name, v_price, v_floor) RETURNING id INTO new_id;
  ELSE
    UPDATE revenue.price_book_entries SET item_id = v_item, name = v_name, unit_price = v_price, floor_price = v_floor
    WHERE id = p_id AND tenant_id = p_tenant AND price_book_id = v_book;
    IF NOT FOUND THEN RAISE EXCEPTION 'Price not found'; END IF;
  END IF;
  RETURN new_id;
END;
$$;

CREATE FUNCTION revenue.delete_price_entry(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM revenue.pricing_rules WHERE tenant_id = p_tenant AND kind = 'bundle' AND p_id = ANY (bundle_entries);
  DELETE FROM revenue.price_book_entries WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Price not found'; END IF;
END;
$$;

CREATE FUNCTION revenue.save_pricing_rule(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_kind TEXT := p_data->>'kind';
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_book UUID := nullif(p_data->>'price_book_id', '')::uuid;
  v_entry UUID := nullif(p_data->>'entry_id', '')::uuid;
  v_min NUMERIC := nullif(p_data->>'min_quantity', '')::numeric;
  v_group UUID := nullif(p_data->>'group_id', '')::uuid;
  v_pct NUMERIC := nullif(p_data->>'discount_percent', '')::numeric;
  v_bundle UUID[] := coalesce((SELECT array_agg(DISTINCT x::uuid) FROM jsonb_array_elements_text(coalesce(p_data->'bundle_entries', '[]')) x WHERE x <> ''), '{}');
  new_id UUID := p_id;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_kind NOT IN ('volume', 'bundle', 'discount') OR v_kind IS NULL THEN RAISE EXCEPTION 'Choose the kind of rule'; END IF;
  IF v_name = '' THEN RAISE EXCEPTION 'Give the rule a name'; END IF;
  IF v_pct IS NULL OR v_pct <= 0 OR v_pct > 100 THEN RAISE EXCEPTION 'Enter a discount above 0 and up to 100 percent'; END IF;
  IF v_book IS NOT NULL AND NOT EXISTS (SELECT 1 FROM revenue.price_books WHERE id = v_book AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Price book not found'; END IF;
  IF v_entry IS NOT NULL AND NOT EXISTS (SELECT 1 FROM revenue.price_book_entries WHERE id = v_entry AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Product not found'; END IF;
  IF v_group IS NOT NULL AND NOT EXISTS (SELECT 1 FROM revenue.customer_groups WHERE id = v_group AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer group not found'; END IF;
  IF v_kind = 'volume' AND (v_entry IS NULL OR v_min IS NULL OR v_min <= 0) THEN
    RAISE EXCEPTION 'A volume tier needs a product and the quantity it starts at';
  END IF;
  IF v_kind = 'bundle' THEN
    IF cardinality(v_bundle) < 2 THEN RAISE EXCEPTION 'A bundle needs at least two products'; END IF;
    IF (SELECT count(*) FROM revenue.price_book_entries WHERE id = ANY (v_bundle) AND tenant_id = p_tenant) <> cardinality(v_bundle) THEN
      RAISE EXCEPTION 'Product not found';
    END IF;
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO revenue.pricing_rules (tenant_id, name, kind, price_book_id, entry_id, min_quantity, bundle_entries, group_id, discount_percent, priority, is_active)
    VALUES (p_tenant, v_name, v_kind, v_book, CASE WHEN v_kind = 'bundle' THEN NULL ELSE v_entry END,
      CASE WHEN v_kind = 'volume' THEN v_min END, CASE WHEN v_kind = 'bundle' THEN v_bundle ELSE '{}' END,
      CASE WHEN v_kind = 'discount' THEN v_group END, v_pct, coalesce(nullif(p_data->>'priority', '')::int, 100),
      coalesce((p_data->>'is_active')::boolean, true))
    RETURNING id INTO new_id;
  ELSE
    UPDATE revenue.pricing_rules SET name = v_name, kind = v_kind, price_book_id = v_book,
      entry_id = CASE WHEN v_kind = 'bundle' THEN NULL ELSE v_entry END, min_quantity = CASE WHEN v_kind = 'volume' THEN v_min END,
      bundle_entries = CASE WHEN v_kind = 'bundle' THEN v_bundle ELSE '{}' END, group_id = CASE WHEN v_kind = 'discount' THEN v_group END,
      discount_percent = v_pct, priority = coalesce(nullif(p_data->>'priority', '')::int, 100), is_active = coalesce((p_data->>'is_active')::boolean, true)
    WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Rule not found'; END IF;
  END IF;
  RETURN new_id;
END;
$$;

CREATE FUNCTION revenue.delete_pricing_rule(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM revenue.pricing_rules WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rule not found'; END IF;
END;
$$;

CREATE FUNCTION revenue.save_customer_group(p_tenant UUID, p_id UUID, p_name TEXT, p_customers UUID[])
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  new_id UUID := p_id;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(btrim(coalesce(p_name, ''))) = 0 THEN RAISE EXCEPTION 'Give the group a name'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO revenue.customer_groups (tenant_id, name) VALUES (p_tenant, btrim(p_name)) RETURNING id INTO new_id;
  ELSE
    UPDATE revenue.customer_groups SET name = btrim(p_name) WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Customer group not found'; END IF;
  END IF;
  IF p_customers IS NOT NULL THEN
    IF EXISTS (SELECT 1 FROM unnest(p_customers) c WHERE NOT EXISTS (SELECT 1 FROM accounting.customers x WHERE x.id = c AND x.tenant_id = p_tenant)) THEN
      RAISE EXCEPTION 'Customer not found';
    END IF;
    DELETE FROM revenue.customer_group_members WHERE group_id = new_id AND NOT (customer_id = ANY (p_customers));
    -- A customer is in one group at a time
    INSERT INTO revenue.customer_group_members (customer_id, tenant_id, group_id)
    SELECT c, p_tenant, new_id FROM unnest(p_customers) c
    ON CONFLICT (customer_id) DO UPDATE SET group_id = excluded.group_id;
  END IF;
  RETURN new_id;
END;
$$;

CREATE FUNCTION revenue.delete_customer_group(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM revenue.customer_groups WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Customer group not found'; END IF;
END;
$$;

-- Prices lines for the quote form: the book (chosen, or the customer's default), and per line the
-- list price, the rule discount and why
CREATE FUNCTION revenue.price_preview(p_tenant UUID, p_book UUID, p_company UUID, p_contact UUID, p_lines JSONB)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  customer UUID;
  book UUID := p_book;
BEGIN
  PERFORM revenue.require_reader(p_tenant);
  customer := coalesce((SELECT customer_id FROM crm.companies WHERE id = p_company AND tenant_id = p_tenant),
    (SELECT customer_id FROM crm.contacts WHERE id = p_contact AND tenant_id = p_tenant));
  IF book IS NOT NULL AND NOT EXISTS (SELECT 1 FROM revenue.price_books WHERE id = book AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Price book not found';
  END IF;
  book := coalesce(book, revenue.pick_book(p_tenant, customer, accounting.base_currency(p_tenant)));
  RETURN json_build_object('book_id', book,
    'book_name', (SELECT name FROM revenue.price_books WHERE id = book),
    'currency', (SELECT currency FROM revenue.price_books WHERE id = book),
    'group', (SELECT g.name FROM revenue.customer_group_members m JOIN revenue.customer_groups g ON g.id = m.group_id WHERE m.customer_id = customer),
    'lines', revenue.price_engine(p_tenant, book, customer, p_lines));
END;
$$;

CREATE FUNCTION revenue.set_quote_book(p_tenant UUID, p_quote UUID, p_book UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM crm.quotes WHERE id = p_quote AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Quote not found'; END IF;
  IF p_book IS NOT NULL AND NOT EXISTS (SELECT 1 FROM revenue.price_books WHERE id = p_book AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Price book not found';
  END IF;
  INSERT INTO revenue.quote_pricing (quote_id, tenant_id, price_book_id) VALUES (p_quote, p_tenant, p_book)
  ON CONFLICT (quote_id) DO UPDATE SET price_book_id = excluded.price_book_id, updated_at = now();
END;
$$;

-- Everything the quote page shows about pricing: the check, the approval, versions and the order
CREATE FUNCTION revenue.quote_overview(p_tenant UUID, p_quote UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  q crm.quotes;
  qp revenue.quote_pricing;
BEGIN
  PERFORM revenue.require_reader(p_tenant);
  SELECT * INTO q FROM crm.quotes WHERE id = p_quote AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Quote not found'; END IF;
  SELECT * INTO qp FROM revenue.quote_pricing WHERE quote_id = p_quote;
  RETURN json_build_object(
    'check', revenue.quote_check(q),
    'role', revenue.my_role(p_tenant),
    'me', auth.uid(),
    'pricing', CASE WHEN qp.quote_id IS NULL THEN NULL ELSE json_build_object('approval', qp.approval, 'needs', qp.needs,
      'max_extra_discount', qp.max_extra_discount, 'request_note', qp.request_note, 'requested_by', qp.requested_by, 'requested_at', qp.requested_at,
      'decided_at', qp.decided_at, 'decision_note', qp.decision_note,
      'requested_name', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = qp.requested_by),
      'decided_name', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = qp.decided_by)) END,
    'versions', coalesce((SELECT json_agg(json_build_object('version', v.version, 'subtotal', v.subtotal, 'total', v.total, 'lines', jsonb_array_length(v.line_items),
        'line_items', v.line_items, 'valid_until', v.valid_until, 'created_at', v.created_at,
        'by', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = v.created_by)) ORDER BY v.version DESC)
      FROM revenue.quote_versions v WHERE v.quote_id = p_quote), '[]'::json),
    'books', coalesce((SELECT json_agg(json_build_object('id', b.id, 'name', b.name, 'currency', b.currency) ORDER BY b.name)
      FROM revenue.price_books b WHERE b.tenant_id = p_tenant AND b.is_active), '[]'::json),
    'order', (SELECT json_build_object('id', o.id, 'number', o.number, 'status', o.status, 'invoice_id', o.invoice_id,
      'revenue_contract_id', (SELECT id FROM revenue.revenue_contracts WHERE order_id = o.id LIMIT 1))
      FROM revenue.orders o WHERE o.quote_id = p_quote)
  );
END;
$$;

CREATE FUNCTION revenue.request_quote_approval(p_tenant UUID, p_quote UUID, p_note TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  q crm.quotes;
  chk JSONB;
  approvers UUID[];
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO q FROM crm.quotes WHERE id = p_quote AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Quote not found'; END IF;
  IF q.status <> 'draft' THEN RAISE EXCEPTION 'Only draft quotes can be sent for approval'; END IF;
  chk := revenue.quote_check(q);
  IF (chk->>'floor_breaches')::int > 0 THEN RAISE EXCEPTION 'A line is below its floor price, which can''t be approved. Raise the price first.'; END IF;
  IF chk->>'needs' IS NULL THEN RAISE EXCEPTION 'This quote is within the pricing rules, so it doesn''t need approval'; END IF;
  INSERT INTO revenue.quote_pricing (quote_id, tenant_id, price_book_id) VALUES (p_quote, p_tenant, nullif(chk->>'book_id', '')::uuid)
  ON CONFLICT (quote_id) DO NOTHING;
  UPDATE revenue.quote_pricing SET approval = 'pending', needs = chk->>'needs', max_extra_discount = (chk->>'max_extra')::numeric,
    lines_hash = md5(q.line_items::text), request_note = nullif(btrim(coalesce(p_note, '')), ''), requested_by = auth.uid(),
    requested_at = now(), decided_by = NULL, decided_at = NULL, decision_note = NULL, updated_at = now()
  WHERE quote_id = p_quote;
  approvers := revenue.manager_ids(p_tenant, chk->>'needs' = 'owner');
  PERFORM revenue.notify(p_tenant, approvers, 'Discount approval: ' || q.quote_number,
    (chk->>'max_extra') || '% beyond the pricing rules on a ' || revenue.money_text(q.total, chk->>'currency') || ' quote'
      || coalesce('. ' || nullif(btrim(coalesce(p_note, '')), ''), ''),
    '/saas/crm/quote/' || q.id, 'quote-approval:' || q.id || ':' || md5(q.line_items::text));
END;
$$;

CREATE FUNCTION revenue.decide_quote_approval(p_tenant UUID, p_quote UUID, p_approve BOOLEAN, p_note TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  q crm.quotes;
  qp revenue.quote_pricing;
  my TEXT := revenue.my_role(p_tenant);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO q FROM crm.quotes WHERE id = p_quote AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Quote not found'; END IF;
  SELECT * INTO qp FROM revenue.quote_pricing WHERE quote_id = p_quote FOR UPDATE;
  IF NOT FOUND OR qp.approval <> 'pending' THEN RAISE EXCEPTION 'This quote isn''t waiting for approval'; END IF;
  IF qp.needs = 'owner' AND my <> 'owner' THEN RAISE EXCEPTION 'A discount this large needs an owner to approve it'; END IF;
  IF my NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can approve discounts'; END IF;
  IF qp.requested_by = auth.uid() AND my <> 'owner' THEN RAISE EXCEPTION 'Someone else needs to approve a discount you asked for'; END IF;
  IF qp.lines_hash IS DISTINCT FROM md5(q.line_items::text) THEN
    RAISE EXCEPTION 'The quote changed after approval was asked for. Ask for approval again.';
  END IF;
  IF NOT p_approve AND length(btrim(coalesce(p_note, ''))) = 0 THEN RAISE EXCEPTION 'Say why, so the seller knows what to change'; END IF;
  UPDATE revenue.quote_pricing SET approval = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END, decided_by = auth.uid(),
    decided_at = now(), decision_note = nullif(btrim(coalesce(p_note, '')), ''), updated_at = now()
  WHERE quote_id = p_quote;
  PERFORM revenue.notify(p_tenant, ARRAY[qp.requested_by],
    q.quote_number || CASE WHEN p_approve THEN ' discount approved' ELSE ' discount not approved' END,
    coalesce(nullif(btrim(coalesce(p_note, '')), ''), CASE WHEN p_approve THEN 'You can send the quote now.' ELSE 'Change the discount and ask again.' END),
    '/saas/crm/quote/' || q.id, 'quote-decision:' || q.id || ':' || coalesce(qp.lines_hash, ''));
END;
$$;

-- =====================================================================================
-- 2. Revenue recognition
-- =====================================================================================

CREATE TABLE revenue.ssp (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  item_id UUID REFERENCES inventory.items(id) ON DELETE SET NULL,
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  price NUMERIC(14,2) NOT NULL CHECK (price > 0),
  method TEXT NOT NULL DEFAULT 'observed' CHECK (method IN ('observed', 'market', 'cost_plus', 'residual')),
  recognition TEXT NOT NULL DEFAULT 'point' CHECK (recognition IN ('point', 'over_time')),
  months INT CHECK (months BETWEEN 1 AND 120),
  effective_from DATE NOT NULL DEFAULT current_date,
  notes TEXT CHECK (length(notes) <= 1000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name, currency, effective_from)
);

CREATE TABLE revenue.revenue_contracts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  customer_id UUID NOT NULL REFERENCES accounting.customers(id),
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  start_date DATE NOT NULL,
  transaction_price NUMERIC(14,2) NOT NULL CHECK (transaction_price >= 0),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'active', 'completed', 'cancelled')),
  order_id UUID REFERENCES revenue.orders(id) ON DELETE SET NULL,
  quote_id UUID REFERENCES crm.quotes(id) ON DELETE SET NULL,
  contract_id UUID,
  notes TEXT CHECK (length(notes) <= 2000),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  activated_at TIMESTAMPTZ,
  UNIQUE (tenant_id, number)
);

CREATE TABLE revenue.performance_obligations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  revenue_contract_id UUID NOT NULL REFERENCES revenue.revenue_contracts(id) ON DELETE CASCADE,
  position INT NOT NULL DEFAULT 0,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  ssp_id UUID REFERENCES revenue.ssp(id) ON DELETE SET NULL,
  quantity NUMERIC(14,2) NOT NULL DEFAULT 1 CHECK (quantity > 0),
  stated_price NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (stated_price >= 0),
  ssp_unit NUMERIC(14,2) NOT NULL CHECK (ssp_unit >= 0),
  recognition TEXT NOT NULL CHECK (recognition IN ('point', 'over_time')),
  start_date DATE,
  months INT CHECK (months BETWEEN 1 AND 120),
  satisfied_on DATE,
  allocated NUMERIC(14,2) NOT NULL DEFAULT 0,
  modification_id UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (recognition <> 'over_time' OR (start_date IS NOT NULL AND months IS NOT NULL))
);
CREATE INDEX idx_revenue_obligations_contract ON revenue.performance_obligations (revenue_contract_id, position);

CREATE TABLE revenue.modifications (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  revenue_contract_id UUID NOT NULL REFERENCES revenue.revenue_contracts(id) ON DELETE CASCADE,
  effective_date DATE NOT NULL,
  description TEXT NOT NULL CHECK (length(btrim(description)) BETWEEN 1 AND 500),
  price_change NUMERIC(14,2) NOT NULL DEFAULT 0,
  detail JSONB NOT NULL DEFAULT '{}',
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE revenue.performance_obligations ADD CONSTRAINT performance_obligations_modification_fkey
  FOREIGN KEY (modification_id) REFERENCES revenue.modifications(id) ON DELETE SET NULL;

CREATE TABLE revenue.recognition_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  revenue_contract_id UUID NOT NULL REFERENCES revenue.revenue_contracts(id) ON DELETE CASCADE,
  obligation_id UUID NOT NULL REFERENCES revenue.performance_obligations(id) ON DELETE CASCADE,
  period DATE NOT NULL,
  recognise_on DATE NOT NULL,
  amount NUMERIC(14,2) NOT NULL,
  base_amount NUMERIC(14,2),
  entry_id UUID REFERENCES accounting.journal_entries(id) ON DELETE SET NULL,
  posted_at TIMESTAMPTZ,
  modification_id UUID REFERENCES revenue.modifications(id) ON DELETE SET NULL
);
CREATE INDEX idx_revenue_lines_due ON revenue.recognition_lines (tenant_id, recognise_on) WHERE posted_at IS NULL;
CREATE INDEX idx_revenue_lines_obligation ON revenue.recognition_lines (obligation_id, period);

CREATE TABLE revenue.contract_invoices (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  revenue_contract_id UUID NOT NULL REFERENCES revenue.revenue_contracts(id) ON DELETE CASCADE,
  invoice_id UUID NOT NULL UNIQUE REFERENCES accounting.invoices(id),
  amount NUMERIC(14,2) NOT NULL,
  base_amount NUMERIC(14,2) NOT NULL,
  entry_id UUID REFERENCES accounting.journal_entries(id) ON DELETE SET NULL,
  linked_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE revenue.usage_tiers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  addon_id UUID NOT NULL REFERENCES billing.addons(id) ON DELETE CASCADE,
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  from_quantity NUMERIC(14,3) NOT NULL CHECK (from_quantity >= 0),
  unit_price NUMERIC(14,4) NOT NULL CHECK (unit_price >= 0),
  UNIQUE (addon_id, currency, from_quantity)
);

-- Contract currency to home currency: the first linked invoice's rate, else the latest rate
CREATE FUNCTION revenue.contract_rate(p_rc revenue.revenue_contracts)
RETURNS NUMERIC LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r NUMERIC;
BEGIN
  IF p_rc.currency = accounting.base_currency(p_rc.tenant_id) THEN RETURN 1; END IF;
  SELECT i.exchange_rate INTO r FROM revenue.contract_invoices ci JOIN accounting.invoices i ON i.id = ci.invoice_id
  WHERE ci.revenue_contract_id = p_rc.id ORDER BY ci.linked_at LIMIT 1;
  IF r IS NULL THEN
    SELECT rate INTO r FROM accounting.exchange_rates WHERE tenant_id = p_rc.tenant_id AND currency = p_rc.currency ORDER BY rate_date DESC LIMIT 1;
  END IF;
  IF coalesce(r, 0) <= 0 THEN
    RAISE EXCEPTION 'Add an exchange rate for % under Accounting, Currencies first', p_rc.currency;
  END IF;
  RETURN r;
END;
$$;

CREATE FUNCTION revenue.require_books(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF accounting.account_by_code(p_tenant, '2200') IS NULL OR accounting.account_by_code(p_tenant, '4000') IS NULL THEN
    RAISE EXCEPTION 'Add accounts 2200 Deferred Revenue and 4000 Sales Revenue to the chart of accounts first';
  END IF;
END;
$$;

-- Writes the unposted schedule for one obligation from a date: one line on the delivery date for
-- point in time, or the amount spread evenly over the months left, the last month taking the cents
CREATE FUNCTION revenue.build_schedule(p_obligation UUID, p_amount NUMERIC, p_from DATE, p_mod UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  ob revenue.performance_obligations;
  first_m DATE;
  last_m DATE;
  n INT;
  v_each NUMERIC;
  done NUMERIC := 0;
  amt NUMERIC;
  m DATE;
  i INT;
BEGIN
  SELECT * INTO ob FROM revenue.performance_obligations WHERE id = p_obligation;
  IF p_amount = 0 THEN RETURN; END IF;
  IF ob.recognition = 'point' THEN
    IF ob.satisfied_on IS NOT NULL THEN
      INSERT INTO revenue.recognition_lines (tenant_id, revenue_contract_id, obligation_id, period, recognise_on, amount, modification_id)
      VALUES (ob.tenant_id, ob.revenue_contract_id, ob.id, date_trunc('month', ob.satisfied_on)::date, ob.satisfied_on, p_amount, p_mod);
    END IF;
    RETURN;
  END IF;
  last_m := (date_trunc('month', ob.start_date) + make_interval(months => ob.months - 1))::date;
  first_m := least(greatest(date_trunc('month', ob.start_date)::date, date_trunc('month', p_from)::date), last_m);
  n := revenue.months_between(first_m, last_m);
  v_each := round(p_amount / n, 2);
  FOR i IN 0..n - 1 LOOP
    m := (first_m + make_interval(months => i))::date;
    amt := CASE WHEN i = n - 1 THEN p_amount - done ELSE v_each END;
    done := done + amt;
    INSERT INTO revenue.recognition_lines (tenant_id, revenue_contract_id, obligation_id, period, recognise_on, amount, modification_id)
    VALUES (ob.tenant_id, ob.revenue_contract_id, ob.id, m, (m + interval '1 month' - interval '1 day')::date, amt, p_mod);
  END LOOP;
END;
$$;

CREATE FUNCTION revenue.next_number(p_tenant UUID, p_kind TEXT)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  n INT;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || ':revenue:' || p_kind, 70));
  EXECUTE format('SELECT coalesce(max(number), 0) + 1 FROM revenue.%I WHERE tenant_id = $1', p_kind) INTO n USING p_tenant;
  RETURN n;
END;
$$;

-- Obligations for an order or quote line: SSP from the table (by stock item, else by name), else
-- the line's own list price, flagged so someone checks it
CREATE FUNCTION revenue.obligations_from_lines(p_rc revenue.revenue_contracts, p_lines JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  l JSONB;
  s revenue.ssp;
  pos INT := 0;
  qty NUMERIC;
BEGIN
  FOR l IN SELECT value FROM jsonb_array_elements(p_lines) LOOP
    pos := pos + 1;
    qty := coalesce(nullif(l->>'quantity', '')::numeric, 1);
    s := NULL;
    SELECT x.* INTO s FROM revenue.ssp x
    WHERE x.tenant_id = p_rc.tenant_id AND x.currency = p_rc.currency AND x.effective_from <= p_rc.start_date
      AND (x.item_id = nullif(l->>'item_id', '')::uuid OR lower(x.name) = lower(btrim(coalesce(l->>'description', ''))))
    ORDER BY (x.item_id IS NOT DISTINCT FROM nullif(l->>'item_id', '')::uuid) DESC, x.effective_from DESC
    LIMIT 1;
    INSERT INTO revenue.performance_obligations (tenant_id, revenue_contract_id, position, name, ssp_id, quantity, stated_price,
      ssp_unit, recognition, start_date, months)
    VALUES (p_rc.tenant_id, p_rc.id, pos, left(coalesce(nullif(btrim(l->>'description'), ''), 'Line ' || pos), 200), s.id, qty,
      coalesce(nullif(l->>'net', '')::numeric, round(qty * coalesce(nullif(l->>'unit_price', '')::numeric, 0), 2)),
      coalesce(s.price, nullif(l->>'unit_price', '')::numeric, 0), coalesce(s.recognition, 'point'),
      p_rc.start_date, CASE WHEN s.recognition = 'over_time' THEN coalesce(s.months, 12) END);
  END LOOP;
END;
$$;

-- Accepts a sent quote into a sales order, marks its deal won, and drafts a revenue contract
CREATE FUNCTION revenue.order_from_quote(p_tenant UUID, p_quote UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  q crm.quotes;
  chk JSONB;
  won UUID;
  customer UUID;
  ord revenue.orders;
  rc revenue.revenue_contracts;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO q FROM crm.quotes WHERE id = p_quote AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Quote not found'; END IF;
  IF q.status <> 'sent' THEN RAISE EXCEPTION 'Only sent quotes can be accepted'; END IF;
  IF q.valid_until < current_date THEN RAISE EXCEPTION 'This quote has expired. Move it back to draft and change its date.'; END IF;
  IF q.deal_id IS NOT NULL AND EXISTS (SELECT 1 FROM crm.quotes x WHERE x.deal_id = q.deal_id AND x.status = 'accepted') THEN
    RAISE EXCEPTION 'This deal already has an accepted quote';
  END IF;
  chk := revenue.quote_check(q);
  customer := crm.customer_for_quote(q);

  UPDATE crm.quotes SET status = 'accepted', accepted_at = now(), updated_at = now() WHERE id = q.id;
  IF q.deal_id IS NOT NULL THEN
    SELECT w.id INTO won FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
    JOIN crm.stages w ON w.pipeline_id = s.pipeline_id AND w.kind = 'won' WHERE d.id = q.deal_id;
    UPDATE crm.deals SET stage_id = coalesce(won, stage_id), value = q.subtotal WHERE id = q.deal_id;
  END IF;

  INSERT INTO revenue.orders (tenant_id, number, quote_id, customer_id, currency, line_items, subtotal, tax_amount, total, due_days, created_by)
  VALUES (p_tenant, revenue.next_number(p_tenant, 'orders'), q.id, customer, chk->>'currency', q.line_items, q.subtotal, q.tax_amount,
    q.total, q.due_days, auth.uid())
  RETURNING * INTO ord;

  INSERT INTO revenue.revenue_contracts (tenant_id, number, name, customer_id, currency, start_date, transaction_price, order_id, quote_id, created_by)
  VALUES (p_tenant, revenue.next_number(p_tenant, 'revenue_contracts'),
    'Order SO-' || lpad(ord.number::text, 4, '0') || ' (' || q.quote_number || ')', customer, ord.currency, current_date, q.subtotal, ord.id, q.id, auth.uid())
  RETURNING * INTO rc;
  PERFORM revenue.obligations_from_lines(rc, q.line_items);

  INSERT INTO crm.activities (tenant_id, kind, subject, deal_id, contact_id, company_id)
  VALUES (p_tenant, 'note', 'Order SO-' || lpad(ord.number::text, 4, '0') || ' created from ' || q.quote_number, q.deal_id, q.contact_id, q.company_id);
  RETURN ord.id;
END;
$$;

-- Drafts the order's invoice in Accounting, in the order's currency
CREATE FUNCTION revenue.invoice_order(p_tenant UUID, p_order UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  ord revenue.orders;
  q crm.quotes;
  lines JSONB;
  inv UUID;
  label TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO ord FROM revenue.orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found'; END IF;
  IF ord.status = 'cancelled' THEN RAISE EXCEPTION 'This order was cancelled'; END IF;
  IF ord.invoice_id IS NOT NULL AND EXISTS (SELECT 1 FROM accounting.invoices WHERE id = ord.invoice_id AND status <> 'void') THEN
    RAISE EXCEPTION 'This order already has an invoice';
  END IF;
  label := 'SO-' || lpad(ord.number::text, 4, '0');
  SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
      'description', l->>'description',
      'quantity', (l->>'quantity')::numeric,
      'unit_price', CASE WHEN coalesce((l->>'discount')::numeric, 0) = 0 THEN (l->>'unit_price')::numeric
        ELSE round((l->>'net')::numeric / (l->>'quantity')::numeric, 10) END,
      'tax_rate_id', nullif(l->>'tax_rate_id', ''),
      'item_id', nullif(l->>'item_id', ''))))
    INTO lines FROM jsonb_array_elements(ord.line_items) l;
  inv := accounting.issue_invoice_from_lines(p_tenant, ord.customer_id, current_date, current_date + ord.due_days, ord.currency, NULL, NULL,
    lines, 'From order ' || label, false);
  UPDATE revenue.orders SET invoice_id = inv, status = 'invoiced' WHERE id = ord.id;
  IF ord.quote_id IS NOT NULL THEN
    UPDATE crm.quotes SET invoice_id = inv, updated_at = now() WHERE id = ord.quote_id;
    SELECT * INTO q FROM crm.quotes WHERE id = ord.quote_id;
    INSERT INTO crm.activities (tenant_id, kind, subject, deal_id, contact_id, company_id)
    VALUES (p_tenant, 'note', 'Invoice drafted from order ' || label, q.deal_id, q.contact_id, q.company_id);
  END IF;
  RETURN inv;
END;
$$;

CREATE FUNCTION revenue.cancel_order(p_tenant UUID, p_order UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  ord revenue.orders;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO ord FROM revenue.orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found'; END IF;
  IF ord.status <> 'open' THEN RAISE EXCEPTION 'Only open orders can be cancelled. Void the invoice in Accounting instead.'; END IF;
  UPDATE revenue.orders SET status = 'cancelled' WHERE id = p_order;
  UPDATE revenue.revenue_contracts SET status = 'cancelled' WHERE order_id = p_order AND status = 'draft';
END;
$$;

CREATE FUNCTION revenue.orders_list(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM revenue.require_reader(p_tenant);
  RETURN coalesce((SELECT json_agg(json_build_object('id', o.id, 'number', o.number, 'status', o.status, 'order_date', o.order_date,
      'currency', o.currency, 'subtotal', o.subtotal, 'total', o.total, 'customer', c.name, 'quote_id', o.quote_id,
      'quote_number', q.quote_number, 'invoice_id', o.invoice_id, 'invoice_number', i.invoice_number, 'invoice_status', i.status,
      'revenue_contract_id', (SELECT id FROM revenue.revenue_contracts r WHERE r.order_id = o.id LIMIT 1))
      ORDER BY o.number DESC)
    FROM revenue.orders o JOIN accounting.customers c ON c.id = o.customer_id
    LEFT JOIN crm.quotes q ON q.id = o.quote_id LEFT JOIN accounting.invoices i ON i.id = o.invoice_id
    WHERE o.tenant_id = p_tenant), '[]'::json);
END;
$$;

-- SSP table
CREATE FUNCTION revenue.save_ssp(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_item UUID := nullif(p_data->>'item_id', '')::uuid;
  v_currency TEXT := upper(coalesce(nullif(btrim(p_data->>'currency'), ''), accounting.base_currency(p_tenant)));
  v_price NUMERIC := nullif(p_data->>'price', '')::numeric;
  v_rec TEXT := coalesce(nullif(p_data->>'recognition', ''), 'point');
  v_months INT := nullif(p_data->>'months', '')::int;
  new_id UUID := p_id;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_item IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = v_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF v_name = '' AND v_item IS NOT NULL THEN v_name := (SELECT name FROM inventory.items WHERE id = v_item); END IF;
  IF v_name = '' THEN RAISE EXCEPTION 'Name the product or service'; END IF;
  IF v_price IS NULL OR v_price <= 0 THEN RAISE EXCEPTION 'Enter a standalone selling price above zero'; END IF;
  IF v_currency !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Enter a three-letter currency code, such as USD'; END IF;
  IF v_rec NOT IN ('point', 'over_time') THEN RAISE EXCEPTION 'Choose when the revenue is earned'; END IF;
  IF v_rec = 'over_time' AND (v_months IS NULL OR v_months NOT BETWEEN 1 AND 120) THEN RAISE EXCEPTION 'Enter the usual term in months, from 1 to 120'; END IF;
  IF coalesce(p_data->>'method', 'observed') NOT IN ('observed', 'market', 'cost_plus', 'residual') THEN RAISE EXCEPTION 'Choose how the price was set'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO revenue.ssp (tenant_id, name, item_id, currency, price, method, recognition, months, effective_from, notes)
    VALUES (p_tenant, v_name, v_item, v_currency, v_price, coalesce(p_data->>'method', 'observed'), v_rec,
      CASE WHEN v_rec = 'over_time' THEN v_months END, coalesce(nullif(p_data->>'effective_from', '')::date, current_date),
      nullif(btrim(coalesce(p_data->>'notes', '')), ''))
    RETURNING id INTO new_id;
  ELSE
    UPDATE revenue.ssp SET name = v_name, item_id = v_item, currency = v_currency, price = v_price, method = coalesce(p_data->>'method', 'observed'),
      recognition = v_rec, months = CASE WHEN v_rec = 'over_time' THEN v_months END,
      effective_from = coalesce(nullif(p_data->>'effective_from', '')::date, effective_from), notes = nullif(btrim(coalesce(p_data->>'notes', '')), '')
    WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Selling price not found'; END IF;
  END IF;
  RETURN new_id;
END;
$$;

CREATE FUNCTION revenue.delete_ssp(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM revenue.ssp WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Selling price not found'; END IF;
END;
$$;

-- Revenue contracts, drafted by hand (orders draft them too)
CREATE FUNCTION revenue.save_revenue_contract(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  rc revenue.revenue_contracts;
  v_customer UUID := nullif(p_data->>'customer_id', '')::uuid;
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_price NUMERIC := nullif(p_data->>'transaction_price', '')::numeric;
  v_start DATE := coalesce(nullif(p_data->>'start_date', '')::date, current_date);
  v_currency TEXT := upper(coalesce(nullif(btrim(p_data->>'currency'), ''), accounting.base_currency(p_tenant)));
  o JSONB;
  pos INT := 0;
  new_id UUID := p_id;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = v_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a customer'; END IF;
  IF v_name = '' THEN RAISE EXCEPTION 'Give the contract a name'; END IF;
  IF v_price IS NULL OR v_price < 0 THEN RAISE EXCEPTION 'Enter the transaction price'; END IF;
  IF v_currency !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Enter a three-letter currency code, such as USD'; END IF;
  IF jsonb_typeof(p_data->'obligations') <> 'array' OR jsonb_array_length(p_data->'obligations') = 0 THEN
    RAISE EXCEPTION 'Add at least one performance obligation';
  END IF;
  IF p_data ? 'contract_id' AND nullif(p_data->>'contract_id', '') IS NOT NULL
    AND NOT EXISTS (SELECT 1 FROM revenue.contracts WHERE id = (p_data->>'contract_id')::uuid AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Contract not found';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO revenue.revenue_contracts (tenant_id, number, name, customer_id, currency, start_date, transaction_price, contract_id, notes, created_by)
    VALUES (p_tenant, revenue.next_number(p_tenant, 'revenue_contracts'), v_name, v_customer, v_currency, v_start, v_price,
      nullif(p_data->>'contract_id', '')::uuid, nullif(btrim(coalesce(p_data->>'notes', '')), ''), auth.uid())
    RETURNING id INTO new_id;
  ELSE
    SELECT * INTO rc FROM revenue.revenue_contracts WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Revenue contract not found'; END IF;
    IF rc.status <> 'draft' THEN RAISE EXCEPTION 'An active contract changes through a modification, so earlier months stay as they were'; END IF;
    UPDATE revenue.revenue_contracts SET name = v_name, customer_id = v_customer, currency = v_currency, start_date = v_start,
      transaction_price = v_price, contract_id = nullif(p_data->>'contract_id', '')::uuid, notes = nullif(btrim(coalesce(p_data->>'notes', '')), '')
    WHERE id = p_id;
    DELETE FROM revenue.performance_obligations WHERE revenue_contract_id = p_id;
  END IF;
  FOR o IN SELECT value FROM jsonb_array_elements(p_data->'obligations') LOOP
    pos := pos + 1;
    IF length(btrim(coalesce(o->>'name', ''))) = 0 THEN RAISE EXCEPTION 'Name each obligation'; END IF;
    IF coalesce(nullif(o->>'ssp_unit', '')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Give % a standalone selling price above zero', o->>'name'; END IF;
    IF coalesce(o->>'recognition', '') NOT IN ('point', 'over_time') THEN RAISE EXCEPTION 'Choose when % is earned', o->>'name'; END IF;
    IF o->>'recognition' = 'over_time' AND coalesce(nullif(o->>'months', '')::int, 0) NOT BETWEEN 1 AND 120 THEN
      RAISE EXCEPTION 'Enter how many months % runs for, from 1 to 120', o->>'name';
    END IF;
    INSERT INTO revenue.performance_obligations (tenant_id, revenue_contract_id, position, name, ssp_id, quantity, stated_price, ssp_unit,
      recognition, start_date, months, satisfied_on)
    VALUES (p_tenant, new_id, pos, btrim(o->>'name'),
      (SELECT id FROM revenue.ssp WHERE id = nullif(o->>'ssp_id', '')::uuid AND tenant_id = p_tenant),
      coalesce(nullif(o->>'quantity', '')::numeric, 1), coalesce(nullif(o->>'stated_price', '')::numeric, 0),
      (o->>'ssp_unit')::numeric, o->>'recognition', coalesce(nullif(o->>'start_date', '')::date, v_start),
      CASE WHEN o->>'recognition' = 'over_time' THEN (o->>'months')::int END,
      CASE WHEN o->>'recognition' = 'point' THEN nullif(o->>'satisfied_on', '')::date END);
  END LOOP;
  RETURN new_id;
END;
$$;

-- Allocates the price by relative SSP and writes the schedules
CREATE FUNCTION revenue.activate_contract(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  rc revenue.revenue_contracts;
  ids UUID[];
  weights NUMERIC[];
  parts NUMERIC[];
  i INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO rc FROM revenue.revenue_contracts WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Revenue contract not found'; END IF;
  IF rc.status <> 'draft' THEN RAISE EXCEPTION 'Only draft contracts can be started'; END IF;
  IF rc.transaction_price <= 0 THEN RAISE EXCEPTION 'Enter the transaction price first'; END IF;
  SELECT array_agg(id ORDER BY position, created_at), array_agg(ssp_unit * quantity ORDER BY position, created_at)
    INTO ids, weights FROM revenue.performance_obligations WHERE revenue_contract_id = p_id;
  IF ids IS NULL THEN RAISE EXCEPTION 'Add at least one performance obligation'; END IF;
  parts := revenue.allocate_amount(rc.transaction_price, weights);
  DELETE FROM revenue.recognition_lines WHERE revenue_contract_id = p_id;
  FOR i IN 1..array_length(ids, 1) LOOP
    UPDATE revenue.performance_obligations SET allocated = parts[i] WHERE id = ids[i];
    PERFORM revenue.build_schedule(ids[i], parts[i], '1900-01-01'::date, NULL);
  END LOOP;
  UPDATE revenue.revenue_contracts SET status = 'active', activated_at = now() WHERE id = p_id;
END;
$$;

-- A point-in-time obligation is delivered: its share is earned on that date
CREATE FUNCTION revenue.satisfy_obligation(p_tenant UUID, p_obligation UUID, p_date DATE)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  ob revenue.performance_obligations;
  st TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO ob FROM revenue.performance_obligations WHERE id = p_obligation AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Obligation not found'; END IF;
  SELECT status INTO st FROM revenue.revenue_contracts WHERE id = ob.revenue_contract_id;
  IF st <> 'active' THEN RAISE EXCEPTION 'Start the contract first'; END IF;
  IF ob.recognition <> 'point' THEN RAISE EXCEPTION 'This obligation is earned over time, month by month'; END IF;
  IF ob.satisfied_on IS NOT NULL THEN RAISE EXCEPTION 'This was already delivered on %', to_char(ob.satisfied_on, 'FMDD Mon YYYY'); END IF;
  IF p_date IS NULL THEN RAISE EXCEPTION 'Choose the delivery date'; END IF;
  UPDATE revenue.performance_obligations SET satisfied_on = p_date WHERE id = p_obligation;
  PERFORM revenue.build_schedule(p_obligation, ob.allocated - coalesce((SELECT sum(amount) FROM revenue.recognition_lines WHERE obligation_id = p_obligation), 0),
    p_date, NULL);
END;
$$;

-- Bills a posted invoice against the contract: its net amount moves into Deferred Revenue
CREATE FUNCTION revenue.link_invoice(p_tenant UUID, p_id UUID, p_invoice UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  rc revenue.revenue_contracts;
  inv accounting.invoices;
  net NUMERIC;
  base NUMERIC;
  billed NUMERIC;
  entry UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  PERFORM revenue.require_books(p_tenant);
  SELECT * INTO rc FROM revenue.revenue_contracts WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Revenue contract not found'; END IF;
  IF rc.status NOT IN ('draft', 'active', 'completed') THEN RAISE EXCEPTION 'This contract was cancelled'; END IF;
  SELECT * INTO inv FROM accounting.invoices WHERE id = p_invoice AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status NOT IN ('sent', 'partial', 'paid') THEN RAISE EXCEPTION 'Only posted invoices can be linked. Send the invoice first.'; END IF;
  IF inv.customer_id IS DISTINCT FROM rc.customer_id THEN RAISE EXCEPTION 'That invoice is for another customer'; END IF;
  IF upper(coalesce(nullif(inv.currency, ''), accounting.base_currency(p_tenant))) <> rc.currency THEN
    RAISE EXCEPTION 'That invoice is in another currency';
  END IF;
  IF EXISTS (SELECT 1 FROM revenue.contract_invoices WHERE invoice_id = p_invoice) THEN RAISE EXCEPTION 'That invoice is already linked to a contract'; END IF;
  IF EXISTS (SELECT 1 FROM accounting.revenue_schedules WHERE invoice_id = p_invoice AND status <> 'cancelled') THEN
    RAISE EXCEPTION 'That invoice already has a revenue schedule in Accounting. Cancel it there first.';
  END IF;
  net := inv.amount - inv.tax_amount;
  base := inv.base_amount - round(inv.tax_amount * inv.exchange_rate, 2);
  SELECT coalesce(sum(amount), 0) INTO billed FROM revenue.contract_invoices WHERE revenue_contract_id = p_id;
  IF billed + net > rc.transaction_price + 0.005 THEN
    RAISE EXCEPTION 'That would bill % against a contract price of %', revenue.money_text(billed + net, rc.currency), revenue.money_text(rc.transaction_price, rc.currency);
  END IF;
  IF base > 0 THEN
    entry := accounting.insert_entry(p_tenant, inv.invoice_date, 'Deferred revenue for ' || inv.invoice_number || ', revenue contract RC-' || lpad(rc.number::text, 4, '0'),
      'revenue', rc.id, NULL, jsonb_build_array(
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '4000'), 'debit', base, 'cost_center_id', inv.cost_center_id),
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2200'), 'credit', base)));
  END IF;
  INSERT INTO revenue.contract_invoices (tenant_id, revenue_contract_id, invoice_id, amount, base_amount, entry_id)
  VALUES (p_tenant, p_id, p_invoice, net, base, entry);
END;
$$;

CREATE FUNCTION revenue.unlink_invoice(p_tenant UUID, p_id UUID, p_invoice UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  ci revenue.contract_invoices;
  inv accounting.invoices;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO ci FROM revenue.contract_invoices WHERE revenue_contract_id = p_id AND invoice_id = p_invoice AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That invoice isn''t linked to this contract'; END IF;
  SELECT * INTO inv FROM accounting.invoices WHERE id = p_invoice;
  IF ci.entry_id IS NOT NULL THEN
    PERFORM accounting.insert_entry(p_tenant, greatest(current_date, inv.invoice_date), 'Undo deferred revenue for ' || inv.invoice_number,
      'revenue', ci.revenue_contract_id, ci.entry_id, jsonb_build_array(
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2200'), 'debit', ci.base_amount),
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '4000'), 'credit', ci.base_amount, 'cost_center_id', inv.cost_center_id)));
  END IF;
  DELETE FROM revenue.contract_invoices WHERE id = ci.id;
END;
$$;

-- An invoice in a revenue contract can't be voided or changed until it is unlinked
CREATE FUNCTION revenue.guard_invoice()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF (NEW.status = 'void' OR NEW.base_amount <> OLD.base_amount)
    AND EXISTS (SELECT 1 FROM revenue.contract_invoices WHERE invoice_id = NEW.id) THEN
    RAISE EXCEPTION 'This invoice is billed against a revenue contract. Unlink it under Revenue first.';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER revenue_guard_invoice BEFORE UPDATE ON accounting.invoices
  FOR EACH ROW WHEN (NEW.status IS DISTINCT FROM OLD.status OR NEW.base_amount IS DISTINCT FROM OLD.base_amount)
  EXECUTE FUNCTION revenue.guard_invoice();

-- Posts every scheduled line due by a date: Dr 2200 Deferred Revenue, Cr 4000 Sales Revenue
CREATE FUNCTION revenue.run_recognition(p_tenant UUID, p_through DATE)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r RECORD;
  rc revenue.revenue_contracts;
  base NUMERIC;
  entry UUID;
  posted INT := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_through IS NULL THEN RAISE EXCEPTION 'Choose a date'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 7001));
  IF EXISTS (SELECT 1 FROM revenue.recognition_lines WHERE tenant_id = p_tenant AND posted_at IS NULL AND recognise_on <= p_through) THEN
    PERFORM revenue.require_books(p_tenant);
  END IF;
  FOR r IN
    SELECT l.*, o.name AS ob_name FROM revenue.recognition_lines l
    JOIN revenue.performance_obligations o ON o.id = l.obligation_id
    JOIN revenue.revenue_contracts c ON c.id = l.revenue_contract_id
    WHERE l.tenant_id = p_tenant AND l.posted_at IS NULL AND l.recognise_on <= p_through AND c.status IN ('active', 'completed')
    ORDER BY l.recognise_on, c.number, o.position
    FOR UPDATE OF l
  LOOP
    SELECT * INTO rc FROM revenue.revenue_contracts WHERE id = r.revenue_contract_id;
    base := round(r.amount * revenue.contract_rate(rc), 2);
    entry := NULL;
    IF base <> 0 THEN
      entry := accounting.insert_entry(p_tenant, r.recognise_on,
        'Revenue earned: RC-' || lpad(rc.number::text, 4, '0') || ', ' || r.ob_name || ', ' || to_char(r.period, 'Mon YYYY'),
        'revenue', r.id, NULL, CASE WHEN base > 0 THEN jsonb_build_array(
          jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2200'), 'debit', base),
          jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '4000'), 'credit', base))
        ELSE jsonb_build_array(
          jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '4000'), 'debit', -base),
          jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2200'), 'credit', -base)) END);
    END IF;
    UPDATE revenue.recognition_lines SET posted_at = now(), entry_id = entry, base_amount = base WHERE id = r.id;
    posted := posted + 1;
  END LOOP;
  -- Done when every obligation is delivered and every line is posted
  UPDATE revenue.revenue_contracts c SET status = 'completed'
  WHERE c.tenant_id = p_tenant AND c.status = 'active'
    AND NOT EXISTS (SELECT 1 FROM revenue.recognition_lines l WHERE l.revenue_contract_id = c.id AND l.posted_at IS NULL)
    AND NOT EXISTS (SELECT 1 FROM revenue.performance_obligations o WHERE o.revenue_contract_id = c.id AND o.recognition = 'point' AND o.satisfied_on IS NULL);
  RETURN posted;
END;
$$;

-- A prospective contract modification (ASC 606-10-25-13(b), IFRS 15.21(a)): what is not yet earned
-- plus the price change is reallocated over the obligations still to deliver (and any added) by
-- their remaining standalone selling price. Months before the effective date stay as they were.
CREATE FUNCTION revenue.modify_contract(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  rc revenue.revenue_contracts;
  eff DATE := nullif(p_data->>'effective_date', '')::date;
  eff_m DATE;
  change NUMERIC := coalesce(nullif(p_data->>'price_change', '')::numeric, 0);
  descr TEXT := btrim(coalesce(p_data->>'description', ''));
  mod_id UUID;
  o JSONB;
  ob RECORD;
  ids UUID[] := '{}';
  weights NUMERIC[] := '{}';
  earned NUMERIC[] := '{}';
  pool NUMERIC := 0;
  parts NUMERIC[];
  v_before JSONB := '[]';
  v_after JSONB := '[]';
  pos INT;
  i INT;
  w NUMERIC;
  e NUMERIC;
  last_m DATE;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO rc FROM revenue.revenue_contracts WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Revenue contract not found'; END IF;
  IF rc.status <> 'active' THEN RAISE EXCEPTION 'Only active contracts can be modified'; END IF;
  IF eff IS NULL THEN RAISE EXCEPTION 'Choose the date the change takes effect'; END IF;
  IF descr = '' THEN RAISE EXCEPTION 'Describe the change'; END IF;
  eff_m := date_trunc('month', eff)::date;
  IF EXISTS (SELECT 1 FROM revenue.recognition_lines WHERE revenue_contract_id = p_id AND posted_at IS NOT NULL
      AND (period >= eff_m AND recognise_on >= eff)) THEN
    RAISE EXCEPTION 'Revenue from % on is already posted. Choose a later date.', to_char(eff, 'FMDD Mon YYYY');
  END IF;

  INSERT INTO revenue.modifications (tenant_id, revenue_contract_id, effective_date, description, price_change, created_by)
  VALUES (p_tenant, p_id, eff, descr, change, auth.uid()) RETURNING id INTO mod_id;

  SELECT coalesce(max(position), 0) INTO pos FROM revenue.performance_obligations WHERE revenue_contract_id = p_id;
  FOR o IN SELECT value FROM jsonb_array_elements(coalesce(p_data->'add', '[]')) LOOP
    pos := pos + 1;
    IF length(btrim(coalesce(o->>'name', ''))) = 0 OR coalesce(nullif(o->>'ssp_unit', '')::numeric, 0) <= 0 THEN
      RAISE EXCEPTION 'Each added obligation needs a name and a standalone selling price';
    END IF;
    IF coalesce(o->>'recognition', '') NOT IN ('point', 'over_time') THEN RAISE EXCEPTION 'Choose when % is earned', o->>'name'; END IF;
    IF o->>'recognition' = 'over_time' AND coalesce(nullif(o->>'months', '')::int, 0) NOT BETWEEN 1 AND 120 THEN
      RAISE EXCEPTION 'Enter how many months % runs for', o->>'name';
    END IF;
    INSERT INTO revenue.performance_obligations (tenant_id, revenue_contract_id, position, name, quantity, stated_price, ssp_unit, recognition,
      start_date, months, modification_id)
    VALUES (p_tenant, p_id, pos, btrim(o->>'name'), coalesce(nullif(o->>'quantity', '')::numeric, 1), coalesce(nullif(o->>'stated_price', '')::numeric, 0),
      (o->>'ssp_unit')::numeric, o->>'recognition', coalesce(nullif(o->>'start_date', '')::date, eff),
      CASE WHEN o->>'recognition' = 'over_time' THEN (o->>'months')::int END, mod_id);
  END LOOP;

  -- Obligations still to deliver from the effective date, with what they earned before it
  FOR ob IN
    SELECT p.*, coalesce((SELECT sum(l.amount) FROM revenue.recognition_lines l WHERE l.obligation_id = p.id
      AND (l.period < eff_m OR l.recognise_on < eff)), 0) AS earned_before
    FROM revenue.performance_obligations p
    WHERE p.revenue_contract_id = p_id
      AND ((p.recognition = 'over_time' AND (date_trunc('month', p.start_date) + make_interval(months => p.months - 1))::date >= eff_m)
        OR (p.recognition = 'point' AND (p.satisfied_on IS NULL OR p.satisfied_on >= eff)))
    ORDER BY p.position
  LOOP
    IF ob.recognition = 'over_time' THEN
      last_m := (date_trunc('month', ob.start_date) + make_interval(months => ob.months - 1))::date;
      w := ob.ssp_unit * ob.quantity * revenue.months_between(greatest(date_trunc('month', ob.start_date)::date, eff_m), last_m) / ob.months;
    ELSE
      w := ob.ssp_unit * ob.quantity;
    END IF;
    ids := ids || ob.id;
    weights := weights || w;
    earned := earned || ob.earned_before;
    pool := pool + ob.allocated - ob.earned_before;
    v_before := v_before || jsonb_build_array(jsonb_build_object('id', ob.id, 'name', ob.name, 'allocated', ob.allocated,
      'earned_before', ob.earned_before, 'remaining', ob.allocated - ob.earned_before, 'remaining_ssp', round(w, 2)));
  END LOOP;
  IF cardinality(ids) = 0 THEN RAISE EXCEPTION 'Nothing is left to deliver from that date, so there is nothing to change'; END IF;
  pool := pool + change;
  IF pool < 0 THEN RAISE EXCEPTION 'The price cut is more than what is left to earn on the contract'; END IF;
  parts := revenue.allocate_amount(pool, weights);

  FOR i IN 1..cardinality(ids) LOOP
    DELETE FROM revenue.recognition_lines WHERE obligation_id = ids[i] AND posted_at IS NULL AND (period >= eff_m AND recognise_on >= eff);
    -- Lines before the date that are still unposted stay; what remains is spread from the date
    e := earned[i];
    UPDATE revenue.performance_obligations SET allocated = e + parts[i] WHERE id = ids[i];
    PERFORM revenue.build_schedule(ids[i], parts[i], eff, mod_id);
    v_after := v_after || jsonb_build_array(jsonb_build_object('id', ids[i], 'remaining_ssp', round(weights[i], 2), 'share', parts[i], 'allocated', e + parts[i]));
  END LOOP;
  UPDATE revenue.revenue_contracts SET transaction_price = transaction_price + change WHERE id = p_id;
  UPDATE revenue.modifications SET detail = jsonb_build_object('pool', pool, 'price_change', change, 'before', v_before, 'after', v_after) WHERE id = mod_id;
  RETURN mod_id;
END;
$$;

CREATE FUNCTION revenue.cancel_revenue_contract(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF EXISTS (SELECT 1 FROM revenue.recognition_lines WHERE revenue_contract_id = p_id AND posted_at IS NOT NULL) THEN
    RAISE EXCEPTION 'Revenue is already posted for this contract. Use a modification to change what is left.';
  END IF;
  IF EXISTS (SELECT 1 FROM revenue.contract_invoices WHERE revenue_contract_id = p_id) THEN
    RAISE EXCEPTION 'Unlink its invoices first';
  END IF;
  UPDATE revenue.revenue_contracts SET status = 'cancelled' WHERE id = p_id AND tenant_id = p_tenant AND status IN ('draft', 'active');
  IF NOT FOUND THEN RAISE EXCEPTION 'Only draft or active contracts can be cancelled'; END IF;
  DELETE FROM revenue.recognition_lines WHERE revenue_contract_id = p_id;
END;
$$;

-- The Revenue screen: contracts with earned, billed and deferred, plus what is due to post
CREATE FUNCTION revenue.revenue_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM revenue.require_reader(p_tenant);
  RETURN json_build_object(
    'base_currency', accounting.base_currency(p_tenant),
    'contracts', coalesce((SELECT json_agg(x ORDER BY x.number DESC) FROM (
      SELECT c.id, c.number, c.name, c.status, c.currency, c.start_date, c.transaction_price, cu.name AS customer,
        (SELECT count(*) FROM revenue.performance_obligations o WHERE o.revenue_contract_id = c.id) AS obligations,
        coalesce((SELECT sum(amount) FROM revenue.recognition_lines l WHERE l.revenue_contract_id = c.id AND l.posted_at IS NOT NULL), 0) AS earned,
        coalesce((SELECT sum(amount) FROM revenue.recognition_lines l WHERE l.revenue_contract_id = c.id AND l.posted_at IS NULL AND l.recognise_on <= current_date), 0) AS due_to_post,
        coalesce((SELECT sum(amount) FROM revenue.contract_invoices i WHERE i.revenue_contract_id = c.id), 0) AS billed
      FROM revenue.revenue_contracts c JOIN accounting.customers cu ON cu.id = c.customer_id
      WHERE c.tenant_id = p_tenant) x), '[]'::json),
    'customers', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name)
      FROM accounting.customers WHERE tenant_id = p_tenant AND is_active), '[]'::json),
    'ssp', coalesce((SELECT json_agg(json_build_object('id', s.id, 'name', s.name, 'item_id', s.item_id, 'currency', s.currency, 'price', s.price,
        'method', s.method, 'recognition', s.recognition, 'months', s.months, 'effective_from', s.effective_from, 'notes', s.notes) ORDER BY s.name, s.effective_from DESC)
      FROM revenue.ssp s WHERE s.tenant_id = p_tenant), '[]'::json),
    'items', coalesce((SELECT json_agg(json_build_object('id', i.id, 'name', i.name, 'sku', i.sku) ORDER BY i.name)
      FROM inventory.items i WHERE i.tenant_id = p_tenant), '[]'::json)
  );
END;
$$;

CREATE FUNCTION revenue.revenue_contract_detail(p_tenant UUID, p_id UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  rc revenue.revenue_contracts;
BEGIN
  PERFORM revenue.require_reader(p_tenant);
  SELECT * INTO rc FROM revenue.revenue_contracts WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Revenue contract not found'; END IF;
  RETURN json_build_object(
    'contract', (SELECT row_to_json(x) FROM (SELECT c.*, cu.name AS customer, o.number AS order_number, q.quote_number,
      k.number AS clm_number, k.title AS clm_title
      FROM revenue.revenue_contracts c JOIN accounting.customers cu ON cu.id = c.customer_id
      LEFT JOIN revenue.orders o ON o.id = c.order_id LEFT JOIN crm.quotes q ON q.id = c.quote_id
      LEFT JOIN revenue.contracts k ON k.id = c.contract_id WHERE c.id = p_id) x),
    'obligations', coalesce((SELECT json_agg(json_build_object('id', o.id, 'position', o.position, 'name', o.name, 'ssp_id', o.ssp_id,
        'ssp_missing', o.ssp_id IS NULL, 'quantity', o.quantity, 'stated_price', o.stated_price, 'ssp_unit', o.ssp_unit,
        'ssp_total', round(o.ssp_unit * o.quantity, 2), 'recognition', o.recognition, 'start_date', o.start_date, 'months', o.months,
        'satisfied_on', o.satisfied_on, 'allocated', o.allocated, 'modification_id', o.modification_id,
        'earned', coalesce((SELECT sum(amount) FROM revenue.recognition_lines l WHERE l.obligation_id = o.id AND l.posted_at IS NOT NULL), 0),
        'scheduled', coalesce((SELECT sum(amount) FROM revenue.recognition_lines l WHERE l.obligation_id = o.id), 0))
        ORDER BY o.position) FROM revenue.performance_obligations o WHERE o.revenue_contract_id = p_id), '[]'::json),
    'lines', coalesce((SELECT json_agg(json_build_object('id', l.id, 'obligation_id', l.obligation_id, 'period', l.period,
        'recognise_on', l.recognise_on, 'amount', l.amount, 'posted', l.posted_at IS NOT NULL, 'entry_id', l.entry_id,
        'modification_id', l.modification_id) ORDER BY l.period, l.recognise_on)
      FROM revenue.recognition_lines l WHERE l.revenue_contract_id = p_id), '[]'::json),
    'invoices', coalesce((SELECT json_agg(json_build_object('invoice_id', ci.invoice_id, 'invoice_number', i.invoice_number,
        'invoice_date', i.invoice_date, 'status', i.status, 'amount', ci.amount, 'base_amount', ci.base_amount, 'entry_id', ci.entry_id) ORDER BY i.invoice_date)
      FROM revenue.contract_invoices ci JOIN accounting.invoices i ON i.id = ci.invoice_id WHERE ci.revenue_contract_id = p_id), '[]'::json),
    'invoice_choices', coalesce((SELECT json_agg(json_build_object('id', i.id, 'invoice_number', i.invoice_number, 'invoice_date', i.invoice_date,
        'net', i.amount - i.tax_amount, 'status', i.status) ORDER BY i.invoice_date DESC)
      FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.customer_id = rc.customer_id AND i.status IN ('sent', 'partial', 'paid')
        AND upper(coalesce(nullif(i.currency, ''), accounting.base_currency(p_tenant))) = rc.currency
        AND NOT EXISTS (SELECT 1 FROM revenue.contract_invoices x WHERE x.invoice_id = i.id)
        AND NOT EXISTS (SELECT 1 FROM accounting.revenue_schedules s WHERE s.invoice_id = i.id AND s.status <> 'cancelled')), '[]'::json),
    'modifications', coalesce((SELECT json_agg(json_build_object('id', m.id, 'effective_date', m.effective_date, 'description', m.description,
        'price_change', m.price_change, 'detail', m.detail, 'created_at', m.created_at) ORDER BY m.created_at)
      FROM revenue.modifications m WHERE m.revenue_contract_id = p_id), '[]'::json),
    'ssp', coalesce((SELECT json_agg(json_build_object('id', s.id, 'name', s.name, 'price', s.price, 'recognition', s.recognition, 'months', s.months) ORDER BY s.name)
      FROM revenue.ssp s WHERE s.tenant_id = p_tenant AND s.currency = rc.currency), '[]'::json),
    'clm_contracts', coalesce((SELECT json_agg(json_build_object('id', k.id, 'number', k.number, 'title', k.title) ORDER BY k.number DESC)
      FROM revenue.contracts k WHERE k.tenant_id = p_tenant AND (k.customer_id = rc.customer_id OR k.customer_id IS NULL)), '[]'::json)
  );
END;
$$;

-- Earned and deferred by month, per currency: earned is the schedule (posted or not), billed is
-- the net of linked invoices, and deferred at month end is billed to date less earned to date.
-- A negative deferred balance is revenue earned ahead of billing (a contract asset).
CREATE FUNCTION revenue.waterfall(p_tenant UUID, p_from DATE, p_months INT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  first_m DATE := date_trunc('month', coalesce(p_from, current_date))::date;
  n INT := least(greatest(coalesce(p_months, 12), 1), 36);
BEGIN
  PERFORM revenue.require_reader(p_tenant);
  RETURN json_build_object('from', first_m, 'months', n,
    'currencies', coalesce((SELECT json_agg(cur ORDER BY cur) FROM (SELECT DISTINCT currency AS cur FROM revenue.revenue_contracts
      WHERE tenant_id = p_tenant AND status <> 'cancelled') c), '[]'::json),
    'rows', coalesce((SELECT json_agg(json_build_object('currency', c.cur, 'month', m.m,
        'earned', coalesce((SELECT sum(l.amount) FROM revenue.recognition_lines l JOIN revenue.revenue_contracts r ON r.id = l.revenue_contract_id
          WHERE r.tenant_id = p_tenant AND r.currency = c.cur AND r.status <> 'cancelled' AND l.period = m.m), 0),
        'posted', coalesce((SELECT sum(l.amount) FROM revenue.recognition_lines l JOIN revenue.revenue_contracts r ON r.id = l.revenue_contract_id
          WHERE r.tenant_id = p_tenant AND r.currency = c.cur AND r.status <> 'cancelled' AND l.period = m.m AND l.posted_at IS NOT NULL), 0),
        'billed', coalesce((SELECT sum(ci.amount) FROM revenue.contract_invoices ci JOIN revenue.revenue_contracts r ON r.id = ci.revenue_contract_id
          JOIN accounting.invoices i ON i.id = ci.invoice_id
          WHERE r.tenant_id = p_tenant AND r.currency = c.cur AND date_trunc('month', i.invoice_date) = m.m), 0),
        'deferred_end',
          coalesce((SELECT sum(ci.amount) FROM revenue.contract_invoices ci JOIN revenue.revenue_contracts r ON r.id = ci.revenue_contract_id
            JOIN accounting.invoices i ON i.id = ci.invoice_id
            WHERE r.tenant_id = p_tenant AND r.currency = c.cur AND i.invoice_date < (m.m + interval '1 month')), 0)
          - coalesce((SELECT sum(l.amount) FROM revenue.recognition_lines l JOIN revenue.revenue_contracts r ON r.id = l.revenue_contract_id
            WHERE r.tenant_id = p_tenant AND r.currency = c.cur AND r.status <> 'cancelled' AND l.period <= m.m), 0))
        ORDER BY c.cur, m.m)
      FROM (SELECT DISTINCT currency AS cur FROM revenue.revenue_contracts WHERE tenant_id = p_tenant AND status <> 'cancelled') c
      CROSS JOIN (SELECT (first_m + make_interval(months => g))::date AS m FROM generate_series(0, n - 1) g) m), '[]'::json),
    'contracts', coalesce((SELECT json_agg(json_build_object('id', r.id, 'number', r.number, 'name', r.name, 'currency', r.currency,
        'customer', cu.name, 'price', r.transaction_price,
        'before', coalesce((SELECT sum(amount) FROM revenue.recognition_lines l WHERE l.revenue_contract_id = r.id AND l.period < first_m), 0),
        'after', coalesce((SELECT sum(amount) FROM revenue.recognition_lines l WHERE l.revenue_contract_id = r.id
          AND l.period >= (first_m + make_interval(months => n))::date), 0),
        'unscheduled', r.transaction_price - coalesce((SELECT sum(amount) FROM revenue.recognition_lines l WHERE l.revenue_contract_id = r.id), 0),
        'by_month', (SELECT json_agg(coalesce((SELECT sum(amount) FROM revenue.recognition_lines l WHERE l.revenue_contract_id = r.id
          AND l.period = (first_m + make_interval(months => g))::date), 0) ORDER BY g) FROM generate_series(0, n - 1) g))
        ORDER BY r.currency, r.number)
      FROM revenue.revenue_contracts r JOIN accounting.customers cu ON cu.id = r.customer_id
      WHERE r.tenant_id = p_tenant AND r.status IN ('active', 'completed')), '[]'::json));
END;
$$;

-- Usage: what billing will charge on the next invoice at the add-on price, and what the tiered
-- price would be. billing.run_due prices usage at the add-on price; to bill tiers, it would use
-- revenue.usage_unit_price(addon, currency, quantity) for the unit price of each usage line.
CREATE FUNCTION revenue.usage_charge(p_addon UUID, p_currency TEXT, p_quantity NUMERIC)
RETURNS NUMERIC LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  -- Graduated tiers: each band of units at its own price
  SELECT CASE WHEN NOT EXISTS (SELECT 1 FROM revenue.usage_tiers WHERE addon_id = p_addon AND currency = p_currency) THEN NULL
    ELSE round(coalesce((SELECT sum(greatest(least(p_quantity, coalesce(t.next_from, p_quantity)) - t.from_quantity, 0) * t.unit_price)
      FROM (SELECT from_quantity, unit_price, lead(from_quantity) OVER (ORDER BY from_quantity) AS next_from
            FROM revenue.usage_tiers WHERE addon_id = p_addon AND currency = p_currency) t), 0), 2) END;
$$;

CREATE FUNCTION revenue.usage_unit_price(p_addon UUID, p_currency TEXT, p_quantity NUMERIC)
RETURNS NUMERIC LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE WHEN p_quantity > 0 THEN round(revenue.usage_charge(p_addon, p_currency, p_quantity) / p_quantity, 10) END;
$$;

CREATE FUNCTION revenue.usage_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM revenue.require_reader(p_tenant);
  RETURN json_build_object(
    'unbilled', coalesce((SELECT json_agg(x ORDER BY x.next_billing_date, x.number, x.addon) FROM (
      SELECT s.id AS subscription_id, s.number, s.currency, s.next_billing_date, s.status, c.name AS customer, a.id AS addon_id, a.name AS addon,
        a.unit_label, sum(u.quantity) AS quantity, (a.prices->>s.currency)::numeric AS unit_price,
        round(sum(u.quantity) * (a.prices->>s.currency)::numeric, 2) AS billing_charge,
        revenue.usage_charge(a.id, s.currency, sum(u.quantity)) AS tiered_charge, count(*) AS records, max(u.recorded_at) AS last_recorded
      FROM billing.usage u JOIN billing.subscriptions s ON s.id = u.subscription_id JOIN billing.addons a ON a.id = u.addon_id
      JOIN accounting.customers c ON c.id = s.customer_id
      WHERE u.tenant_id = p_tenant AND u.invoice_id IS NULL
      GROUP BY s.id, s.number, s.currency, s.next_billing_date, s.status, c.name, a.id, a.name, a.unit_label, a.prices) x), '[]'::json),
    'recent', coalesce((SELECT json_agg(x ORDER BY x.recorded_at DESC) FROM (
      SELECT u.id, u.quantity, u.note, u.recorded_at, u.invoice_id, i.invoice_number, s.number, a.name AS addon, a.unit_label, c.name AS customer
      FROM billing.usage u JOIN billing.subscriptions s ON s.id = u.subscription_id JOIN billing.addons a ON a.id = u.addon_id
      JOIN accounting.customers c ON c.id = s.customer_id LEFT JOIN accounting.invoices i ON i.id = u.invoice_id
      WHERE u.tenant_id = p_tenant ORDER BY u.recorded_at DESC LIMIT 50) x), '[]'::json),
    'subscriptions', coalesce((SELECT json_agg(json_build_object('id', s.id, 'number', s.number, 'customer', c.name, 'currency', s.currency,
        'addons', coalesce((SELECT json_agg(json_build_object('id', a.id, 'name', a.name, 'unit_label', a.unit_label, 'price', a.prices->>s.currency) ORDER BY a.name)
          FROM billing.addons a WHERE a.is_active AND a.prices ? s.currency
            AND a.plan_id IN (SELECT plan_id FROM billing.subscription_lines WHERE subscription_id = s.id)), '[]'::json)) ORDER BY s.number)
      FROM billing.subscriptions s JOIN accounting.customers c ON c.id = s.customer_id
      WHERE s.tenant_id = p_tenant AND s.status IN ('trial', 'active', 'past_due')), '[]'::json),
    'addons', coalesce((SELECT json_agg(json_build_object('id', a.id, 'name', a.name, 'unit_label', a.unit_label, 'prices', a.prices,
        'tiers', coalesce((SELECT json_agg(json_build_object('id', t.id, 'currency', t.currency, 'from_quantity', t.from_quantity, 'unit_price', t.unit_price)
          ORDER BY t.currency, t.from_quantity) FROM revenue.usage_tiers t WHERE t.addon_id = a.id), '[]'::json)) ORDER BY a.name)
      FROM billing.addons a WHERE a.tenant_id = p_tenant AND a.is_active), '[]'::json)
  );
END;
$$;

CREATE FUNCTION revenue.save_usage_tiers(p_tenant UUID, p_addon UUID, p_currency TEXT, p_tiers JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t JSONB;
  cur TEXT := upper(btrim(coalesce(p_currency, '')));
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM billing.addons WHERE id = p_addon AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Add-on not found'; END IF;
  IF cur !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Enter a three-letter currency code, such as USD'; END IF;
  DELETE FROM revenue.usage_tiers WHERE addon_id = p_addon AND currency = cur;
  FOR t IN SELECT value FROM jsonb_array_elements(coalesce(p_tiers, '[]')) LOOP
    IF nullif(t->>'from_quantity', '') IS NULL OR nullif(t->>'unit_price', '') IS NULL
      OR (t->>'from_quantity')::numeric < 0 OR (t->>'unit_price')::numeric < 0 THEN
      RAISE EXCEPTION 'Each tier needs a starting quantity and a price of zero or more';
    END IF;
    INSERT INTO revenue.usage_tiers (tenant_id, addon_id, currency, from_quantity, unit_price)
    VALUES (p_tenant, p_addon, cur, (t->>'from_quantity')::numeric, (t->>'unit_price')::numeric);
  END LOOP;
  IF EXISTS (SELECT 1 FROM revenue.usage_tiers WHERE addon_id = p_addon AND currency = cur)
    AND NOT EXISTS (SELECT 1 FROM revenue.usage_tiers WHERE addon_id = p_addon AND currency = cur AND from_quantity = 0) THEN
    RAISE EXCEPTION 'The first tier must start at 0';
  END IF;
END;
$$;

-- =====================================================================================
-- 3. Contracts (CLM)
-- =====================================================================================

CREATE TABLE revenue.clauses (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 160),
  category TEXT NOT NULL DEFAULT 'General' CHECK (length(btrim(category)) BETWEEN 1 AND 60),
  body TEXT NOT NULL CHECK (length(body) BETWEEN 1 AND 20000),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, title)
);

CREATE TABLE revenue.contract_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 160),
  kind TEXT NOT NULL DEFAULT 'customer' CHECK (kind IN ('customer', 'vendor', 'nda', 'partner', 'employment', 'other')),
  intro TEXT NOT NULL DEFAULT '' CHECK (length(intro) <= 20000),
  clause_ids UUID[] NOT NULL DEFAULT '{}',
  variables JSONB NOT NULL DEFAULT '[]' CHECK (jsonb_typeof(variables) = 'array'),
  term_months INT CHECK (term_months BETWEEN 1 AND 240),
  notice_days INT NOT NULL DEFAULT 30 CHECK (notice_days BETWEEN 0 AND 730),
  auto_renew BOOLEAN NOT NULL DEFAULT false,
  renewal_months INT NOT NULL DEFAULT 12 CHECK (renewal_months BETWEEN 1 AND 120),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

CREATE TABLE revenue.contracts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  kind TEXT NOT NULL DEFAULT 'customer' CHECK (kind IN ('customer', 'vendor', 'nda', 'partner', 'employment', 'other')),
  customer_id UUID REFERENCES accounting.customers(id) ON DELETE SET NULL,
  vendor_id UUID REFERENCES accounting.vendors(id) ON DELETE SET NULL,
  deal_id UUID REFERENCES crm.deals(id) ON DELETE SET NULL,
  counterparty TEXT NOT NULL CHECK (length(btrim(counterparty)) BETWEEN 1 AND 200),
  template_id UUID REFERENCES revenue.contract_templates(id) ON DELETE SET NULL,
  variables JSONB NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(variables) = 'object'),
  body TEXT NOT NULL DEFAULT '' CHECK (length(body) <= 200000),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'in_review', 'approved', 'out_for_signature', 'active', 'expired', 'terminated')),
  value NUMERIC(14,2) CHECK (value >= 0),
  currency TEXT CHECK (currency ~ '^[A-Z]{3}$'),
  start_date DATE,
  end_date DATE,
  notice_days INT NOT NULL DEFAULT 30 CHECK (notice_days BETWEEN 0 AND 730),
  auto_renew BOOLEAN NOT NULL DEFAULT false,
  renewal_months INT NOT NULL DEFAULT 12 CHECK (renewal_months BETWEEN 1 AND 120),
  alert_days INT NOT NULL DEFAULT 30 CHECK (alert_days BETWEEN 1 AND 365),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  sign_request_id UUID REFERENCES docs.sign_requests(id) ON DELETE SET NULL,
  signed_at TIMESTAMPTZ,
  terminated_on DATE,
  termination_note TEXT CHECK (length(termination_note) <= 1000),
  version INT NOT NULL DEFAULT 1,
  renewed_count INT NOT NULL DEFAULT 0,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number),
  CHECK (end_date IS NULL OR start_date IS NULL OR end_date >= start_date)
);
CREATE INDEX idx_revenue_contracts_dates ON revenue.contracts (tenant_id, end_date) WHERE status IN ('active', 'approved', 'out_for_signature');
ALTER TABLE revenue.revenue_contracts ADD CONSTRAINT revenue_contracts_contract_fkey
  FOREIGN KEY (contract_id) REFERENCES revenue.contracts(id) ON DELETE SET NULL;

CREATE TABLE revenue.contract_versions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contract_id UUID NOT NULL REFERENCES revenue.contracts(id) ON DELETE CASCADE,
  version INT NOT NULL,
  title TEXT NOT NULL,
  body TEXT NOT NULL,
  variables JSONB NOT NULL DEFAULT '{}',
  note TEXT CHECK (length(note) <= 500),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (contract_id, version)
);

CREATE TABLE revenue.contract_approvals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contract_id UUID NOT NULL REFERENCES revenue.contracts(id) ON DELETE CASCADE,
  round INT NOT NULL,
  position INT NOT NULL,
  approver_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'waiting' CHECK (status IN ('waiting', 'pending', 'approved', 'rejected', 'skipped')),
  note TEXT CHECK (length(note) <= 1000),
  decided_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  decided_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_revenue_contract_approvals ON revenue.contract_approvals (contract_id, round, position);

CREATE TABLE revenue.contract_obligations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contract_id UUID NOT NULL REFERENCES revenue.contracts(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 300),
  party TEXT NOT NULL DEFAULT 'us' CHECK (party IN ('us', 'them')),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  due_date DATE NOT NULL,
  repeat TEXT NOT NULL DEFAULT 'none' CHECK (repeat IN ('none', 'monthly', 'quarterly', 'yearly')),
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'done')),
  done_at TIMESTAMPTZ,
  notes TEXT CHECK (length(notes) <= 1000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_revenue_contract_obligations_due ON revenue.contract_obligations (tenant_id, due_date) WHERE status = 'open';

CREATE TABLE revenue.contract_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contract_id UUID NOT NULL REFERENCES revenue.contracts(id) ON DELETE CASCADE,
  kind TEXT NOT NULL,
  detail TEXT,
  actor UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_revenue_contract_events ON revenue.contract_events (contract_id, created_at);

CREATE FUNCTION revenue.contract_event(p_contract UUID, p_kind TEXT, p_detail TEXT)
RETURNS VOID LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO revenue.contract_events (tenant_id, contract_id, kind, detail, actor)
  SELECT tenant_id, id, p_kind, left(p_detail, 1000), auth.uid() FROM revenue.contracts WHERE id = p_contract;
$$;

CREATE FUNCTION revenue.contract_label(p_number INT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$ SELECT 'C-' || lpad(p_number::text, 4, '0') $$;

-- Fills {{key}} placeholders; unknown ones stay so they can be spotted
CREATE FUNCTION revenue.fill(p_text TEXT, p_vars JSONB)
RETURNS TEXT LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE
  result TEXT := coalesce(p_text, '');
  k TEXT;
  v TEXT;
BEGIN
  FOR k, v IN SELECT key, value FROM jsonb_each_text(coalesce(p_vars, '{}')) LOOP
    IF v IS NOT NULL AND btrim(v) <> '' THEN
      result := replace(result, '{{' || k || '}}', v);
    END IF;
  END LOOP;
  RETURN result;
END;
$$;

-- The standard variables every template can use, from the contract's own fields
CREATE FUNCTION revenue.standard_vars(p_tenant UUID, p_data JSONB)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_strip_nulls(jsonb_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'counterparty', nullif(btrim(coalesce(p_data->>'counterparty', '')), ''),
    'start_date', to_char(nullif(p_data->>'start_date', '')::date, 'FMDD FMMonth YYYY'),
    'end_date', to_char(nullif(p_data->>'end_date', '')::date, 'FMDD FMMonth YYYY'),
    'value', CASE WHEN nullif(p_data->>'value', '') IS NOT NULL
      THEN revenue.money_text((p_data->>'value')::numeric, coalesce(nullif(p_data->>'currency', ''), accounting.base_currency(p_tenant))) END,
    'notice_days', nullif(p_data->>'notice_days', ''),
    'renewal_months', nullif(p_data->>'renewal_months', '')));
$$;

CREATE FUNCTION revenue.render_template(p_tenant UUID, p_template UUID, p_data JSONB)
RETURNS TEXT LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t revenue.contract_templates;
  body TEXT;
BEGIN
  SELECT * INTO t FROM revenue.contract_templates WHERE id = p_template AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Template not found'; END IF;
  SELECT btrim(t.intro) || coalesce(E'\n\n' || string_agg(x.n || '. ' || c.title || E'\n' || c.body, E'\n\n' ORDER BY x.n), '')
    INTO body
  FROM unnest(t.clause_ids) WITH ORDINALITY AS x(id, n)
  JOIN revenue.clauses c ON c.id = x.id AND c.tenant_id = p_tenant;
  RETURN revenue.fill(body, coalesce(p_data->'variables', '{}') || revenue.standard_vars(p_tenant, p_data));
END;
$$;

CREATE FUNCTION revenue.missing_vars(p_body TEXT)
RETURNS TEXT[] LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT coalesce(array_agg(DISTINCT m[1]), '{}') FROM regexp_matches(coalesce(p_body, ''), '\{\{\s*([A-Za-z0-9_]+)\s*\}\}', 'g') m;
$$;

CREATE FUNCTION revenue.save_clause(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  new_id UUID := p_id;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(btrim(coalesce(p_data->>'title', ''))) = 0 THEN RAISE EXCEPTION 'Give the clause a title'; END IF;
  IF length(btrim(coalesce(p_data->>'body', ''))) = 0 THEN RAISE EXCEPTION 'Write the clause text'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO revenue.clauses (tenant_id, title, category, body, is_active)
    VALUES (p_tenant, btrim(p_data->>'title'), coalesce(nullif(btrim(p_data->>'category'), ''), 'General'), btrim(p_data->>'body'),
      coalesce((p_data->>'is_active')::boolean, true))
    RETURNING id INTO new_id;
  ELSE
    UPDATE revenue.clauses SET title = btrim(p_data->>'title'), category = coalesce(nullif(btrim(p_data->>'category'), ''), 'General'),
      body = btrim(p_data->>'body'), is_active = coalesce((p_data->>'is_active')::boolean, true), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Clause not found'; END IF;
  END IF;
  RETURN new_id;
END;
$$;

CREATE FUNCTION revenue.save_contract_template(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_clauses UUID[] := coalesce((SELECT array_agg(x::uuid ORDER BY n) FROM jsonb_array_elements_text(coalesce(p_data->'clause_ids', '[]')) WITH ORDINALITY AS e(x, n)), '{}');
  v_vars JSONB := coalesce(p_data->'variables', '[]');
  new_id UUID := p_id;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(btrim(coalesce(p_data->>'name', ''))) = 0 THEN RAISE EXCEPTION 'Give the template a name'; END IF;
  IF coalesce(p_data->>'kind', 'customer') NOT IN ('customer', 'vendor', 'nda', 'partner', 'employment', 'other') THEN RAISE EXCEPTION 'Choose the kind of contract'; END IF;
  IF jsonb_typeof(v_vars) <> 'array' THEN RAISE EXCEPTION 'Variables must be a list'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_vars) v WHERE coalesce(v->>'key', '') !~ '^[A-Za-z0-9_]{1,40}$') THEN
    RAISE EXCEPTION 'Variable names can use letters, numbers and underscores only';
  END IF;
  IF (SELECT count(*) FROM revenue.clauses WHERE id = ANY (v_clauses) AND tenant_id = p_tenant) <> (SELECT count(DISTINCT x) FROM unnest(v_clauses) x) THEN
    RAISE EXCEPTION 'Clause not found';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO revenue.contract_templates (tenant_id, name, kind, intro, clause_ids, variables, term_months, notice_days, auto_renew, renewal_months, is_active)
    VALUES (p_tenant, btrim(p_data->>'name'), coalesce(p_data->>'kind', 'customer'), coalesce(p_data->>'intro', ''), v_clauses, v_vars,
      nullif(p_data->>'term_months', '')::int, coalesce(nullif(p_data->>'notice_days', '')::int, 30), coalesce((p_data->>'auto_renew')::boolean, false),
      coalesce(nullif(p_data->>'renewal_months', '')::int, 12), coalesce((p_data->>'is_active')::boolean, true))
    RETURNING id INTO new_id;
  ELSE
    UPDATE revenue.contract_templates SET name = btrim(p_data->>'name'), kind = coalesce(p_data->>'kind', 'customer'), intro = coalesce(p_data->>'intro', ''),
      clause_ids = v_clauses, variables = v_vars, term_months = nullif(p_data->>'term_months', '')::int,
      notice_days = coalesce(nullif(p_data->>'notice_days', '')::int, 30), auto_renew = coalesce((p_data->>'auto_renew')::boolean, false),
      renewal_months = coalesce(nullif(p_data->>'renewal_months', '')::int, 12), is_active = coalesce((p_data->>'is_active')::boolean, true), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Template not found'; END IF;
  END IF;
  RETURN new_id;
END;
$$;

CREATE FUNCTION revenue.preview_template(p_tenant UUID, p_template UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  body TEXT;
BEGIN
  PERFORM revenue.require_reader(p_tenant);
  body := revenue.render_template(p_tenant, p_template, p_data);
  RETURN json_build_object('body', body, 'missing', revenue.missing_vars(body));
END;
$$;

-- Creates or changes a contract. From a template the text is filled in; after that it is edited
-- directly. Every change to the text or title while in draft is kept as a version.
CREATE FUNCTION revenue.save_contract(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c revenue.contracts;
  t revenue.contract_templates;
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'customer');
  v_customer UUID := nullif(p_data->>'customer_id', '')::uuid;
  v_vendor UUID := nullif(p_data->>'vendor_id', '')::uuid;
  v_deal UUID := nullif(p_data->>'deal_id', '')::uuid;
  v_template UUID := nullif(p_data->>'template_id', '')::uuid;
  v_party TEXT := btrim(coalesce(p_data->>'counterparty', ''));
  v_start DATE := nullif(p_data->>'start_date', '')::date;
  v_end DATE := nullif(p_data->>'end_date', '')::date;
  v_body TEXT;
  v_owner UUID := coalesce(nullif(p_data->>'owner_id', '')::uuid, auth.uid());
  new_id UUID := p_id;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_title = '' THEN RAISE EXCEPTION 'Give the contract a title'; END IF;
  IF v_kind NOT IN ('customer', 'vendor', 'nda', 'partner', 'employment', 'other') THEN RAISE EXCEPTION 'Choose the kind of contract'; END IF;
  IF v_customer IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = v_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer not found'; END IF;
  IF v_vendor IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = v_vendor AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Vendor not found'; END IF;
  IF v_deal IS NOT NULL AND NOT EXISTS (SELECT 1 FROM crm.deals WHERE id = v_deal AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Deal not found'; END IF;
  IF v_owner IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_owner) THEN RAISE EXCEPTION 'The owner must be on the team'; END IF;
  IF v_party = '' THEN
    v_party := coalesce((SELECT name FROM accounting.customers WHERE id = v_customer), (SELECT name FROM accounting.vendors WHERE id = v_vendor), '');
  END IF;
  IF v_party = '' THEN RAISE EXCEPTION 'Say who the contract is with'; END IF;
  IF v_end IS NOT NULL AND v_start IS NOT NULL AND v_end < v_start THEN RAISE EXCEPTION 'The end date can''t be before the start date'; END IF;

  IF p_id IS NULL THEN
    IF v_template IS NOT NULL THEN
      SELECT * INTO t FROM revenue.contract_templates WHERE id = v_template AND tenant_id = p_tenant;
      IF NOT FOUND THEN RAISE EXCEPTION 'Template not found'; END IF;
      IF v_end IS NULL AND v_start IS NOT NULL AND t.term_months IS NOT NULL THEN
        v_end := (v_start + make_interval(months => t.term_months) - interval '1 day')::date;
      END IF;
      v_body := revenue.render_template(p_tenant, v_template, p_data || jsonb_build_object('counterparty', v_party, 'end_date', v_end,
        'notice_days', coalesce(nullif(p_data->>'notice_days', ''), t.notice_days::text),
        'renewal_months', coalesce(nullif(p_data->>'renewal_months', ''), t.renewal_months::text)));
    ELSE
      v_body := coalesce(p_data->>'body', '');
    END IF;
    INSERT INTO revenue.contracts (tenant_id, number, title, kind, customer_id, vendor_id, deal_id, counterparty, template_id, variables, body,
      value, currency, start_date, end_date, notice_days, auto_renew, renewal_months, alert_days, owner_id, created_by)
    VALUES (p_tenant, revenue.next_number(p_tenant, 'contracts'), v_title, v_kind, v_customer, v_vendor, v_deal, v_party, v_template,
      coalesce(p_data->'variables', '{}'), v_body, nullif(p_data->>'value', '')::numeric,
      CASE WHEN nullif(p_data->>'value', '') IS NOT NULL THEN upper(coalesce(nullif(p_data->>'currency', ''), accounting.base_currency(p_tenant))) END,
      v_start, v_end, coalesce(nullif(p_data->>'notice_days', '')::int, t.notice_days, 30),
      coalesce((p_data->>'auto_renew')::boolean, t.auto_renew, false), coalesce(nullif(p_data->>'renewal_months', '')::int, t.renewal_months, 12),
      coalesce(nullif(p_data->>'alert_days', '')::int, 30), v_owner, auth.uid())
    RETURNING id INTO new_id;
    INSERT INTO revenue.contract_versions (tenant_id, contract_id, version, title, body, variables, note, created_by)
    VALUES (p_tenant, new_id, 1, v_title, v_body, coalesce(p_data->'variables', '{}'), CASE WHEN v_template IS NOT NULL THEN 'From template ' || t.name ELSE 'First draft' END, auth.uid());
    PERFORM revenue.contract_event(new_id, 'created', CASE WHEN v_template IS NOT NULL THEN 'From template ' || t.name ELSE 'Started from a blank page' END);
  ELSE
    SELECT * INTO c FROM revenue.contracts WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Contract not found'; END IF;
    v_body := coalesce(p_data->>'body', c.body);
    IF c.status <> 'draft' AND (v_body IS DISTINCT FROM c.body OR v_title IS DISTINCT FROM c.title) THEN
      RAISE EXCEPTION 'The wording can only change in draft. Move it back to draft first.';
    END IF;
    UPDATE revenue.contracts SET title = v_title, kind = v_kind, customer_id = v_customer, vendor_id = v_vendor, deal_id = v_deal,
      counterparty = v_party, body = v_body, variables = coalesce(p_data->'variables', variables),
      value = nullif(p_data->>'value', '')::numeric,
      currency = CASE WHEN nullif(p_data->>'value', '') IS NOT NULL THEN upper(coalesce(nullif(p_data->>'currency', ''), c.currency, accounting.base_currency(p_tenant))) END,
      start_date = v_start, end_date = v_end, notice_days = coalesce(nullif(p_data->>'notice_days', '')::int, notice_days),
      auto_renew = coalesce((p_data->>'auto_renew')::boolean, auto_renew), renewal_months = coalesce(nullif(p_data->>'renewal_months', '')::int, renewal_months),
      alert_days = coalesce(nullif(p_data->>'alert_days', '')::int, alert_days), owner_id = v_owner,
      version = CASE WHEN v_body IS DISTINCT FROM c.body OR v_title IS DISTINCT FROM c.title THEN version + 1 ELSE version END, updated_at = now()
    WHERE id = p_id RETURNING * INTO c;
    IF c.version > (SELECT coalesce(max(version), 0) FROM revenue.contract_versions WHERE contract_id = p_id) THEN
      INSERT INTO revenue.contract_versions (tenant_id, contract_id, version, title, body, variables, note, created_by)
      VALUES (p_tenant, p_id, c.version, c.title, c.body, c.variables, nullif(btrim(coalesce(p_data->>'version_note', '')), ''), auth.uid());
      PERFORM revenue.contract_event(p_id, 'edited', 'Version ' || c.version || coalesce(': ' || nullif(btrim(coalesce(p_data->>'version_note', '')), ''), ''));
    END IF;
  END IF;
  RETURN new_id;
END;
$$;

CREATE FUNCTION revenue.restore_contract_version(p_tenant UUID, p_id UUID, p_version INT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v revenue.contract_versions;
  c revenue.contracts;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM revenue.contracts WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Contract not found'; END IF;
  IF c.status <> 'draft' THEN RAISE EXCEPTION 'Move the contract back to draft first'; END IF;
  SELECT * INTO v FROM revenue.contract_versions WHERE contract_id = p_id AND version = p_version;
  IF NOT FOUND THEN RAISE EXCEPTION 'Version not found'; END IF;
  UPDATE revenue.contracts SET title = v.title, body = v.body, variables = v.variables, version = version + 1, updated_at = now() WHERE id = p_id;
  INSERT INTO revenue.contract_versions (tenant_id, contract_id, version, title, body, variables, note, created_by)
  VALUES (p_tenant, p_id, c.version + 1, v.title, v.body, v.variables, 'Restored version ' || p_version, auth.uid());
  PERFORM revenue.contract_event(p_id, 'edited', 'Restored version ' || p_version);
END;
$$;

-- Sends a draft for approval, by named people in order, or by any owner or admin
CREATE FUNCTION revenue.submit_contract(p_tenant UUID, p_id UUID, p_approvers UUID[])
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c revenue.contracts;
  rnd INT;
  first_user UUID[];
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM revenue.contracts WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Contract not found'; END IF;
  IF c.status <> 'draft' THEN RAISE EXCEPTION 'Only drafts can be sent for approval'; END IF;
  IF length(btrim(c.body)) = 0 THEN RAISE EXCEPTION 'Write the contract before sending it for approval'; END IF;
  IF cardinality(revenue.missing_vars(c.body)) > 0 THEN
    RAISE EXCEPTION 'Fill in % first', array_to_string(revenue.missing_vars(c.body), ', ');
  END IF;
  IF EXISTS (SELECT 1 FROM unnest(coalesce(p_approvers, '{}')) a WHERE NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = a)) THEN
    RAISE EXCEPTION 'Approvers must be on the team';
  END IF;
  rnd := coalesce((SELECT max(round) FROM revenue.contract_approvals WHERE contract_id = p_id), 0) + 1;
  IF cardinality(coalesce(p_approvers, '{}')) = 0 THEN
    INSERT INTO revenue.contract_approvals (tenant_id, contract_id, round, position, approver_id, status) VALUES (p_tenant, p_id, rnd, 1, NULL, 'pending');
    first_user := revenue.manager_ids(p_tenant, false);
  ELSE
    INSERT INTO revenue.contract_approvals (tenant_id, contract_id, round, position, approver_id, status)
    SELECT p_tenant, p_id, rnd, n, a, CASE WHEN n = 1 THEN 'pending' ELSE 'waiting' END FROM unnest(p_approvers) WITH ORDINALITY AS x(a, n);
    first_user := ARRAY[p_approvers[1]];
  END IF;
  UPDATE revenue.contracts SET status = 'in_review', updated_at = now() WHERE id = p_id;
  PERFORM revenue.contract_event(p_id, 'submitted', 'Sent for approval, version ' || c.version);
  PERFORM revenue.notify(p_tenant, first_user, 'Contract to approve: ' || c.title, revenue.contract_label(c.number) || ' with ' || c.counterparty,
    '/saas/docs/contracts/' || c.id, 'contract-approval:' || c.id || ':' || rnd || ':1');
END;
$$;

CREATE FUNCTION revenue.decide_contract(p_tenant UUID, p_id UUID, p_approve BOOLEAN, p_note TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c revenue.contracts;
  step revenue.contract_approvals;
  nxt revenue.contract_approvals;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM revenue.contracts WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Contract not found'; END IF;
  IF c.status <> 'in_review' THEN RAISE EXCEPTION 'This contract isn''t waiting for approval'; END IF;
  SELECT * INTO step FROM revenue.contract_approvals WHERE contract_id = p_id AND status = 'pending' ORDER BY round DESC, position LIMIT 1 FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'This contract isn''t waiting for approval'; END IF;
  IF step.approver_id IS NULL THEN
    IF coalesce(revenue.my_role(p_tenant), '') NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'An owner or admin needs to approve this'; END IF;
  ELSIF step.approver_id <> auth.uid() THEN
    RAISE EXCEPTION 'It''s someone else''s turn to approve this';
  END IF;
  IF NOT p_approve AND length(btrim(coalesce(p_note, ''))) = 0 THEN RAISE EXCEPTION 'Say what needs to change'; END IF;
  UPDATE revenue.contract_approvals SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END, note = nullif(btrim(coalesce(p_note, '')), ''),
    decided_by = auth.uid(), decided_at = now() WHERE id = step.id;
  IF NOT p_approve THEN
    UPDATE revenue.contract_approvals SET status = 'skipped' WHERE contract_id = p_id AND round = step.round AND status = 'waiting';
    UPDATE revenue.contracts SET status = 'draft', updated_at = now() WHERE id = p_id;
    PERFORM revenue.contract_event(p_id, 'rejected', p_note);
    PERFORM revenue.notify(p_tenant, ARRAY[coalesce(c.owner_id, c.created_by)], 'Changes asked for: ' || c.title, p_note,
      '/saas/docs/contracts/' || c.id, 'contract-rejected:' || step.id);
    RETURN;
  END IF;
  PERFORM revenue.contract_event(p_id, 'approved', coalesce(nullif(btrim(coalesce(p_note, '')), ''), 'Approved step ' || step.position));
  SELECT * INTO nxt FROM revenue.contract_approvals WHERE contract_id = p_id AND round = step.round AND status = 'waiting' ORDER BY position LIMIT 1;
  IF FOUND THEN
    UPDATE revenue.contract_approvals SET status = 'pending' WHERE id = nxt.id;
    PERFORM revenue.notify(p_tenant, ARRAY[nxt.approver_id], 'Contract to approve: ' || c.title, revenue.contract_label(c.number) || ' with ' || c.counterparty,
      '/saas/docs/contracts/' || c.id, 'contract-approval:' || c.id || ':' || nxt.round || ':' || nxt.position);
  ELSE
    UPDATE revenue.contracts SET status = 'approved', updated_at = now() WHERE id = p_id;
    PERFORM revenue.notify(p_tenant, ARRAY[coalesce(c.owner_id, c.created_by)], 'Contract approved: ' || c.title, 'Ready to send for signature',
      '/saas/docs/contracts/' || c.id, 'contract-approved:' || c.id || ':' || step.round);
  END IF;
END;
$$;

-- Moves a contract along: back to draft, signature request linked, signed on paper, terminated
CREATE FUNCTION revenue.set_contract_status(p_tenant UUID, p_id UUID, p_action TEXT, p_data JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c revenue.contracts;
  req docs.sign_requests;
  d DATE;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM revenue.contracts WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Contract not found'; END IF;
  IF p_action = 'draft' THEN
    IF c.status NOT IN ('in_review', 'approved', 'out_for_signature') THEN RAISE EXCEPTION 'Only contracts not yet signed can go back to draft'; END IF;
    UPDATE revenue.contract_approvals SET status = 'skipped' WHERE contract_id = p_id AND status IN ('pending', 'waiting');
    UPDATE revenue.contracts SET status = 'draft', sign_request_id = NULL, updated_at = now() WHERE id = p_id;
    PERFORM revenue.contract_event(p_id, 'draft', coalesce(nullif(btrim(coalesce(p_data->>'note', '')), ''), 'Back to draft'));
  ELSIF p_action = 'link_signature' THEN
    IF c.status NOT IN ('approved', 'out_for_signature') THEN RAISE EXCEPTION 'Approve the contract before sending it for signature'; END IF;
    SELECT * INTO req FROM docs.sign_requests WHERE id = nullif(p_data->>'sign_request_id', '')::uuid AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Signing request not found'; END IF;
    IF req.status IN ('declined', 'cancelled') THEN RAISE EXCEPTION 'That signing request was %', req.status; END IF;
    UPDATE revenue.contracts SET status = CASE WHEN req.status = 'completed' THEN 'active' ELSE 'out_for_signature' END,
      sign_request_id = req.id, signed_at = CASE WHEN req.status = 'completed' THEN coalesce(req.completed_at, now()) END, updated_at = now()
    WHERE id = p_id;
    PERFORM revenue.contract_event(p_id, 'signature', 'Signing request "' || req.title || '" linked');
  ELSIF p_action = 'signed' THEN
    IF c.status NOT IN ('approved', 'out_for_signature') THEN RAISE EXCEPTION 'Approve the contract first'; END IF;
    d := coalesce(nullif(p_data->>'date', '')::date, current_date);
    UPDATE revenue.contracts SET status = 'active', signed_at = d::timestamptz, start_date = coalesce(start_date, d), updated_at = now() WHERE id = p_id;
    PERFORM revenue.contract_event(p_id, 'signed', 'Marked signed on ' || to_char(d, 'FMDD Mon YYYY'));
  ELSIF p_action = 'terminate' THEN
    IF c.status <> 'active' THEN RAISE EXCEPTION 'Only active contracts can be ended'; END IF;
    d := coalesce(nullif(p_data->>'date', '')::date, current_date);
    UPDATE revenue.contracts SET status = 'terminated', terminated_on = d, auto_renew = false,
      termination_note = nullif(btrim(coalesce(p_data->>'note', '')), ''), updated_at = now() WHERE id = p_id;
    PERFORM revenue.contract_event(p_id, 'terminated', 'Ended on ' || to_char(d, 'FMDD Mon YYYY') || coalesce('. ' || nullif(btrim(coalesce(p_data->>'note', '')), ''), ''));
  ELSIF p_action = 'renew' THEN
    IF c.status NOT IN ('active', 'expired') OR c.end_date IS NULL THEN RAISE EXCEPTION 'Only contracts with an end date can be renewed'; END IF;
    UPDATE revenue.contracts SET status = 'active', end_date = (greatest(c.end_date, current_date - 1) + make_interval(months => c.renewal_months))::date,
      renewed_count = renewed_count + 1, updated_at = now() WHERE id = p_id RETURNING * INTO c;
    PERFORM revenue.contract_event(p_id, 'renewed', 'Renewed to ' || to_char(c.end_date, 'FMDD Mon YYYY'));
  ELSE
    RAISE EXCEPTION 'Unknown action';
  END IF;
END;
$$;

-- When the signing request is completed in Documents, the contract becomes active
CREATE FUNCTION revenue.sync_signature()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c RECORD;
BEGIN
  FOR c IN SELECT id FROM revenue.contracts WHERE sign_request_id = NEW.id AND status = 'out_for_signature' LOOP
    IF NEW.status = 'completed' THEN
      UPDATE revenue.contracts SET status = 'active', signed_at = coalesce(NEW.completed_at, now()),
        start_date = coalesce(start_date, coalesce(NEW.completed_at, now())::date), updated_at = now() WHERE id = c.id;
      INSERT INTO revenue.contract_events (tenant_id, contract_id, kind, detail) VALUES (NEW.tenant_id, c.id, 'signed', 'Signed by everyone through e-sign');
    ELSIF NEW.status IN ('declined', 'cancelled') THEN
      UPDATE revenue.contracts SET status = 'approved', updated_at = now() WHERE id = c.id;
      INSERT INTO revenue.contract_events (tenant_id, contract_id, kind, detail) VALUES (NEW.tenant_id, c.id, 'signature', 'The signing request was ' || NEW.status);
    END IF;
  END LOOP;
  RETURN NULL;
END;
$$;
CREATE TRIGGER revenue_sync_signature AFTER UPDATE OF status ON docs.sign_requests
  FOR EACH ROW WHEN (NEW.status IS DISTINCT FROM OLD.status AND NEW.status IN ('completed', 'declined', 'cancelled'))
  EXECUTE FUNCTION revenue.sync_signature();

CREATE FUNCTION revenue.save_contract_obligation(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_contract UUID := nullif(p_data->>'contract_id', '')::uuid;
  v_owner UUID := nullif(p_data->>'owner_id', '')::uuid;
  new_id UUID := p_id;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM revenue.contracts WHERE id = v_contract AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Contract not found'; END IF;
  IF length(btrim(coalesce(p_data->>'title', ''))) = 0 THEN RAISE EXCEPTION 'Say what has to be done'; END IF;
  IF nullif(p_data->>'due_date', '') IS NULL THEN RAISE EXCEPTION 'Choose when it is due'; END IF;
  IF coalesce(p_data->>'repeat', 'none') NOT IN ('none', 'monthly', 'quarterly', 'yearly') THEN RAISE EXCEPTION 'Choose how often it repeats'; END IF;
  IF v_owner IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_owner) THEN RAISE EXCEPTION 'The owner must be on the team'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO revenue.contract_obligations (tenant_id, contract_id, title, party, owner_id, due_date, repeat, notes)
    VALUES (p_tenant, v_contract, btrim(p_data->>'title'), coalesce(nullif(p_data->>'party', ''), 'us'), v_owner, (p_data->>'due_date')::date,
      coalesce(p_data->>'repeat', 'none'), nullif(btrim(coalesce(p_data->>'notes', '')), ''))
    RETURNING id INTO new_id;
  ELSE
    UPDATE revenue.contract_obligations SET title = btrim(p_data->>'title'), party = coalesce(nullif(p_data->>'party', ''), 'us'), owner_id = v_owner,
      due_date = (p_data->>'due_date')::date, repeat = coalesce(p_data->>'repeat', 'none'), notes = nullif(btrim(coalesce(p_data->>'notes', '')), '')
    WHERE id = p_id AND tenant_id = p_tenant AND contract_id = v_contract;
    IF NOT FOUND THEN RAISE EXCEPTION 'Obligation not found'; END IF;
  END IF;
  RETURN new_id;
END;
$$;

-- Done; a repeating obligation gets its next due date
CREATE FUNCTION revenue.complete_contract_obligation(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  o revenue.contract_obligations;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO o FROM revenue.contract_obligations WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Obligation not found'; END IF;
  IF o.status = 'done' THEN RAISE EXCEPTION 'This is already done'; END IF;
  UPDATE revenue.contract_obligations SET status = 'done', done_at = now() WHERE id = p_id;
  IF o.repeat <> 'none' THEN
    INSERT INTO revenue.contract_obligations (tenant_id, contract_id, title, party, owner_id, due_date, repeat, notes)
    VALUES (o.tenant_id, o.contract_id, o.title, o.party, o.owner_id,
      (o.due_date + CASE o.repeat WHEN 'monthly' THEN interval '1 month' WHEN 'quarterly' THEN interval '3 months' ELSE interval '1 year' END)::date,
      o.repeat, o.notes);
  END IF;
  PERFORM revenue.contract_event(o.contract_id, 'obligation', 'Done: ' || o.title);
END;
$$;

CREATE FUNCTION revenue.delete_contract_obligation(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM revenue.contract_obligations WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Obligation not found'; END IF;
END;
$$;

CREATE FUNCTION revenue.delete_contract(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM revenue.contracts WHERE id = p_id AND tenant_id = p_tenant AND status = 'draft';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only drafts can be deleted. End an active contract instead.'; END IF;
END;
$$;

-- The key dates of a contract: notice deadline, expiry or renewal
CREATE FUNCTION revenue.contract_key_dates(p_contract revenue.contracts)
RETURNS TABLE (kind TEXT, on_date DATE, label TEXT)
LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT 'notice'::text, p_contract.end_date - p_contract.notice_days,
    CASE WHEN p_contract.auto_renew THEN 'Last day to give notice before it renews' ELSE 'Last day to give notice' END
  WHERE p_contract.end_date IS NOT NULL AND p_contract.notice_days > 0
  UNION ALL
  SELECT CASE WHEN p_contract.auto_renew THEN 'renewal' ELSE 'expiry' END, p_contract.end_date,
    CASE WHEN p_contract.auto_renew THEN 'Renews for ' || p_contract.renewal_months || ' months' ELSE 'Ends' END
  WHERE p_contract.end_date IS NOT NULL;
$$;

CREATE FUNCTION revenue.clm_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM revenue.require_reader(p_tenant);
  RETURN json_build_object(
    'me', auth.uid(),
    'role', revenue.my_role(p_tenant),
    'base_currency', accounting.base_currency(p_tenant),
    'contracts', coalesce((SELECT json_agg(x ORDER BY x.number DESC) FROM (
      SELECT c.id, c.number, c.title, c.kind, c.counterparty, c.status, c.value, c.currency, c.start_date, c.end_date, c.auto_renew,
        c.notice_days, c.alert_days, c.version, c.owner_id, c.customer_id, c.vendor_id, c.deal_id,
        (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = c.owner_id) AS owner_name,
        (SELECT json_agg(json_build_object('kind', k.kind, 'on_date', k.on_date, 'label', k.label) ORDER BY k.on_date) FROM revenue.contract_key_dates(c) k) AS key_dates,
        (SELECT count(*) FROM revenue.contract_obligations o WHERE o.contract_id = c.id AND o.status = 'open') AS open_obligations,
        (SELECT min(o.due_date) FROM revenue.contract_obligations o WHERE o.contract_id = c.id AND o.status = 'open') AS next_obligation,
        EXISTS (SELECT 1 FROM revenue.contract_approvals a WHERE a.contract_id = c.id AND a.status = 'pending'
          AND (a.approver_id = auth.uid() OR (a.approver_id IS NULL AND revenue.my_role(p_tenant) IN ('owner', 'admin')))) AS my_turn
      FROM revenue.contracts c WHERE c.tenant_id = p_tenant) x), '[]'::json),
    'templates', coalesce((SELECT json_agg(json_build_object('id', t.id, 'name', t.name, 'kind', t.kind, 'intro', t.intro, 'clause_ids', t.clause_ids,
        'variables', t.variables, 'term_months', t.term_months, 'notice_days', t.notice_days, 'auto_renew', t.auto_renew,
        'renewal_months', t.renewal_months, 'is_active', t.is_active) ORDER BY t.name)
      FROM revenue.contract_templates t WHERE t.tenant_id = p_tenant), '[]'::json),
    'clauses', coalesce((SELECT json_agg(json_build_object('id', c.id, 'title', c.title, 'category', c.category, 'body', c.body, 'is_active', c.is_active,
        'used_in', (SELECT count(*) FROM revenue.contract_templates t WHERE c.id = ANY (t.clause_ids))) ORDER BY c.category, c.title)
      FROM revenue.clauses c WHERE c.tenant_id = p_tenant), '[]'::json),
    'members', coalesce((SELECT json_agg(json_build_object('id', m.user_id, 'role', m.role,
        'name', coalesce(u.raw_user_meta_data->>'full_name', u.email)) ORDER BY m.role, u.email)
      FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant), '[]'::json),
    'customers', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM accounting.customers WHERE tenant_id = p_tenant AND is_active), '[]'::json),
    'vendors', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM accounting.vendors WHERE tenant_id = p_tenant), '[]'::json),
    'deals', coalesce((SELECT json_agg(json_build_object('id', id, 'title', title) ORDER BY title) FROM crm.deals WHERE tenant_id = p_tenant), '[]'::json)
  );
END;
$$;

CREATE FUNCTION revenue.contract_detail(p_tenant UUID, p_id UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c revenue.contracts;
BEGIN
  PERFORM revenue.require_reader(p_tenant);
  SELECT * INTO c FROM revenue.contracts WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Contract not found'; END IF;
  RETURN json_build_object(
    'contract', row_to_json(c),
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'missing', revenue.missing_vars(c.body),
    'key_dates', (SELECT json_agg(json_build_object('kind', k.kind, 'on_date', k.on_date, 'label', k.label) ORDER BY k.on_date) FROM revenue.contract_key_dates(c) k),
    'customer', (SELECT name FROM accounting.customers WHERE id = c.customer_id),
    'vendor', (SELECT name FROM accounting.vendors WHERE id = c.vendor_id),
    'deal', (SELECT json_build_object('id', id, 'title', title) FROM crm.deals WHERE id = c.deal_id),
    'template', (SELECT name FROM revenue.contract_templates WHERE id = c.template_id),
    'owner_name', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = c.owner_id),
    'sign_request', (SELECT json_build_object('id', r.id, 'title', r.title, 'status', r.status, 'sent_at', r.sent_at, 'completed_at', r.completed_at,
      'signers', (SELECT json_agg(json_build_object('name', s.name, 'status', s.status) ORDER BY s.position) FROM docs.sign_signers s WHERE s.request_id = r.id))
      FROM docs.sign_requests r WHERE r.id = c.sign_request_id),
    'versions', coalesce((SELECT json_agg(json_build_object('version', v.version, 'title', v.title, 'body', v.body, 'note', v.note, 'created_at', v.created_at,
        'by', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = v.created_by)) ORDER BY v.version DESC)
      FROM revenue.contract_versions v WHERE v.contract_id = p_id), '[]'::json),
    'approvals', coalesce((SELECT json_agg(json_build_object('id', a.id, 'round', a.round, 'position', a.position, 'approver_id', a.approver_id,
        'approver', coalesce((SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = a.approver_id), 'Any owner or admin'),
        'status', a.status, 'note', a.note, 'decided_at', a.decided_at,
        'my_turn', a.status = 'pending' AND (a.approver_id = auth.uid() OR (a.approver_id IS NULL AND revenue.my_role(p_tenant) IN ('owner', 'admin'))))
        ORDER BY a.round DESC, a.position) FROM revenue.contract_approvals a WHERE a.contract_id = p_id), '[]'::json),
    'obligations', coalesce((SELECT json_agg(json_build_object('id', o.id, 'title', o.title, 'party', o.party, 'owner_id', o.owner_id,
        'owner', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = o.owner_id),
        'due_date', o.due_date, 'repeat', o.repeat, 'status', o.status, 'done_at', o.done_at, 'notes', o.notes) ORDER BY o.status DESC, o.due_date)
      FROM revenue.contract_obligations o WHERE o.contract_id = p_id), '[]'::json),
    'events', coalesce((SELECT json_agg(json_build_object('kind', e.kind, 'detail', e.detail, 'created_at', e.created_at,
        'by', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = e.actor)) ORDER BY e.created_at DESC)
      FROM revenue.contract_events e WHERE e.contract_id = p_id), '[]'::json),
    'revenue_contracts', coalesce((SELECT json_agg(json_build_object('id', r.id, 'number', r.number, 'name', r.name, 'status', r.status))
      FROM revenue.revenue_contracts r WHERE r.contract_id = p_id), '[]'::json)
  );
END;
$$;

-- Key dates and obligations between two dates, for the renewals calendar
CREATE FUNCTION revenue.contract_calendar(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM revenue.require_reader(p_tenant);
  IF p_to < p_from OR p_to - p_from > 800 THEN RAISE EXCEPTION 'Choose a range of up to two years'; END IF;
  RETURN coalesce((SELECT json_agg(x ORDER BY x.on_date, x.kind) FROM (
    SELECT c.id AS contract_id, c.number, c.title, c.counterparty, c.status, c.auto_renew, c.value, c.currency, k.kind, k.on_date, k.label
    FROM revenue.contracts c CROSS JOIN LATERAL revenue.contract_key_dates(c) k
    WHERE c.tenant_id = p_tenant AND c.status IN ('active', 'approved', 'out_for_signature') AND k.on_date BETWEEN p_from AND p_to
    UNION ALL
    SELECT c.id, c.number, o.title, c.counterparty, c.status, c.auto_renew, NULL, NULL, 'obligation', o.due_date,
      CASE WHEN o.party = 'us' THEN 'We owe' ELSE 'They owe' END
    FROM revenue.contract_obligations o JOIN revenue.contracts c ON c.id = o.contract_id
    WHERE o.tenant_id = p_tenant AND o.status = 'open' AND o.due_date BETWEEN p_from AND p_to) x), '[]'::json);
END;
$$;

-- pg_cron, every morning: renew or expire contracts past their end date, and alert owners
-- before key dates and obligations. Alerts are in-app only.
CREATE FUNCTION revenue.daily_contracts()
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c revenue.contracts;
  k RECORD;
  o RECORD;
  renewed INT := 0;
  expired INT := 0;
  alerts INT := 0;
  who UUID[];
  new_end DATE;
BEGIN
  FOR c IN SELECT * FROM revenue.contracts WHERE status = 'active' AND end_date < current_date FOR UPDATE LOOP
    IF c.auto_renew THEN
      new_end := c.end_date;
      WHILE new_end < current_date LOOP
        new_end := (new_end + make_interval(months => c.renewal_months))::date;
      END LOOP;
      UPDATE revenue.contracts SET end_date = new_end, renewed_count = renewed_count + 1, updated_at = now() WHERE id = c.id;
      INSERT INTO revenue.contract_events (tenant_id, contract_id, kind, detail) VALUES (c.tenant_id, c.id, 'renewed', 'Renewed automatically to ' || to_char(new_end, 'FMDD Mon YYYY'));
      renewed := renewed + 1;
    ELSE
      UPDATE revenue.contracts SET status = 'expired', updated_at = now() WHERE id = c.id;
      INSERT INTO revenue.contract_events (tenant_id, contract_id, kind, detail) VALUES (c.tenant_id, c.id, 'expired', 'Reached its end date');
      expired := expired + 1;
    END IF;
  END LOOP;

  FOR k IN
    SELECT x.*, d.kind AS date_kind, d.on_date, d.label FROM revenue.contracts x CROSS JOIN LATERAL revenue.contract_key_dates(x) d
    WHERE x.status = 'active' AND d.on_date BETWEEN current_date AND current_date + x.alert_days
  LOOP
    who := CASE WHEN k.owner_id IS NOT NULL THEN ARRAY[k.owner_id] ELSE revenue.manager_ids(k.tenant_id, false) END;
    PERFORM revenue.notify(k.tenant_id, who,
      CASE k.date_kind WHEN 'notice' THEN 'Notice deadline: ' WHEN 'renewal' THEN 'Renews soon: ' ELSE 'Ends soon: ' END || k.title,
      k.label || ' on ' || to_char(k.on_date, 'FMDD Mon YYYY') || ' (' || (k.on_date - current_date) || ' days). ' || revenue.contract_label(k.number) || ' with ' || k.counterparty,
      '/saas/docs/contracts/' || k.id, 'contract-date:' || k.id || ':' || k.date_kind || ':' || k.on_date);
    alerts := alerts + 1;
  END LOOP;

  FOR o IN
    SELECT ob.*, k2.title AS contract_title, k2.number, k2.owner_id AS contract_owner FROM revenue.contract_obligations ob
    JOIN revenue.contracts k2 ON k2.id = ob.contract_id
    WHERE ob.status = 'open' AND k2.status IN ('active', 'approved', 'out_for_signature') AND ob.due_date <= current_date + 7
  LOOP
    who := CASE WHEN coalesce(o.owner_id, o.contract_owner) IS NOT NULL THEN ARRAY[coalesce(o.owner_id, o.contract_owner)] ELSE revenue.manager_ids(o.tenant_id, false) END;
    PERFORM revenue.notify(o.tenant_id, who,
      CASE WHEN o.due_date < current_date THEN 'Overdue: ' ELSE 'Due soon: ' END || o.title,
      'Due ' || to_char(o.due_date, 'FMDD Mon YYYY') || ' under ' || revenue.contract_label(o.number) || ', ' || o.contract_title,
      '/saas/docs/contracts/' || o.contract_id, 'contract-obligation:' || o.id || ':' || CASE WHEN o.due_date < current_date THEN 'late' ELSE 'soon' END);
    alerts := alerts + 1;
  END LOOP;
  RETURN json_build_object('renewed', renewed, 'expired', expired, 'alerts', alerts);
END;
$$;

-- =====================================================================================
-- 4. Travel
-- =====================================================================================

CREATE TABLE revenue.travel_policies (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  advance_days INT NOT NULL DEFAULT 14 CHECK (advance_days BETWEEN 0 AND 180),
  short_class TEXT NOT NULL DEFAULT 'economy' CHECK (short_class IN ('economy', 'premium_economy', 'business', 'first')),
  long_class TEXT NOT NULL DEFAULT 'premium_economy' CHECK (long_class IN ('economy', 'premium_economy', 'business', 'first')),
  long_haul_hours NUMERIC(4,1) NOT NULL DEFAULT 6 CHECK (long_haul_hours BETWEEN 1 AND 24),
  hotel_cap_1 NUMERIC(10,2) NOT NULL DEFAULT 300 CHECK (hotel_cap_1 >= 0),
  hotel_cap_2 NUMERIC(10,2) NOT NULL DEFAULT 200 CHECK (hotel_cap_2 >= 0),
  hotel_cap_3 NUMERIC(10,2) NOT NULL DEFAULT 140 CHECK (hotel_cap_3 >= 0),
  default_tier INT NOT NULL DEFAULT 2 CHECK (default_tier BETWEEN 1 AND 3),
  travel_day_percent INT NOT NULL DEFAULT 75 CHECK (travel_day_percent BETWEEN 0 AND 100),
  notes TEXT CHECK (length(notes) <= 2000),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE revenue.travel_city_tiers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  city TEXT NOT NULL CHECK (length(btrim(city)) BETWEEN 1 AND 100),
  country TEXT NOT NULL CHECK (country ~ '^[A-Z]{2}$'),
  tier INT NOT NULL CHECK (tier BETWEEN 1 AND 3)
);
CREATE UNIQUE INDEX uq_revenue_city_tier ON revenue.travel_city_tiers (tenant_id, lower(city), country);

CREATE TABLE revenue.travel_per_diems (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  country TEXT NOT NULL CHECK (country ~ '^[A-Z]{2}$'),
  country_name TEXT NOT NULL CHECK (length(btrim(country_name)) BETWEEN 1 AND 100),
  city TEXT CHECK (length(btrim(city)) BETWEEN 1 AND 100),
  daily_rate NUMERIC(10,2) NOT NULL CHECK (daily_rate >= 0)
);
CREATE UNIQUE INDEX uq_revenue_per_diem ON revenue.travel_per_diems (tenant_id, country, lower(coalesce(city, '')));

CREATE TABLE revenue.trips (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  employee_id UUID NOT NULL REFERENCES hr.employees(id),
  purpose TEXT NOT NULL CHECK (length(btrim(purpose)) BETWEEN 1 AND 300),
  origin_city TEXT NOT NULL CHECK (length(btrim(origin_city)) BETWEEN 1 AND 100),
  destination_city TEXT NOT NULL CHECK (length(btrim(destination_city)) BETWEEN 1 AND 100),
  destination_country TEXT NOT NULL CHECK (destination_country ~ '^[A-Z]{2}$'),
  depart_date DATE NOT NULL,
  return_date DATE NOT NULL,
  travel_mode TEXT NOT NULL DEFAULT 'flight' CHECK (travel_mode IN ('flight', 'train', 'car', 'other')),
  flight_class TEXT CHECK (flight_class IN ('economy', 'premium_economy', 'business', 'first')),
  flight_hours NUMERIC(4,1) CHECK (flight_hours > 0 AND flight_hours <= 30),
  est_transport NUMERIC(12,2) NOT NULL DEFAULT 0 CHECK (est_transport >= 0),
  hotel_nightly NUMERIC(10,2) NOT NULL DEFAULT 0 CHECK (hotel_nightly >= 0),
  est_ground NUMERIC(12,2) NOT NULL DEFAULT 0 CHECK (est_ground >= 0),
  est_other NUMERIC(12,2) NOT NULL DEFAULT 0 CHECK (est_other >= 0),
  nights INT NOT NULL DEFAULT 0,
  per_diem_rate NUMERIC(10,2),
  per_diem_total NUMERIC(12,2) NOT NULL DEFAULT 0,
  est_total NUMERIC(12,2) NOT NULL DEFAULT 0,
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  policy_flags JSONB NOT NULL DEFAULT '[]',
  justification TEXT CHECK (length(justification) <= 1000),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'submitted', 'approved', 'rejected', 'booked', 'completed', 'cancelled')),
  submitted_at TIMESTAMPTZ,
  decided_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  decided_at TIMESTAMPTZ,
  decision_note TEXT CHECK (length(decision_note) <= 1000),
  booked_with TEXT CHECK (length(booked_with) <= 100),
  booking_ref TEXT CHECK (length(booking_ref) <= 200),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number),
  CHECK (return_date >= depart_date)
);
CREATE INDEX idx_revenue_trips_employee ON revenue.trips (tenant_id, employee_id, depart_date DESC);

CREATE TABLE revenue.trip_expenses (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  trip_id UUID NOT NULL REFERENCES revenue.trips(id) ON DELETE CASCADE,
  claim_id UUID NOT NULL UNIQUE REFERENCES hr.expense_claims(id) ON DELETE CASCADE,
  category TEXT NOT NULL DEFAULT 'other' CHECK (category IN ('transport', 'hotel', 'ground', 'meals', 'other')),
  linked_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  linked_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE FUNCTION revenue.class_rank(p_class TEXT)
RETURNS INT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_class WHEN 'economy' THEN 1 WHEN 'premium_economy' THEN 2 WHEN 'business' THEN 3 WHEN 'first' THEN 4 END;
$$;

CREATE FUNCTION revenue.class_label(p_class TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_class WHEN 'economy' THEN 'economy' WHEN 'premium_economy' THEN 'premium economy' WHEN 'business' THEN 'business' WHEN 'first' THEN 'first class' END;
$$;

-- The company's policy, or the defaults if none is saved yet
CREATE FUNCTION revenue.policy_for(p_tenant UUID)
RETURNS revenue.travel_policies LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  p revenue.travel_policies;
BEGIN
  SELECT * INTO p FROM revenue.travel_policies WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN
    p := ROW(p_tenant, accounting.base_currency(p_tenant), 14, 'economy', 'premium_economy', 6, 300, 200, 140, 2, 75, NULL, now())::revenue.travel_policies;
  END IF;
  RETURN p;
END;
$$;

-- Works out a trip's per diem, nights, total and policy checks, without saving anything.
-- Per diem: travel days (first and last) at the policy's percent, full days in between at the rate.
CREATE FUNCTION revenue.trip_estimate(p_tenant UUID, p_data JSONB, p_today DATE)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  pol revenue.travel_policies := revenue.policy_for(p_tenant);
  dep DATE := nullif(p_data->>'depart_date', '')::date;
  ret DATE := nullif(p_data->>'return_date', '')::date;
  v_city TEXT := btrim(coalesce(p_data->>'destination_city', ''));
  v_country TEXT := upper(btrim(coalesce(p_data->>'destination_country', '')));
  mode TEXT := coalesce(nullif(p_data->>'travel_mode', ''), 'flight');
  cls TEXT := nullif(p_data->>'flight_class', '');
  hours NUMERIC := nullif(p_data->>'flight_hours', '')::numeric;
  nightly NUMERIC := coalesce(nullif(p_data->>'hotel_nightly', '')::numeric, 0);
  transport NUMERIC := coalesce(nullif(p_data->>'est_transport', '')::numeric, 0);
  ground NUMERIC := coalesce(nullif(p_data->>'est_ground', '')::numeric, 0);
  other NUMERIC := coalesce(nullif(p_data->>'est_other', '')::numeric, 0);
  v_tier INT;
  tier_listed BOOLEAN;
  cap NUMERIC;
  v_rate NUMERIC;
  rate_place TEXT;
  days INT;
  full_days INT;
  travel_days INT;
  per_diem NUMERIC := 0;
  nights INT := 0;
  allowed TEXT;
  lead_days INT;
  flags JSONB := '[]';
  notes JSONB := '[]';
BEGIN
  IF dep IS NULL OR ret IS NULL THEN RETURN jsonb_build_object('ready', false); END IF;
  IF ret < dep THEN RAISE EXCEPTION 'The return date can''t be before the departure date'; END IF;
  days := ret - dep + 1;
  nights := ret - dep;
  SELECT t.tier INTO v_tier FROM revenue.travel_city_tiers t WHERE t.tenant_id = p_tenant AND lower(t.city) = lower(v_city) AND t.country = v_country;
  tier_listed := v_tier IS NOT NULL;
  v_tier := coalesce(v_tier, pol.default_tier);
  cap := CASE v_tier WHEN 1 THEN pol.hotel_cap_1 WHEN 2 THEN pol.hotel_cap_2 ELSE pol.hotel_cap_3 END;

  SELECT d.daily_rate, coalesce(d.city || ', ', '') || d.country_name INTO v_rate, rate_place FROM revenue.travel_per_diems d
  WHERE d.tenant_id = p_tenant AND d.country = v_country AND (d.city IS NULL OR lower(d.city) = lower(v_city))
  ORDER BY (d.city IS NOT NULL) DESC LIMIT 1;
  IF v_rate IS NOT NULL THEN
    travel_days := least(days, 2);
    full_days := days - travel_days;
    per_diem := round(v_rate * full_days + v_rate * travel_days * pol.travel_day_percent / 100, 2);
  ELSE
    notes := notes || jsonb_build_array(jsonb_build_object('code', 'no_per_diem',
      'reason', 'There is no per-diem rate for ' || coalesce(nullif(v_country, ''), 'this country') || ' yet, so meals are not included. Add one under Travel policy.'));
  END IF;

  lead_days := dep - coalesce(p_today, current_date);
  IF lead_days < pol.advance_days THEN
    flags := flags || jsonb_build_array(jsonb_build_object('code', 'late_booking',
      'reason', 'Booked ' || greatest(lead_days, 0) || ' days ahead. The policy asks for at least ' || pol.advance_days || ' days.'));
  END IF;
  IF mode = 'flight' THEN
    allowed := CASE WHEN coalesce(hours, 0) >= pol.long_haul_hours THEN pol.long_class ELSE pol.short_class END;
    IF cls IS NULL THEN
      notes := notes || jsonb_build_array(jsonb_build_object('code', 'no_class', 'reason', 'Choose the class of travel'));
    ELSIF revenue.class_rank(cls) > revenue.class_rank(allowed) THEN
      flags := flags || jsonb_build_array(jsonb_build_object('code', 'class',
        'reason', initcap(revenue.class_label(cls)) || ' is above the policy. Flights '
          || CASE WHEN coalesce(hours, 0) >= pol.long_haul_hours THEN 'of ' || rtrim(rtrim(pol.long_haul_hours::text, '0'), '.') || ' hours or more' ELSE 'under ' || rtrim(rtrim(pol.long_haul_hours::text, '0'), '.') || ' hours' END
          || ' are ' || revenue.class_label(allowed) || '.'));
    END IF;
  END IF;
  IF nights > 0 AND nightly > cap THEN
    flags := flags || jsonb_build_array(jsonb_build_object('code', 'hotel',
      'reason', 'The hotel is ' || revenue.money_text(nightly, pol.currency) || ' a night. The cap for ' || coalesce(nullif(v_city, ''), 'this city')
        || ' (tier ' || v_tier || CASE WHEN tier_listed THEN '' ELSE ', not listed' END || ') is ' || revenue.money_text(cap, pol.currency) || '.'));
  END IF;
  RETURN jsonb_build_object('ready', true, 'currency', pol.currency, 'days', days, 'nights', nights, 'tier', v_tier, 'tier_listed', tier_listed,
    'hotel_cap', cap, 'hotel_total', round(nightly * nights, 2), 'per_diem_rate', v_rate, 'per_diem_place', rate_place,
    'per_diem_full_days', CASE WHEN v_rate IS NOT NULL THEN full_days END, 'per_diem_travel_days', CASE WHEN v_rate IS NOT NULL THEN travel_days END,
    'travel_day_percent', pol.travel_day_percent, 'per_diem_total', per_diem, 'allowed_class', allowed, 'lead_days', lead_days,
    'est_total', round(transport + nightly * nights + ground + other + per_diem, 2), 'flags', flags, 'notes', notes);
END;
$$;

CREATE FUNCTION revenue.trip_estimate_preview(p_tenant UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM revenue.require_reader(p_tenant);
  RETURN revenue.trip_estimate(p_tenant, p_data, current_date);
END;
$$;

-- Who may see or act on a trip: the traveller, their manager, and owners, admins and accountants
CREATE FUNCTION revenue.trip_access(p_trip revenue.trips)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE
    WHEN revenue.my_role(p_trip.tenant_id) IN ('owner', 'admin') THEN 'manager'
    WHEN EXISTS (SELECT 1 FROM hr.employees e JOIN hr.employees m ON m.id = e.manager_id
      WHERE e.id = p_trip.employee_id AND m.user_id = auth.uid()) THEN 'manager'
    WHEN revenue.my_role(p_trip.tenant_id) = 'accountant' THEN 'viewer'
    WHEN EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = p_trip.employee_id AND e.user_id = auth.uid()) THEN 'traveller'
  END;
$$;

CREATE FUNCTION revenue.travel_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  pol revenue.travel_policies;
  role TEXT := revenue.my_role(p_tenant);
BEGIN
  PERFORM revenue.require_reader(p_tenant);
  pol := revenue.policy_for(p_tenant);
  RETURN json_build_object(
    'role', role,
    'can_manage', role IN ('owner', 'admin'),
    'sees_all', role IN ('owner', 'admin', 'accountant'),
    'policy', row_to_json(pol),
    'policy_saved', EXISTS (SELECT 1 FROM revenue.travel_policies WHERE tenant_id = p_tenant),
    'tiers', coalesce((SELECT json_agg(json_build_object('id', id, 'city', city, 'country', country, 'tier', tier) ORDER BY tier, city)
      FROM revenue.travel_city_tiers WHERE tenant_id = p_tenant), '[]'::json),
    'per_diems', coalesce((SELECT json_agg(json_build_object('id', id, 'country', country, 'country_name', country_name, 'city', city, 'daily_rate', daily_rate)
        ORDER BY country_name, city NULLS FIRST) FROM revenue.travel_per_diems WHERE tenant_id = p_tenant), '[]'::json),
    'trips', coalesce((SELECT json_agg(json_build_object('id', t.id, 'number', t.number, 'employee_id', t.employee_id,
        'employee', e.first_name || ' ' || e.last_name, 'purpose', t.purpose, 'destination_city', t.destination_city,
        'destination_country', t.destination_country, 'depart_date', t.depart_date, 'return_date', t.return_date, 'status', t.status,
        'est_total', t.est_total, 'currency', t.currency, 'flags', jsonb_array_length(t.policy_flags),
        'actual', coalesce((SELECT sum(c.amount) FROM revenue.trip_expenses x JOIN hr.expense_claims c ON c.id = x.claim_id
          WHERE x.trip_id = t.id AND c.status NOT IN ('rejected', 'cancelled', 'void')), 0),
        'my_turn', t.status = 'submitted' AND revenue.trip_access(t) = 'manager') ORDER BY t.depart_date DESC, t.number DESC)
      FROM revenue.trips t JOIN hr.employees e ON e.id = t.employee_id
      WHERE t.tenant_id = p_tenant AND revenue.trip_access(t) IS NOT NULL), '[]'::json),
    'employees', coalesce((SELECT json_agg(json_build_object('id', e.id, 'name', e.first_name || ' ' || e.last_name, 'job_title', e.job_title,
        'is_me', e.user_id = auth.uid()) ORDER BY e.first_name, e.last_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)
        AND (role IN ('owner', 'admin', 'accountant') OR e.user_id = auth.uid())), '[]'::json)
  );
END;
$$;

CREATE FUNCTION revenue.save_travel_policy(p_tenant UUID, p_data JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  cur TEXT := upper(coalesce(nullif(btrim(p_data->>'currency'), ''), accounting.base_currency(p_tenant)));
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF cur !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Enter a three-letter currency code, such as USD'; END IF;
  IF coalesce(p_data->>'short_class', 'economy') NOT IN ('economy', 'premium_economy', 'business', 'first')
    OR coalesce(p_data->>'long_class', 'premium_economy') NOT IN ('economy', 'premium_economy', 'business', 'first') THEN
    RAISE EXCEPTION 'Choose a class of travel';
  END IF;
  INSERT INTO revenue.travel_policies (tenant_id, currency, advance_days, short_class, long_class, long_haul_hours, hotel_cap_1, hotel_cap_2, hotel_cap_3,
    default_tier, travel_day_percent, notes)
  VALUES (p_tenant, cur, coalesce(nullif(p_data->>'advance_days', '')::int, 14), coalesce(p_data->>'short_class', 'economy'),
    coalesce(p_data->>'long_class', 'premium_economy'), coalesce(nullif(p_data->>'long_haul_hours', '')::numeric, 6),
    coalesce(nullif(p_data->>'hotel_cap_1', '')::numeric, 300), coalesce(nullif(p_data->>'hotel_cap_2', '')::numeric, 200),
    coalesce(nullif(p_data->>'hotel_cap_3', '')::numeric, 140), coalesce(nullif(p_data->>'default_tier', '')::int, 2),
    coalesce(nullif(p_data->>'travel_day_percent', '')::int, 75), nullif(btrim(coalesce(p_data->>'notes', '')), ''))
  ON CONFLICT (tenant_id) DO UPDATE SET currency = excluded.currency, advance_days = excluded.advance_days, short_class = excluded.short_class,
    long_class = excluded.long_class, long_haul_hours = excluded.long_haul_hours, hotel_cap_1 = excluded.hotel_cap_1,
    hotel_cap_2 = excluded.hotel_cap_2, hotel_cap_3 = excluded.hotel_cap_3, default_tier = excluded.default_tier,
    travel_day_percent = excluded.travel_day_percent, notes = excluded.notes, updated_at = now();
END;
$$;

CREATE FUNCTION revenue.save_per_diem(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_country TEXT := upper(btrim(coalesce(p_data->>'country', '')));
  new_id UUID := p_id;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_country !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Enter the two-letter country code, such as GB'; END IF;
  IF length(btrim(coalesce(p_data->>'country_name', ''))) = 0 THEN RAISE EXCEPTION 'Enter the country name'; END IF;
  IF coalesce(nullif(p_data->>'daily_rate', '')::numeric, -1) < 0 THEN RAISE EXCEPTION 'Enter a daily rate of zero or more'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO revenue.travel_per_diems (tenant_id, country, country_name, city, daily_rate)
    VALUES (p_tenant, v_country, btrim(p_data->>'country_name'), nullif(btrim(coalesce(p_data->>'city', '')), ''), (p_data->>'daily_rate')::numeric)
    RETURNING id INTO new_id;
  ELSE
    UPDATE revenue.travel_per_diems SET country = v_country, country_name = btrim(p_data->>'country_name'),
      city = nullif(btrim(coalesce(p_data->>'city', '')), ''), daily_rate = (p_data->>'daily_rate')::numeric
    WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Rate not found'; END IF;
  END IF;
  RETURN new_id;
END;
$$;

CREATE FUNCTION revenue.delete_per_diem(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM revenue.travel_per_diems WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rate not found'; END IF;
END;
$$;

CREATE FUNCTION revenue.save_city_tier(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_country TEXT := upper(btrim(coalesce(p_data->>'country', '')));
  v_tier INT := nullif(p_data->>'tier', '')::int;
  new_id UUID := p_id;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(btrim(coalesce(p_data->>'city', ''))) = 0 THEN RAISE EXCEPTION 'Enter the city'; END IF;
  IF v_country !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Enter the two-letter country code, such as GB'; END IF;
  IF v_tier IS NULL OR v_tier NOT BETWEEN 1 AND 3 THEN RAISE EXCEPTION 'Choose tier 1, 2 or 3'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO revenue.travel_city_tiers (tenant_id, city, country, tier) VALUES (p_tenant, btrim(p_data->>'city'), v_country, v_tier) RETURNING id INTO new_id;
  ELSE
    UPDATE revenue.travel_city_tiers SET city = btrim(p_data->>'city'), country = v_country, tier = v_tier WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'City not found'; END IF;
  END IF;
  RETURN new_id;
END;
$$;

CREATE FUNCTION revenue.delete_city_tier(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM revenue.travel_city_tiers WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'City not found'; END IF;
END;
$$;

CREATE FUNCTION revenue.save_trip(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t revenue.trips;
  v_employee UUID := nullif(p_data->>'employee_id', '')::uuid;
  est JSONB;
  new_id UUID := p_id;
  role TEXT := revenue.my_role(p_tenant);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_employee AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose who is travelling'; END IF;
  IF role NOT IN ('owner', 'admin', 'accountant') AND NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_employee AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'You can only request trips for yourself';
  END IF;
  IF length(btrim(coalesce(p_data->>'purpose', ''))) = 0 THEN RAISE EXCEPTION 'Say what the trip is for'; END IF;
  IF length(btrim(coalesce(p_data->>'origin_city', ''))) = 0 OR length(btrim(coalesce(p_data->>'destination_city', ''))) = 0 THEN
    RAISE EXCEPTION 'Enter where the trip starts and where it goes';
  END IF;
  IF upper(btrim(coalesce(p_data->>'destination_country', ''))) !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Enter the two-letter country code, such as GB'; END IF;
  IF nullif(p_data->>'depart_date', '') IS NULL OR nullif(p_data->>'return_date', '') IS NULL THEN RAISE EXCEPTION 'Choose the travel dates'; END IF;
  IF coalesce(nullif(p_data->>'travel_mode', ''), 'flight') NOT IN ('flight', 'train', 'car', 'other') THEN RAISE EXCEPTION 'Choose how they travel'; END IF;
  IF p_id IS NOT NULL THEN
    SELECT * INTO t FROM revenue.trips WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND OR revenue.trip_access(t) IS NULL THEN RAISE EXCEPTION 'Trip not found'; END IF;
    IF t.status NOT IN ('draft', 'rejected') THEN RAISE EXCEPTION 'Only draft or rejected trips can be changed. Cancel and start again for a big change.'; END IF;
  END IF;
  est := revenue.trip_estimate(p_tenant, p_data, current_date);
  IF p_id IS NULL THEN
    INSERT INTO revenue.trips (tenant_id, number, employee_id, purpose, origin_city, destination_city, destination_country, depart_date, return_date,
      travel_mode, flight_class, flight_hours, est_transport, hotel_nightly, est_ground, est_other, nights, per_diem_rate, per_diem_total, est_total,
      currency, policy_flags, justification, created_by)
    VALUES (p_tenant, revenue.next_number(p_tenant, 'trips'), v_employee, btrim(p_data->>'purpose'), btrim(p_data->>'origin_city'),
      btrim(p_data->>'destination_city'), upper(btrim(p_data->>'destination_country')), (p_data->>'depart_date')::date, (p_data->>'return_date')::date,
      coalesce(nullif(p_data->>'travel_mode', ''), 'flight'),
      CASE WHEN coalesce(nullif(p_data->>'travel_mode', ''), 'flight') = 'flight' THEN nullif(p_data->>'flight_class', '') END,
      nullif(p_data->>'flight_hours', '')::numeric, coalesce(nullif(p_data->>'est_transport', '')::numeric, 0),
      coalesce(nullif(p_data->>'hotel_nightly', '')::numeric, 0), coalesce(nullif(p_data->>'est_ground', '')::numeric, 0),
      coalesce(nullif(p_data->>'est_other', '')::numeric, 0), (est->>'nights')::int, nullif(est->>'per_diem_rate', '')::numeric,
      (est->>'per_diem_total')::numeric, (est->>'est_total')::numeric, est->>'currency', est->'flags',
      nullif(btrim(coalesce(p_data->>'justification', '')), ''), auth.uid())
    RETURNING id INTO new_id;
  ELSE
    UPDATE revenue.trips SET employee_id = v_employee, purpose = btrim(p_data->>'purpose'), origin_city = btrim(p_data->>'origin_city'),
      destination_city = btrim(p_data->>'destination_city'), destination_country = upper(btrim(p_data->>'destination_country')),
      depart_date = (p_data->>'depart_date')::date, return_date = (p_data->>'return_date')::date,
      travel_mode = coalesce(nullif(p_data->>'travel_mode', ''), 'flight'),
      flight_class = CASE WHEN coalesce(nullif(p_data->>'travel_mode', ''), 'flight') = 'flight' THEN nullif(p_data->>'flight_class', '') END,
      flight_hours = nullif(p_data->>'flight_hours', '')::numeric, est_transport = coalesce(nullif(p_data->>'est_transport', '')::numeric, 0),
      hotel_nightly = coalesce(nullif(p_data->>'hotel_nightly', '')::numeric, 0), est_ground = coalesce(nullif(p_data->>'est_ground', '')::numeric, 0),
      est_other = coalesce(nullif(p_data->>'est_other', '')::numeric, 0), nights = (est->>'nights')::int,
      per_diem_rate = nullif(est->>'per_diem_rate', '')::numeric, per_diem_total = (est->>'per_diem_total')::numeric,
      est_total = (est->>'est_total')::numeric, currency = est->>'currency', policy_flags = est->'flags',
      justification = nullif(btrim(coalesce(p_data->>'justification', '')), ''), status = 'draft', updated_at = now()
    WHERE id = p_id;
  END IF;
  RETURN new_id;
END;
$$;

-- Moves a trip along: submit, approve, reject, book, complete, cancel
CREATE FUNCTION revenue.trip_action(p_tenant UUID, p_id UUID, p_action TEXT, p_data JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t revenue.trips;
  access TEXT;
  est JSONB;
  who TEXT;
  approvers UUID[];
  note TEXT := nullif(btrim(coalesce(p_data->>'note', '')), '');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO t FROM revenue.trips WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Trip not found'; END IF;
  access := revenue.trip_access(t);
  IF access IS NULL THEN RAISE EXCEPTION 'Trip not found'; END IF;
  SELECT first_name || ' ' || last_name INTO who FROM hr.employees WHERE id = t.employee_id;

  IF p_action = 'submit' THEN
    IF t.status NOT IN ('draft', 'rejected') THEN RAISE EXCEPTION 'This trip was already sent for approval'; END IF;
    IF access = 'viewer' THEN RAISE EXCEPTION 'Only the traveller or a manager can send this'; END IF;
    -- Checks again today, since the booking window shrinks while a draft waits
    est := revenue.trip_estimate(p_tenant, to_jsonb(t), current_date);
    IF t.depart_date < current_date THEN RAISE EXCEPTION 'This trip has already started. Change the dates first.'; END IF;
    IF jsonb_array_length(est->'flags') > 0 AND t.justification IS NULL THEN
      RAISE EXCEPTION 'This trip is outside the travel policy. Add a reason before you send it for approval.';
    END IF;
    UPDATE revenue.trips SET status = 'submitted', submitted_at = now(), policy_flags = est->'flags', per_diem_total = (est->>'per_diem_total')::numeric,
      est_total = (est->>'est_total')::numeric, decided_by = NULL, decided_at = NULL, decision_note = NULL, updated_at = now() WHERE id = p_id;
    SELECT CASE WHEN m.user_id IS NOT NULL THEN ARRAY[m.user_id] END INTO approvers
    FROM hr.employees e JOIN hr.employees m ON m.id = e.manager_id WHERE e.id = t.employee_id;
    PERFORM revenue.notify(p_tenant, coalesce(approvers, revenue.manager_ids(p_tenant, false)),
      'Trip to approve: ' || who || ' to ' || t.destination_city,
      to_char(t.depart_date, 'FMDD Mon') || ' to ' || to_char(t.return_date, 'FMDD Mon YYYY') || ', about ' || revenue.money_text((est->>'est_total')::numeric, t.currency)
        || CASE WHEN jsonb_array_length(est->'flags') > 0 THEN '. Outside policy: ' || t.justification ELSE '' END,
      '/saas/travel/trips/' || t.id, 'trip-submit:' || t.id || ':' || extract(epoch FROM now())::bigint);
  ELSIF p_action IN ('approve', 'reject') THEN
    IF t.status <> 'submitted' THEN RAISE EXCEPTION 'This trip isn''t waiting for approval'; END IF;
    IF access <> 'manager' THEN RAISE EXCEPTION 'The traveller''s manager, an owner or an admin approves trips'; END IF;
    IF EXISTS (SELECT 1 FROM hr.employees WHERE id = t.employee_id AND user_id = auth.uid()) AND revenue.my_role(p_tenant) <> 'owner' THEN
      RAISE EXCEPTION 'Someone else needs to approve your own trip';
    END IF;
    IF p_action = 'reject' AND note IS NULL THEN RAISE EXCEPTION 'Say why, so the traveller knows what to change'; END IF;
    UPDATE revenue.trips SET status = CASE WHEN p_action = 'approve' THEN 'approved' ELSE 'rejected' END, decided_by = auth.uid(), decided_at = now(),
      decision_note = note, updated_at = now() WHERE id = p_id;
    PERFORM revenue.notify(p_tenant, ARRAY[(SELECT user_id FROM hr.employees WHERE id = t.employee_id), t.created_by],
      'Trip to ' || t.destination_city || CASE WHEN p_action = 'approve' THEN ' approved' ELSE ' not approved' END,
      coalesce(note, CASE WHEN p_action = 'approve' THEN 'Book it and add the booking reference.' ELSE '' END),
      '/saas/travel/trips/' || t.id, 'trip-decision:' || t.id || ':' || extract(epoch FROM now())::bigint);
  ELSIF p_action = 'book' THEN
    IF t.status NOT IN ('approved', 'booked') THEN RAISE EXCEPTION 'Book the trip once it is approved'; END IF;
    IF access = 'viewer' THEN RAISE EXCEPTION 'Only the traveller or a manager can add the booking'; END IF;
    IF length(btrim(coalesce(p_data->>'booking_ref', ''))) = 0 THEN RAISE EXCEPTION 'Enter the booking reference'; END IF;
    UPDATE revenue.trips SET status = 'booked', booking_ref = btrim(p_data->>'booking_ref'), booked_with = nullif(btrim(coalesce(p_data->>'booked_with', '')), ''),
      updated_at = now() WHERE id = p_id;
  ELSIF p_action = 'complete' THEN
    IF t.status NOT IN ('approved', 'booked') THEN RAISE EXCEPTION 'Only approved or booked trips can be marked done'; END IF;
    IF access = 'viewer' THEN RAISE EXCEPTION 'Only the traveller or a manager can do that'; END IF;
    UPDATE revenue.trips SET status = 'completed', updated_at = now() WHERE id = p_id;
  ELSIF p_action = 'cancel' THEN
    IF t.status IN ('completed', 'cancelled') THEN RAISE EXCEPTION 'This trip is already %', t.status; END IF;
    IF access = 'viewer' THEN RAISE EXCEPTION 'Only the traveller or a manager can cancel'; END IF;
    UPDATE revenue.trips SET status = 'cancelled', decision_note = coalesce(note, decision_note), updated_at = now() WHERE id = p_id;
  ELSE
    RAISE EXCEPTION 'Unknown action';
  END IF;
END;
$$;

CREATE FUNCTION revenue.trip_detail(p_tenant UUID, p_id UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t revenue.trips;
  access TEXT;
BEGIN
  PERFORM revenue.require_reader(p_tenant);
  SELECT * INTO t FROM revenue.trips WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Trip not found'; END IF;
  access := revenue.trip_access(t);
  IF access IS NULL THEN RAISE EXCEPTION 'Trip not found'; END IF;
  RETURN json_build_object(
    'trip', row_to_json(t),
    'access', access,
    'is_traveller', EXISTS (SELECT 1 FROM hr.employees WHERE id = t.employee_id AND user_id = auth.uid()),
    'employee', (SELECT json_build_object('id', e.id, 'name', e.first_name || ' ' || e.last_name, 'job_title', e.job_title,
      'manager', (SELECT m.first_name || ' ' || m.last_name FROM hr.employees m WHERE m.id = e.manager_id)) FROM hr.employees e WHERE e.id = t.employee_id),
    'estimate', revenue.trip_estimate(p_tenant, to_jsonb(t), coalesce(t.submitted_at::date, current_date)),
    'decided_by', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = t.decided_by),
    'expenses', coalesce((SELECT json_agg(json_build_object('claim_id', c.id, 'claim_number', c.claim_number, 'expense_date', c.expense_date,
        'description', c.description, 'amount', c.amount, 'status', c.status, 'category', x.category, 'category_name', k.name) ORDER BY c.expense_date)
      FROM revenue.trip_expenses x JOIN hr.expense_claims c ON c.id = x.claim_id LEFT JOIN hr.expense_categories k ON k.id = c.category_id
      WHERE x.trip_id = p_id), '[]'::json),
    'candidates', coalesce((SELECT json_agg(json_build_object('claim_id', c.id, 'claim_number', c.claim_number, 'expense_date', c.expense_date,
        'description', c.description, 'amount', c.amount, 'status', c.status, 'category_name', k.name) ORDER BY c.expense_date)
      FROM hr.expense_claims c LEFT JOIN hr.expense_categories k ON k.id = c.category_id
      WHERE c.tenant_id = p_tenant AND c.employee_id = t.employee_id AND c.status NOT IN ('rejected', 'cancelled', 'void')
        AND c.expense_date BETWEEN t.depart_date - 30 AND t.return_date + 30
        AND NOT EXISTS (SELECT 1 FROM revenue.trip_expenses x WHERE x.claim_id = c.id)), '[]'::json)
  );
END;
$$;

CREATE FUNCTION revenue.link_trip_expense(p_tenant UUID, p_trip UUID, p_claim UUID, p_category TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t revenue.trips;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO t FROM revenue.trips WHERE id = p_trip AND tenant_id = p_tenant;
  IF NOT FOUND OR coalesce(revenue.trip_access(t), 'viewer') = 'viewer' THEN RAISE EXCEPTION 'Trip not found'; END IF;
  IF t.status NOT IN ('approved', 'booked', 'completed') THEN RAISE EXCEPTION 'Link expenses once the trip is approved'; END IF;
  IF coalesce(p_category, 'other') NOT IN ('transport', 'hotel', 'ground', 'meals', 'other') THEN RAISE EXCEPTION 'Choose what the expense was for'; END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.expense_claims WHERE id = p_claim AND tenant_id = p_tenant AND employee_id = t.employee_id) THEN
    RAISE EXCEPTION 'That claim isn''t from this traveller';
  END IF;
  INSERT INTO revenue.trip_expenses (tenant_id, trip_id, claim_id, category, linked_by) VALUES (p_tenant, p_trip, p_claim, coalesce(p_category, 'other'), auth.uid())
  ON CONFLICT (claim_id) DO NOTHING;
  IF NOT FOUND THEN RAISE EXCEPTION 'That claim is already linked to a trip'; END IF;
END;
$$;

CREATE FUNCTION revenue.unlink_trip_expense(p_tenant UUID, p_trip UUID, p_claim UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t revenue.trips;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO t FROM revenue.trips WHERE id = p_trip AND tenant_id = p_tenant;
  IF NOT FOUND OR coalesce(revenue.trip_access(t), 'viewer') = 'viewer' THEN RAISE EXCEPTION 'Trip not found'; END IF;
  DELETE FROM revenue.trip_expenses WHERE trip_id = p_trip AND claim_id = p_claim;
  IF NOT FOUND THEN RAISE EXCEPTION 'That claim isn''t linked to this trip'; END IF;
END;
$$;

-- =====================================================================================
-- Row level security, grants and the schedule
-- =====================================================================================

DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['customer_groups', 'customer_group_members', 'price_books', 'price_book_entries', 'pricing_rules', 'pricing_settings',
    'quote_pricing', 'quote_versions', 'orders', 'ssp', 'revenue_contracts', 'performance_obligations', 'modifications', 'recognition_lines',
    'contract_invoices', 'usage_tiers', 'clauses', 'contract_templates', 'contracts', 'contract_versions', 'contract_approvals',
    'contract_obligations', 'contract_events', 'travel_policies', 'travel_city_tiers', 'travel_per_diems'] LOOP
    EXECUTE format('ALTER TABLE revenue.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('CREATE POLICY tenant_rows ON revenue.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())))', t);
    EXECUTE format('GRANT SELECT ON revenue.%I TO authenticated', t);
  END LOOP;
END;
$$;

-- Trips are visible to the traveller, their manager, and owners, admins and accountants
ALTER TABLE revenue.trips ENABLE ROW LEVEL SECURITY;
ALTER TABLE revenue.trip_expenses ENABLE ROW LEVEL SECURITY;
CREATE POLICY trip_rows ON revenue.trips FOR SELECT TO authenticated USING (revenue.trip_access(trips) IS NOT NULL);
CREATE POLICY trip_rows ON revenue.trip_expenses FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM revenue.trips t WHERE t.id = trip_id AND revenue.trip_access(t) IS NOT NULL));
GRANT SELECT ON revenue.trips, revenue.trip_expenses TO authenticated;

DO $$
DECLARE
  f RECORD;
BEGIN
  FOR f IN SELECT p.oid::regprocedure AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'revenue' LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM public, anon, authenticated', f.sig);
  END LOOP;
END;
$$;

-- trip_access is used by the trips policy, so signed-in users need it
GRANT EXECUTE ON FUNCTION revenue.trip_access(revenue.trips) TO authenticated;
GRANT EXECUTE ON FUNCTION
  revenue.pricing_overview(UUID), revenue.save_pricing_settings(UUID, JSONB), revenue.save_price_book(UUID, UUID, JSONB),
  revenue.delete_price_book(UUID, UUID), revenue.save_price_entry(UUID, UUID, JSONB), revenue.delete_price_entry(UUID, UUID),
  revenue.save_pricing_rule(UUID, UUID, JSONB), revenue.delete_pricing_rule(UUID, UUID), revenue.save_customer_group(UUID, UUID, TEXT, UUID[]),
  revenue.delete_customer_group(UUID, UUID), revenue.price_preview(UUID, UUID, UUID, UUID, JSONB), revenue.set_quote_book(UUID, UUID, UUID),
  revenue.quote_overview(UUID, UUID), revenue.request_quote_approval(UUID, UUID, TEXT), revenue.decide_quote_approval(UUID, UUID, BOOLEAN, TEXT),
  revenue.order_from_quote(UUID, UUID), revenue.invoice_order(UUID, UUID), revenue.cancel_order(UUID, UUID), revenue.orders_list(UUID),
  revenue.save_ssp(UUID, UUID, JSONB), revenue.delete_ssp(UUID, UUID), revenue.save_revenue_contract(UUID, UUID, JSONB),
  revenue.activate_contract(UUID, UUID), revenue.satisfy_obligation(UUID, UUID, DATE), revenue.link_invoice(UUID, UUID, UUID),
  revenue.unlink_invoice(UUID, UUID, UUID), revenue.run_recognition(UUID, DATE), revenue.modify_contract(UUID, UUID, JSONB),
  revenue.cancel_revenue_contract(UUID, UUID), revenue.revenue_overview(UUID), revenue.revenue_contract_detail(UUID, UUID),
  revenue.waterfall(UUID, DATE, INT), revenue.usage_overview(UUID), revenue.save_usage_tiers(UUID, UUID, TEXT, JSONB),
  revenue.save_clause(UUID, UUID, JSONB), revenue.save_contract_template(UUID, UUID, JSONB), revenue.preview_template(UUID, UUID, JSONB),
  revenue.save_contract(UUID, UUID, JSONB), revenue.restore_contract_version(UUID, UUID, INT), revenue.submit_contract(UUID, UUID, UUID[]),
  revenue.decide_contract(UUID, UUID, BOOLEAN, TEXT), revenue.set_contract_status(UUID, UUID, TEXT, JSONB),
  revenue.save_contract_obligation(UUID, UUID, JSONB), revenue.complete_contract_obligation(UUID, UUID),
  revenue.delete_contract_obligation(UUID, UUID), revenue.delete_contract(UUID, UUID), revenue.clm_overview(UUID),
  revenue.contract_detail(UUID, UUID), revenue.contract_calendar(UUID, DATE, DATE),
  revenue.travel_overview(UUID), revenue.save_travel_policy(UUID, JSONB), revenue.save_per_diem(UUID, UUID, JSONB),
  revenue.delete_per_diem(UUID, UUID), revenue.save_city_tier(UUID, UUID, JSONB), revenue.delete_city_tier(UUID, UUID),
  revenue.trip_estimate_preview(UUID, JSONB), revenue.save_trip(UUID, UUID, JSONB), revenue.trip_action(UUID, UUID, TEXT, JSONB),
  revenue.trip_detail(UUID, UUID), revenue.link_trip_expense(UUID, UUID, UUID, TEXT), revenue.unlink_trip_expense(UUID, UUID, UUID)
TO authenticated;

SELECT cron.schedule('revenue-contracts-daily', '20 6 * * *', 'SELECT revenue.daily_contracts()');
NOTIFY pgrst, 'reload schema';
