-- 854: Rebates in Accounting (/saas/accounting/rebates). Round 6 item 5.
-- Supplier volume rebates (we earn them on what we buy) and customer rebate deals (we owe them on what we sell).
-- * Agreement: a supplier (accounting.vendors) or a customer (accounting.customers), a period, a basis (value or
--   quantity of purchases or sales), a scope (all lines, chosen items, or chosen item categories), tiers (threshold and
--   either a % of value or a fixed amount per unit), retrospective (the tier reached applies to all volume) or
--   incremental (each tier's rate applies only to the volume inside that band), and how it settles: a credit document
--   (vendor credit on a bill or credit note on an invoice), cash, or offset (spread over the party's open bills or
--   invoices, oldest first).
-- * Qualifying volume: posted bills (open, partial, paid) or posted invoices (sent, partial, paid) dated inside the
--   period, line by line, in the base currency, before tax.
-- * Accrual: each run projects the year-end volume from the run rate, finds the projected tier and accrues the expected
--   rebate earned so far (projected rebate x volume so far / projected volume), or only what the tier reached so far
--   earns when the agreement says 'achieved'. The previous accrual is reversed on the same date and the new cumulative
--   one is posted through accounting.insert_entry (source 'rebate').
--     supplier: Dr Rebates Receivable (asset)   / Cr Supplier Rebates (expense, a credit against purchases)
--     customer: Dr Customer Rebates (revenue, a debit against sales) / Cr Rebates Payable (liability)
--   Existing accounts whose names say rebate are used; otherwise they are created with accounting.migration_ensure_account.
--   A cron job accrues every active agreement as of the last month end on the 1st of each month.
-- * Claim at period end: accounting.create_vendor_credit (Dr Accounts Payable / Cr Supplier Rebates) or
--   accounting.create_credit_note (Dr Sales / Cr Accounts Receivable), or a cash journal, then the live accrual is
--   reversed, so the books carry exactly the claimed rebate. A claim can be voided through the existing void RPCs.

-- ============================================================ tables
CREATE TABLE accounting.rebate_agreements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  reference TEXT NOT NULL,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 2 AND 160),
  party_type TEXT NOT NULL CHECK (party_type IN ('supplier', 'customer')),
  vendor_id UUID REFERENCES accounting.vendors(id) ON DELETE RESTRICT,
  customer_id UUID REFERENCES accounting.customers(id) ON DELETE RESTRICT,
  period_start DATE NOT NULL,
  period_end DATE NOT NULL,
  basis TEXT NOT NULL DEFAULT 'value' CHECK (basis IN ('value', 'quantity')),
  scope TEXT NOT NULL DEFAULT 'all' CHECK (scope IN ('all', 'items', 'categories')),
  item_ids UUID[] NOT NULL DEFAULT '{}',
  category_ids UUID[] NOT NULL DEFAULT '{}',
  tier_mode TEXT NOT NULL DEFAULT 'retrospective' CHECK (tier_mode IN ('retrospective', 'incremental')),
  rate_type TEXT NOT NULL DEFAULT 'pct' CHECK (rate_type IN ('pct', 'per_unit')),
  accrual_method TEXT NOT NULL DEFAULT 'projected' CHECK (accrual_method IN ('projected', 'achieved')),
  settlement TEXT NOT NULL DEFAULT 'credit' CHECK (settlement IN ('credit', 'cash', 'offset')),
  auto_accrue BOOLEAN NOT NULL DEFAULT true,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('draft', 'active', 'claimed', 'cancelled')),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  note TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 2000),
  last_error TEXT,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, reference),
  CHECK (period_end > period_start),
  CHECK ((party_type = 'supplier' AND vendor_id IS NOT NULL AND customer_id IS NULL)
      OR (party_type = 'customer' AND customer_id IS NOT NULL AND vendor_id IS NULL))
);
CREATE INDEX rebate_agreements_tenant ON accounting.rebate_agreements (tenant_id, status, period_end);
CREATE INDEX rebate_agreements_vendor ON accounting.rebate_agreements (vendor_id) WHERE vendor_id IS NOT NULL;
CREATE INDEX rebate_agreements_customer ON accounting.rebate_agreements (customer_id) WHERE customer_id IS NOT NULL;

CREATE TABLE accounting.rebate_tiers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  agreement_id UUID NOT NULL REFERENCES accounting.rebate_agreements(id) ON DELETE CASCADE,
  threshold NUMERIC(18,4) NOT NULL CHECK (threshold >= 0),
  rate NUMERIC(14,4) NOT NULL CHECK (rate > 0),
  UNIQUE (agreement_id, threshold)
);

CREATE TABLE accounting.rebate_accruals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  agreement_id UUID NOT NULL REFERENCES accounting.rebate_agreements(id) ON DELETE CASCADE,
  as_of DATE NOT NULL,
  volume_value NUMERIC(18,2) NOT NULL DEFAULT 0,
  volume_qty NUMERIC(18,4) NOT NULL DEFAULT 0,
  basis_volume NUMERIC(18,4) NOT NULL DEFAULT 0,
  days_elapsed INT NOT NULL DEFAULT 0,
  days_total INT NOT NULL DEFAULT 0,
  projected_volume NUMERIC(18,4) NOT NULL DEFAULT 0,
  tier_reached INT NOT NULL DEFAULT 0,
  projected_tier INT NOT NULL DEFAULT 0,
  projected_rate NUMERIC(14,4),
  earned_to_date NUMERIC(18,2) NOT NULL DEFAULT 0,
  projected_rebate NUMERIC(18,2) NOT NULL DEFAULT 0,
  amount NUMERIC(18,2) NOT NULL DEFAULT 0 CHECK (amount >= 0),
  entry_id UUID REFERENCES accounting.journal_entries(id) ON DELETE SET NULL,
  reversed_at TIMESTAMPTZ,
  reversal_entry_id UUID REFERENCES accounting.journal_entries(id) ON DELETE SET NULL,
  reversed_reason TEXT CHECK (reversed_reason IN ('accrual', 'claim', 'cancel')),
  auto BOOLEAN NOT NULL DEFAULT false,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX rebate_accruals_agreement ON accounting.rebate_accruals (agreement_id, as_of DESC, created_at DESC);
CREATE UNIQUE INDEX rebate_accruals_one_live ON accounting.rebate_accruals (agreement_id) WHERE reversed_at IS NULL;

CREATE TABLE accounting.rebate_claims (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  agreement_id UUID NOT NULL REFERENCES accounting.rebate_agreements(id) ON DELETE CASCADE,
  claim_date DATE NOT NULL,
  method TEXT NOT NULL CHECK (method IN ('credit', 'cash', 'offset')),
  volume_value NUMERIC(18,2) NOT NULL DEFAULT 0,
  volume_qty NUMERIC(18,4) NOT NULL DEFAULT 0,
  tier_reached INT NOT NULL DEFAULT 0,
  computed_amount NUMERIC(18,2) NOT NULL DEFAULT 0,
  amount NUMERIC(18,2) NOT NULL CHECK (amount > 0),
  documents JSONB NOT NULL DEFAULT '[]',
  cash_account_id UUID REFERENCES accounting.accounts(id) ON DELETE SET NULL,
  entry_id UUID REFERENCES accounting.journal_entries(id) ON DELETE SET NULL,
  accrual_id UUID REFERENCES accounting.rebate_accruals(id) ON DELETE SET NULL,
  accrual_reversal_entry_id UUID REFERENCES accounting.journal_entries(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'settled' CHECK (status IN ('settled', 'voided')),
  note TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 1000),
  voided_at TIMESTAMPTZ,
  voided_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX rebate_claims_one_settled ON accounting.rebate_claims (agreement_id) WHERE status = 'settled';
CREATE INDEX rebate_claims_tenant ON accounting.rebate_claims (tenant_id, claim_date DESC);

-- ============================================================ journal source type
-- Allow journal entries with source_type 'rebate'. Appended to the live list so every other addition is kept.
DO $$
DECLARE
  v_def TEXT;
  v_list TEXT[];
BEGIN
  SELECT pg_get_constraintdef(oid) INTO v_def FROM pg_constraint
    WHERE conrelid = 'accounting.journal_entries'::regclass AND conname = 'journal_entries_source_type_check';
  v_list := (regexp_match(v_def, '''(\{[^}]*\})''::text\[\]'))[1]::text[];
  IF v_list IS NULL OR array_length(v_list, 1) < 10 THEN
    RAISE EXCEPTION 'Could not read the journal source types';
  END IF;
  IF NOT ('rebate' = ANY (v_list)) THEN
    v_list := array(SELECT DISTINCT x FROM unnest(v_list || 'rebate'::text) x ORDER BY x);
    ALTER TABLE accounting.journal_entries DROP CONSTRAINT journal_entries_source_type_check;
    EXECUTE format('ALTER TABLE accounting.journal_entries ADD CONSTRAINT journal_entries_source_type_check CHECK (source_type = ANY (%L::text[]))', v_list);
  END IF;
END;
$$;

-- ============================================================ who
CREATE FUNCTION accounting.rebate_is_member(p_tenant UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid());
$$;

-- Owners, admins, or anyone the Access Brain allows accounting.manage (and never someone it denies)
CREATE FUNCTION accounting.rebate_manager(p_tenant UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT accounting.rebate_is_member(p_tenant)
    AND access.gate(p_tenant, 'accounting.manage') <> 'deny'
    AND (accounting.fin_is_manager(p_tenant) OR access.gate(p_tenant, 'accounting.manage') = 'allow');
$$;

-- ============================================================ row level security
ALTER TABLE accounting.rebate_agreements ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.rebate_tiers ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.rebate_accruals ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.rebate_claims ENABLE ROW LEVEL SECURITY;
DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['rebate_agreements', 'rebate_tiers', 'rebate_accruals', 'rebate_claims'] LOOP
    EXECUTE format('CREATE POLICY members_read ON accounting.%I FOR SELECT TO authenticated USING (accounting.rebate_is_member(tenant_id))', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON accounting.%I TO authenticated', t);
    EXECUTE format('CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.audit_row()', t);
  END LOOP;
END;
$$;

-- ============================================================ helpers
-- Qualifying volume of an agreement from its start to p_as_of (never past its end): base currency, before tax
CREATE FUNCTION accounting.rebate_volume(p_agreement UUID, p_as_of DATE)
RETURNS TABLE (value NUMERIC, qty NUMERIC, docs INT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH a AS (SELECT * FROM accounting.rebate_agreements WHERE id = p_agreement),
  lines AS (
    SELECT b.id AS doc, round(coalesce(nullif(l->>'amount', '')::numeric, 0) * b.exchange_rate, 2) AS v,
      coalesce(nullif(l->>'quantity', '')::numeric, 0) AS q, nullif(l->>'item_id', '')::uuid AS item
    FROM a JOIN accounting.bills b ON b.tenant_id = a.tenant_id AND b.vendor_id = a.vendor_id
    CROSS JOIN LATERAL jsonb_array_elements(b.line_items) l
    WHERE a.party_type = 'supplier' AND b.status IN ('open', 'partial', 'paid')
      AND b.bill_date BETWEEN a.period_start AND least(p_as_of, a.period_end)
    UNION ALL
    SELECT i.id, round(coalesce(nullif(l->>'quantity', '')::numeric, 0) * coalesce(nullif(l->>'unit_price', '')::numeric, 0) * i.exchange_rate, 2),
      coalesce(nullif(l->>'quantity', '')::numeric, 0), nullif(l->>'item_id', '')::uuid
    FROM a JOIN accounting.invoices i ON i.tenant_id = a.tenant_id AND i.customer_id = a.customer_id
    CROSS JOIN LATERAL jsonb_array_elements(i.line_items) l
    WHERE a.party_type = 'customer' AND i.status IN ('sent', 'partial', 'paid')
      AND i.invoice_date BETWEEN a.period_start AND least(p_as_of, a.period_end)
  )
  SELECT coalesce(sum(x.v), 0), coalesce(sum(x.q), 0), count(DISTINCT x.doc)::int
  FROM lines x, a
  WHERE a.scope = 'all'
     OR (a.scope = 'items' AND x.item = ANY (a.item_ids))
     OR (a.scope = 'categories' AND EXISTS (SELECT 1 FROM inventory.items it WHERE it.id = x.item AND it.category_id = ANY (a.category_ids)));
$$;

-- The rebate a volume earns under an agreement's tiers, the tier reached and the gap to the next tier
CREATE FUNCTION accounting.rebate_calc(p_agreement UUID, p_value NUMERIC, p_qty NUMERIC)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a accounting.rebate_agreements;
  t RECORD;
  v_b NUMERIC;
  v_amount NUMERIC := 0;
  v_tier INT := 0;
  v_rate NUMERIC;
  v_next NUMERIC;
  v_next_rate NUMERIC;
  v_hi NUMERIC;
  n INT := 0;
BEGIN
  SELECT * INTO a FROM accounting.rebate_agreements WHERE id = p_agreement;
  p_value := coalesce(p_value, 0);
  p_qty := coalesce(p_qty, 0);
  v_b := CASE a.basis WHEN 'value' THEN p_value ELSE p_qty END;
  FOR t IN SELECT r.threshold, r.rate, lead(r.threshold) OVER (ORDER BY r.threshold) AS nxt
           FROM accounting.rebate_tiers r WHERE r.agreement_id = a.id ORDER BY r.threshold LOOP
    n := n + 1;
    IF v_b > 0 AND v_b >= t.threshold THEN
      v_tier := n;
      v_rate := t.rate;
      IF a.tier_mode = 'incremental' THEN
        -- Only the share of the volume inside this band earns this band's rate
        v_hi := CASE WHEN t.nxt IS NULL THEN v_b ELSE least(v_b, t.nxt) END;
        v_amount := v_amount + CASE a.rate_type
          WHEN 'pct' THEN p_value * ((v_hi - t.threshold) / v_b) * t.rate / 100
          ELSE p_qty * ((v_hi - t.threshold) / v_b) * t.rate END;
      END IF;
    ELSIF v_next IS NULL THEN
      v_next := t.threshold;
      v_next_rate := t.rate;
    END IF;
  END LOOP;
  IF a.tier_mode = 'retrospective' AND v_tier > 0 THEN
    v_amount := CASE a.rate_type WHEN 'pct' THEN p_value * v_rate / 100 ELSE p_qty * v_rate END;
  END IF;
  RETURN jsonb_build_object('value', round(p_value, 2), 'qty', round(p_qty, 4), 'basis_volume', round(v_b, 4),
    'tier', v_tier, 'rate', v_rate, 'amount', round(v_amount, 2), 'tiers', n,
    'next_threshold', v_next, 'next_rate', v_next_rate, 'gap', CASE WHEN v_next IS NULL THEN NULL ELSE round(v_next - v_b, 4) END);
END;
$$;

-- Where an agreement stands on a date: volume so far, the tier reached, the year-end projection and the accrual due
CREATE FUNCTION accounting.rebate_position(p_agreement UUID, p_as_of DATE)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a accounting.rebate_agreements;
  v_to DATE;
  v_total INT;
  v_elapsed INT;
  v_factor NUMERIC;
  v RECORD;
  v_actual JSONB;
  v_proj JSONB;
  v_accrual NUMERIC;
BEGIN
  SELECT * INTO a FROM accounting.rebate_agreements WHERE id = p_agreement;
  v_to := least(p_as_of, a.period_end);
  v_total := a.period_end - a.period_start + 1;
  v_elapsed := greatest(least(v_to, a.period_end) - a.period_start + 1, 0);
  SELECT * INTO v FROM accounting.rebate_volume(a.id, v_to);
  v_actual := accounting.rebate_calc(a.id, v.value, v.qty);
  v_factor := CASE WHEN v_elapsed = 0 THEN 0 WHEN v_elapsed >= v_total THEN 1 ELSE v_total::numeric / v_elapsed END;
  v_proj := accounting.rebate_calc(a.id, v.value * v_factor, v.qty * v_factor);
  v_accrual := CASE
    WHEN a.accrual_method = 'achieved' OR v_factor <= 1 THEN (v_actual->>'amount')::numeric
    WHEN (v_proj->>'amount')::numeric = 0 THEN 0
    ELSE round((v_proj->>'amount')::numeric / v_factor, 2) END;
  RETURN jsonb_build_object('as_of', v_to, 'days_elapsed', v_elapsed, 'days_total', v_total, 'docs', v.docs,
    'actual', v_actual, 'projected', v_proj, 'accrual', greatest(v_accrual, 0));
END;
$$;

-- The rebate accounts: existing accounts named rebate, else new system accounts on the first free code.
-- supplier: balance = Rebates Receivable (asset), pl = Supplier Rebates (expense)
-- customer: balance = Rebates Payable (liability), pl = Customer Rebates (revenue)
CREATE FUNCTION accounting.rebate_accounts(p_tenant UUID, p_party TEXT, OUT balance_id UUID, OUT pl_id UUID)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_bal_type TEXT := CASE p_party WHEN 'supplier' THEN 'asset' ELSE 'liability' END;
  v_pl_type TEXT := CASE p_party WHEN 'supplier' THEN 'expense' ELSE 'revenue' END;
  v_bal_name TEXT := CASE p_party WHEN 'supplier' THEN 'Rebates Receivable' ELSE 'Rebates Payable' END;
  v_pl_name TEXT := CASE p_party WHEN 'supplier' THEN 'Supplier Rebates' ELSE 'Customer Rebates' END;
  v_bal_codes TEXT[] := CASE p_party WHEN 'supplier' THEN ARRAY['1270', '1275', '1280', '1285'] ELSE ARRAY['2180', '2185', '2190', '2195'] END;
  v_pl_codes TEXT[] := CASE p_party WHEN 'supplier' THEN ARRAY['5060', '5070', '5080', '5090'] ELSE ARRAY['4060', '4070', '4080', '4090'] END;
  v_code TEXT;
BEGIN
  SELECT id INTO balance_id FROM accounting.accounts
    WHERE tenant_id = p_tenant AND type = v_bal_type AND is_active AND NOT is_cash AND name ~* 'rebate'
    ORDER BY (name ~* CASE p_party WHEN 'supplier' THEN 'receiv' ELSE 'payab' END) DESC, code LIMIT 1;
  IF balance_id IS NULL THEN
    SELECT x INTO v_code FROM unnest(v_bal_codes) x
      WHERE NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE tenant_id = p_tenant AND code = x) LIMIT 1;
    IF v_code IS NULL THEN RAISE EXCEPTION 'Add an account named % to the chart of accounts first', v_bal_name; END IF;
    balance_id := accounting.migration_ensure_account(p_tenant, v_code, v_bal_name, v_bal_type);
  END IF;
  SELECT id INTO pl_id FROM accounting.accounts
    WHERE tenant_id = p_tenant AND type = v_pl_type AND is_active AND NOT is_cash AND name ~* 'rebate'
    ORDER BY (name ~* CASE p_party WHEN 'supplier' THEN 'supplier|vendor|purchase' ELSE 'customer|sales' END) DESC, code LIMIT 1;
  IF pl_id IS NULL THEN
    SELECT x INTO v_code FROM unnest(v_pl_codes) x
      WHERE NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE tenant_id = p_tenant AND code = x) LIMIT 1;
    IF v_code IS NULL THEN RAISE EXCEPTION 'Add an account named % to the chart of accounts first', v_pl_name; END IF;
    pl_id := accounting.migration_ensure_account(p_tenant, v_code, v_pl_name, v_pl_type);
  END IF;
END;
$$;

-- Posts the mirror of an entry on a date (not before the entry), linked by reversal_of. Null if already reversed.
CREATE FUNCTION accounting.rebate_reverse(p_entry UUID, p_date DATE)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  e accounting.journal_entries;
  v_lines JSONB;
BEGIN
  SELECT * INTO e FROM accounting.journal_entries WHERE id = p_entry;
  IF NOT FOUND OR EXISTS (SELECT 1 FROM accounting.journal_entries WHERE reversal_of = p_entry) THEN RETURN NULL; END IF;
  SELECT jsonb_agg(jsonb_build_object('account_id', account_id, 'debit', credit, 'credit', debit, 'cost_center_id', cost_center_id))
    INTO v_lines FROM accounting.journal_lines WHERE entry_id = p_entry;
  RETURN accounting.insert_entry(e.tenant_id, greatest(p_date, e.entry_date), 'Reversal of #' || e.entry_number || ': ' || e.memo,
    e.source_type, e.source_id, e.id, v_lines);
END;
$$;

-- Reverses the live accrual of an agreement on a date. Returns the reversal entry (null if nothing was posted).
CREATE FUNCTION accounting.rebate_reverse_live(p_agreement UUID, p_date DATE, p_reason TEXT)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r accounting.rebate_accruals;
  v_rev UUID;
BEGIN
  SELECT * INTO r FROM accounting.rebate_accruals WHERE agreement_id = p_agreement AND reversed_at IS NULL FOR UPDATE;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF r.entry_id IS NOT NULL THEN v_rev := accounting.rebate_reverse(r.entry_id, p_date); END IF;
  UPDATE accounting.rebate_accruals SET reversed_at = now(), reversal_entry_id = v_rev, reversed_reason = p_reason WHERE id = r.id;
  RETURN v_rev;
END;
$$;

-- One accrual run, no gates (called by the RPC and by the monthly job)
CREATE FUNCTION accounting.rebate_accrue_core(p_agreement UUID, p_as_of DATE, p_auto BOOLEAN)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a accounting.rebate_agreements;
  prev accounting.rebate_accruals;
  v_as_of DATE;
  pos JSONB;
  v_amount NUMERIC;
  v_bal UUID;
  v_pl UUID;
  v_id UUID;
  v_entry UUID;
  v_party TEXT;
BEGIN
  SELECT * INTO a FROM accounting.rebate_agreements WHERE id = p_agreement FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF a.status <> 'active' THEN RAISE EXCEPTION 'Only an active agreement can accrue'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.rebate_tiers WHERE agreement_id = a.id) THEN RAISE EXCEPTION 'Add at least one tier first'; END IF;
  IF p_as_of IS NULL OR p_as_of < a.period_start THEN RAISE EXCEPTION 'Pick a date on or after the agreement starts (%)', a.period_start; END IF;
  v_as_of := least(p_as_of, a.period_end);
  SELECT * INTO prev FROM accounting.rebate_accruals WHERE agreement_id = a.id AND reversed_at IS NULL;
  IF prev.id IS NOT NULL AND prev.as_of > v_as_of THEN
    RAISE EXCEPTION 'There is already an accrual to %. Pick that date or later.', prev.as_of;
  END IF;

  pos := accounting.rebate_position(a.id, v_as_of);
  v_amount := round((pos->>'accrual')::numeric, 2);
  SELECT balance_id, pl_id INTO v_bal, v_pl FROM accounting.rebate_accounts(a.tenant_id, a.party_type);

  -- Reverse the previous accrual on the same date, so the ledger holds only the new cumulative figure
  IF prev.id IS NOT NULL THEN
    UPDATE accounting.rebate_accruals SET reversed_at = now(), reversed_reason = 'accrual',
      reversal_entry_id = CASE WHEN prev.entry_id IS NULL THEN NULL ELSE accounting.rebate_reverse(prev.entry_id, v_as_of) END
    WHERE id = prev.id;
  END IF;

  INSERT INTO accounting.rebate_accruals (tenant_id, agreement_id, as_of, volume_value, volume_qty, basis_volume, days_elapsed,
      days_total, projected_volume, tier_reached, projected_tier, projected_rate, earned_to_date, projected_rebate, amount,
      auto, created_by)
    VALUES (a.tenant_id, a.id, v_as_of, (pos->'actual'->>'value')::numeric, (pos->'actual'->>'qty')::numeric,
      (pos->'actual'->>'basis_volume')::numeric, (pos->>'days_elapsed')::int, (pos->>'days_total')::int,
      (pos->'projected'->>'basis_volume')::numeric, (pos->'actual'->>'tier')::int, (pos->'projected'->>'tier')::int,
      nullif(pos->'projected'->>'rate', '')::numeric, (pos->'actual'->>'amount')::numeric, (pos->'projected'->>'amount')::numeric,
      v_amount, coalesce(p_auto, false), auth.uid())
    RETURNING id INTO v_id;

  IF v_amount > 0 THEN
    v_party := CASE a.party_type WHEN 'supplier' THEN (SELECT name FROM accounting.vendors WHERE id = a.vendor_id)
      ELSE (SELECT name FROM accounting.customers WHERE id = a.customer_id) END;
    v_entry := accounting.insert_entry(a.tenant_id, v_as_of,
      format('Rebate accrual %s, %s, to %s', a.reference, v_party, to_char(v_as_of, 'DD Mon YYYY')), 'rebate', v_id, NULL,
      CASE a.party_type
        WHEN 'supplier' THEN jsonb_build_array(jsonb_build_object('account_id', v_bal, 'debit', v_amount, 'credit', 0),
                                               jsonb_build_object('account_id', v_pl, 'debit', 0, 'credit', v_amount))
        ELSE jsonb_build_array(jsonb_build_object('account_id', v_pl, 'debit', v_amount, 'credit', 0),
                               jsonb_build_object('account_id', v_bal, 'debit', 0, 'credit', v_amount)) END);
    UPDATE accounting.rebate_accruals SET entry_id = v_entry WHERE id = v_id;
  END IF;
  UPDATE accounting.rebate_agreements SET last_error = NULL, updated_at = now() WHERE id = a.id;
  RETURN v_id;
END;
$$;

CREATE FUNCTION accounting.rebate_tier_label(p_rate_type TEXT, p_rate NUMERIC)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE WHEN p_rate IS NULL THEN NULL
    WHEN p_rate_type = 'pct' THEN trim(trailing '.' FROM trim(trailing '0' FROM p_rate::text)) || '%'
    ELSE trim(trailing '.' FROM trim(trailing '0' FROM p_rate::text)) || ' per unit' END;
$$;

-- One agreement for lists, with where it stands today
CREATE FUNCTION accounting.rebate_row(p_id UUID)
RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT jsonb_build_object('id', a.id, 'reference', a.reference, 'name', a.name, 'party_type', a.party_type,
    'party_id', coalesce(a.vendor_id, a.customer_id),
    'party', coalesce((SELECT name FROM accounting.vendors WHERE id = a.vendor_id), (SELECT name FROM accounting.customers WHERE id = a.customer_id)),
    'period_start', a.period_start, 'period_end', a.period_end, 'basis', a.basis, 'scope', a.scope,
    'item_ids', to_jsonb(a.item_ids), 'category_ids', to_jsonb(a.category_ids), 'tier_mode', a.tier_mode, 'rate_type', a.rate_type,
    'accrual_method', a.accrual_method, 'settlement', a.settlement, 'auto_accrue', a.auto_accrue, 'status', a.status,
    'owner_id', a.owner_id, 'note', a.note, 'last_error', a.last_error, 'created_by', a.created_by, 'created_at', a.created_at,
    'ended', a.period_end < current_date,
    'tiers', coalesce((SELECT jsonb_agg(jsonb_build_object('threshold', t.threshold, 'rate', t.rate,
        'label', accounting.rebate_tier_label(a.rate_type, t.rate)) ORDER BY t.threshold)
      FROM accounting.rebate_tiers t WHERE t.agreement_id = a.id), '[]'),
    'position', CASE WHEN current_date < a.period_start THEN NULL ELSE accounting.rebate_position(a.id, current_date) END,
    'accrued', coalesce((SELECT r.amount FROM accounting.rebate_accruals r WHERE r.agreement_id = a.id AND r.reversed_at IS NULL), 0),
    'accrued_to', (SELECT r.as_of FROM accounting.rebate_accruals r WHERE r.agreement_id = a.id AND r.reversed_at IS NULL),
    'claim', (SELECT jsonb_build_object('id', c.id, 'amount', c.amount, 'claim_date', c.claim_date, 'method', c.method)
      FROM accounting.rebate_claims c WHERE c.agreement_id = a.id AND c.status = 'settled'),
    'has_postings', EXISTS (SELECT 1 FROM accounting.rebate_accruals r WHERE r.agreement_id = a.id AND r.entry_id IS NOT NULL)
      OR EXISTS (SELECT 1 FROM accounting.rebate_claims c WHERE c.agreement_id = a.id))
  FROM accounting.rebate_agreements a WHERE a.id = p_id;
$$;

-- ============================================================ RPCs
CREATE FUNCTION accounting.rebate_overview(p_tenant UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT accounting.rebate_is_member(p_tenant) THEN RAISE EXCEPTION 'Not found' USING ERRCODE = '42501'; END IF;
  RETURN jsonb_build_object(
    'currency', accounting.base_currency(p_tenant),
    'can_manage', accounting.rebate_manager(p_tenant),
    'agreements', coalesce((SELECT jsonb_agg(accounting.rebate_row(a.id)
        ORDER BY (a.status = 'active') DESC, a.period_end, a.reference) FROM accounting.rebate_agreements a WHERE a.tenant_id = p_tenant), '[]'),
    'stats', (SELECT jsonb_build_object(
        'active', count(*) FILTER (WHERE a.status = 'active'),
        'active_suppliers', count(*) FILTER (WHERE a.status = 'active' AND a.party_type = 'supplier'),
        'active_customers', count(*) FILTER (WHERE a.status = 'active' AND a.party_type = 'customer'),
        'to_claim', count(*) FILTER (WHERE a.status = 'active' AND a.period_end < current_date),
        'receivable', coalesce(sum(r.amount) FILTER (WHERE a.party_type = 'supplier'), 0),
        'payable', coalesce(sum(r.amount) FILTER (WHERE a.party_type = 'customer'), 0))
      FROM accounting.rebate_agreements a
      LEFT JOIN accounting.rebate_accruals r ON r.agreement_id = a.id AND r.reversed_at IS NULL
      WHERE a.tenant_id = p_tenant),
    'claimed', (SELECT jsonb_build_object(
        'supplier', coalesce(sum(c.amount) FILTER (WHERE a.party_type = 'supplier'), 0),
        'customer', coalesce(sum(c.amount) FILTER (WHERE a.party_type = 'customer'), 0),
        'count', count(*))
      FROM accounting.rebate_claims c JOIN accounting.rebate_agreements a ON a.id = c.agreement_id
      WHERE c.tenant_id = p_tenant AND c.status = 'settled' AND c.claim_date > current_date - 365),
    'vendors', coalesce((SELECT jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name) ORDER BY v.name)
      FROM accounting.vendors v WHERE v.tenant_id = p_tenant AND v.is_active), '[]'),
    'customers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) ORDER BY c.name)
      FROM accounting.customers c WHERE c.tenant_id = p_tenant AND c.is_active), '[]'),
    'items', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name, 'sku', x.sku, 'category_id', x.category_id) ORDER BY x.name)
      FROM (SELECT * FROM inventory.items i WHERE i.tenant_id = p_tenant ORDER BY i.name LIMIT 2000) x), '[]'),
    'categories', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) ORDER BY c.name)
      FROM inventory.categories c WHERE c.tenant_id = p_tenant), '[]'),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_active AND a.is_cash), '[]'),
    'people', grc.people(p_tenant));
END;
$$;

CREATE FUNCTION accounting.rebate_detail(p_tenant UUID, p_id UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a accounting.rebate_agreements;
BEGIN
  IF NOT accounting.rebate_is_member(p_tenant) THEN RAISE EXCEPTION 'Not found' USING ERRCODE = '42501'; END IF;
  SELECT * INTO a FROM accounting.rebate_agreements WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN accounting.rebate_row(a.id) || jsonb_build_object(
    'final', CASE WHEN a.period_end < current_date THEN accounting.rebate_position(a.id, a.period_end) END,
    'accruals', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'as_of', r.as_of, 'volume_value', r.volume_value,
        'volume_qty', r.volume_qty, 'basis_volume', r.basis_volume, 'projected_volume', r.projected_volume,
        'tier_reached', r.tier_reached, 'projected_tier', r.projected_tier, 'projected_rate', r.projected_rate,
        'earned_to_date', r.earned_to_date, 'projected_rebate', r.projected_rebate, 'amount', r.amount, 'auto', r.auto,
        'live', r.reversed_at IS NULL, 'reversed_reason', r.reversed_reason,
        'entry_number', (SELECT entry_number FROM accounting.journal_entries WHERE id = r.entry_id),
        'reversal_number', (SELECT entry_number FROM accounting.journal_entries WHERE id = r.reversal_entry_id),
        'created_by', r.created_by, 'created_at', r.created_at) ORDER BY r.as_of DESC, r.created_at DESC)
      FROM accounting.rebate_accruals r WHERE r.agreement_id = a.id), '[]'),
    'claims', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'claim_date', c.claim_date, 'method', c.method,
        'volume_value', c.volume_value, 'volume_qty', c.volume_qty, 'tier_reached', c.tier_reached,
        'computed_amount', c.computed_amount, 'amount', c.amount, 'documents', c.documents, 'status', c.status, 'note', c.note,
        'cash_account', (SELECT code || ' ' || name FROM accounting.accounts WHERE id = c.cash_account_id),
        'entry_number', (SELECT entry_number FROM accounting.journal_entries WHERE id = c.entry_id),
        'reversal_number', (SELECT entry_number FROM accounting.journal_entries WHERE id = c.accrual_reversal_entry_id),
        'voided_at', c.voided_at, 'created_by', c.created_by, 'created_at', c.created_at) ORDER BY c.created_at DESC)
      FROM accounting.rebate_claims c WHERE c.agreement_id = a.id), '[]'),
    -- Documents a claim can settle against: the party's posted bills or invoices with a balance
    'open_documents', coalesce(CASE a.party_type
      WHEN 'supplier' THEN (SELECT jsonb_agg(jsonb_build_object('id', b.id, 'number', b.bill_number, 'date', b.bill_date,
          'balance', b.amount - b.amount_paid, 'currency', b.currency, 'rate', b.exchange_rate) ORDER BY b.bill_date, b.bill_number)
        FROM accounting.bills b WHERE b.tenant_id = p_tenant AND b.vendor_id = a.vendor_id AND b.status IN ('open', 'partial')
          AND b.amount - b.amount_paid > 0)
      ELSE (SELECT jsonb_agg(jsonb_build_object('id', i.id, 'number', i.invoice_number, 'date', i.invoice_date,
          'balance', i.amount - i.amount_paid - i.amount_credited, 'currency', i.currency, 'rate', i.exchange_rate) ORDER BY i.invoice_date, i.invoice_number)
        FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.customer_id = a.customer_id AND i.status IN ('sent', 'partial')
          AND i.amount - i.amount_paid - i.amount_credited > 0) END, '[]'),
    'lock_date', (SELECT lock_date FROM accounting.settings WHERE tenant_id = p_tenant));
END;
$$;

-- p: {name, party_type, party_id, period_start, period_end, basis, scope, item_ids, category_ids, tier_mode, rate_type,
--     accrual_method, settlement, auto_accrue, owner_id, note, status ('active' or 'draft', new only), tiers: [{threshold, rate}]}
CREATE FUNCTION accounting.rebate_save(p_tenant UUID, p_id UUID, p JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a accounting.rebate_agreements;
  v_id UUID;
  v_party TEXT := p->>'party_type';
  v_party_id UUID := nullif(p->>'party_id', '')::uuid;
  v_start DATE := nullif(p->>'period_start', '')::date;
  v_end DATE := nullif(p->>'period_end', '')::date;
  v_items UUID[] := coalesce((SELECT array_agg(DISTINCT x::uuid) FROM jsonb_array_elements_text(coalesce(p->'item_ids', '[]')) x), '{}');
  v_cats UUID[] := coalesce((SELECT array_agg(DISTINCT x::uuid) FROM jsonb_array_elements_text(coalesce(p->'category_ids', '[]')) x), '{}');
  v_scope TEXT := coalesce(nullif(p->>'scope', ''), 'all');
  v_rate_type TEXT := coalesce(nullif(p->>'rate_type', ''), 'pct');
  v_tiers JSONB := coalesce(p->'tiers', '[]');
  v_owner UUID := nullif(p->>'owner_id', '')::uuid;
  v_next BIGINT;
  t JSONB;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_id IS NOT NULL THEN
    SELECT * INTO a FROM accounting.rebate_agreements WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    IF a.status NOT IN ('draft', 'active') THEN RAISE EXCEPTION 'A % agreement cannot be changed', a.status; END IF;
    IF (v_party, v_party_id) IS DISTINCT FROM (a.party_type, coalesce(a.vendor_id, a.customer_id))
       AND EXISTS (SELECT 1 FROM accounting.rebate_accruals WHERE agreement_id = a.id AND entry_id IS NOT NULL) THEN
      RAISE EXCEPTION 'The party cannot change once accruals are posted. Cancel this agreement and start a new one.';
    END IF;
  END IF;

  IF length(btrim(coalesce(p->>'name', ''))) < 2 THEN RAISE EXCEPTION 'Give the agreement a name'; END IF;
  IF coalesce(v_party, '') NOT IN ('supplier', 'customer') THEN RAISE EXCEPTION 'Choose a supplier or a customer rebate'; END IF;
  IF v_party = 'supplier' AND NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = v_party_id AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the supplier';
  END IF;
  IF v_party = 'customer' AND NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = v_party_id AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the customer';
  END IF;
  IF v_start IS NULL OR v_end IS NULL OR v_end <= v_start THEN RAISE EXCEPTION 'Choose a period whose end is after its start'; END IF;
  IF v_end - v_start > 1100 THEN RAISE EXCEPTION 'A rebate period can be at most three years'; END IF;
  IF coalesce(p->>'basis', 'value') NOT IN ('value', 'quantity') THEN RAISE EXCEPTION 'Choose value or quantity'; END IF;
  IF v_scope NOT IN ('all', 'items', 'categories') THEN RAISE EXCEPTION 'Choose what counts towards the rebate'; END IF;
  IF v_scope = 'items' AND (cardinality(v_items) = 0 OR EXISTS (SELECT 1 FROM unnest(v_items) x
      WHERE NOT EXISTS (SELECT 1 FROM inventory.items i WHERE i.id = x AND i.tenant_id = p_tenant))) THEN
    RAISE EXCEPTION 'Choose the items that count';
  END IF;
  IF v_scope = 'categories' AND (cardinality(v_cats) = 0 OR EXISTS (SELECT 1 FROM unnest(v_cats) x
      WHERE NOT EXISTS (SELECT 1 FROM inventory.categories c WHERE c.id = x AND c.tenant_id = p_tenant))) THEN
    RAISE EXCEPTION 'Choose the categories that count';
  END IF;
  IF coalesce(p->>'tier_mode', 'retrospective') NOT IN ('retrospective', 'incremental') THEN RAISE EXCEPTION 'Choose how tiers apply'; END IF;
  IF v_rate_type NOT IN ('pct', 'per_unit') THEN RAISE EXCEPTION 'Choose a percentage or an amount per unit'; END IF;
  IF coalesce(p->>'accrual_method', 'projected') NOT IN ('projected', 'achieved') THEN RAISE EXCEPTION 'Choose how to accrue'; END IF;
  IF coalesce(p->>'settlement', 'credit') NOT IN ('credit', 'cash', 'offset') THEN RAISE EXCEPTION 'Choose how it settles'; END IF;
  IF length(coalesce(p->>'note', '')) > 2000 THEN RAISE EXCEPTION 'The note is too long'; END IF;
  IF v_owner IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_owner) THEN
    RAISE EXCEPTION 'The owner must be a member of this company';
  END IF;
  IF jsonb_typeof(v_tiers) <> 'array' OR jsonb_array_length(v_tiers) = 0 THEN RAISE EXCEPTION 'Add at least one tier'; END IF;
  IF jsonb_array_length(v_tiers) > 12 THEN RAISE EXCEPTION 'An agreement can have at most 12 tiers'; END IF;
  FOR t IN SELECT x FROM jsonb_array_elements(v_tiers) x LOOP
    IF nullif(t->>'threshold', '') IS NULL OR (t->>'threshold')::numeric < 0 THEN RAISE EXCEPTION 'Each tier needs a threshold of zero or more'; END IF;
    IF nullif(t->>'rate', '') IS NULL OR (t->>'rate')::numeric <= 0 THEN RAISE EXCEPTION 'Each tier needs a rate above zero'; END IF;
    IF v_rate_type = 'pct' AND (t->>'rate')::numeric > 100 THEN RAISE EXCEPTION 'A rebate percentage cannot be above 100'; END IF;
  END LOOP;
  IF (SELECT count(DISTINCT (x->>'threshold')::numeric) FROM jsonb_array_elements(v_tiers) x) <> jsonb_array_length(v_tiers) THEN
    RAISE EXCEPTION 'Two tiers have the same threshold';
  END IF;

  IF p_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || 'rebate', 0));
    SELECT coalesce(max(substring(reference FROM '\d+$')::bigint), 0) + 1 INTO v_next
      FROM accounting.rebate_agreements WHERE tenant_id = p_tenant;
    INSERT INTO accounting.rebate_agreements (tenant_id, reference, name, party_type, vendor_id, customer_id, period_start, period_end,
        basis, scope, item_ids, category_ids, tier_mode, rate_type, accrual_method, settlement, auto_accrue, status, owner_id, note,
        created_by, updated_by)
      VALUES (p_tenant, 'RB-' || lpad(v_next::text, 4, '0'), btrim(p->>'name'), v_party,
        CASE WHEN v_party = 'supplier' THEN v_party_id END, CASE WHEN v_party = 'customer' THEN v_party_id END,
        v_start, v_end, coalesce(p->>'basis', 'value'), v_scope,
        CASE WHEN v_scope = 'items' THEN v_items ELSE '{}' END, CASE WHEN v_scope = 'categories' THEN v_cats ELSE '{}' END,
        coalesce(p->>'tier_mode', 'retrospective'), v_rate_type, coalesce(p->>'accrual_method', 'projected'),
        coalesce(p->>'settlement', 'credit'), coalesce((p->>'auto_accrue')::boolean, true),
        CASE WHEN p->>'status' = 'draft' THEN 'draft' ELSE 'active' END, v_owner, coalesce(btrim(p->>'note'), ''),
        auth.uid(), auth.uid())
      RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.rebate_agreements SET name = btrim(p->>'name'), party_type = v_party,
      vendor_id = CASE WHEN v_party = 'supplier' THEN v_party_id END, customer_id = CASE WHEN v_party = 'customer' THEN v_party_id END,
      period_start = v_start, period_end = v_end, basis = coalesce(p->>'basis', 'value'), scope = v_scope,
      item_ids = CASE WHEN v_scope = 'items' THEN v_items ELSE '{}' END, category_ids = CASE WHEN v_scope = 'categories' THEN v_cats ELSE '{}' END,
      tier_mode = coalesce(p->>'tier_mode', 'retrospective'), rate_type = v_rate_type,
      accrual_method = coalesce(p->>'accrual_method', 'projected'), settlement = coalesce(p->>'settlement', 'credit'),
      auto_accrue = coalesce((p->>'auto_accrue')::boolean, true), owner_id = v_owner, note = coalesce(btrim(p->>'note'), ''),
      updated_by = auth.uid(), updated_at = now()
    WHERE id = p_id;
    v_id := p_id;
    DELETE FROM accounting.rebate_tiers WHERE agreement_id = v_id;
  END IF;
  INSERT INTO accounting.rebate_tiers (tenant_id, agreement_id, threshold, rate)
    SELECT p_tenant, v_id, round((x->>'threshold')::numeric, 4), round((x->>'rate')::numeric, 4) FROM jsonb_array_elements(v_tiers) x;
  RETURN v_id;
END;
$$;

-- Accrue one agreement to a date (default today, capped at the period end). Reverses the previous accrual.
CREATE FUNCTION accounting.rebate_accrue(p_tenant UUID, p_id UUID, p_as_of DATE DEFAULT NULL)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.rebate_agreements WHERE id = p_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN accounting.rebate_accrue_core(p_id, coalesce(p_as_of, current_date), false);
END;
$$;

-- Accrue every active agreement to a date. Failures are reported per agreement and kept on it.
CREATE FUNCTION accounting.rebate_accrue_all(p_tenant UUID, p_as_of DATE DEFAULT NULL)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a RECORD;
  v_done INT := 0;
  v_failed JSONB := '[]';
  v_date DATE := coalesce(p_as_of, current_date);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  FOR a IN SELECT id, reference FROM accounting.rebate_agreements
           WHERE tenant_id = p_tenant AND status = 'active' AND period_start <= v_date ORDER BY reference LOOP
    BEGIN
      PERFORM accounting.rebate_accrue_core(a.id, v_date, false);
      v_done := v_done + 1;
    EXCEPTION WHEN OTHERS THEN
      v_failed := v_failed || jsonb_build_object('reference', a.reference, 'error', SQLERRM);
      UPDATE accounting.rebate_agreements SET last_error = left(SQLERRM, 500) WHERE id = a.id;
    END;
  END LOOP;
  RETURN jsonb_build_object('done', v_done, 'failed', v_failed);
END;
$$;

-- The monthly job: every active agreement set to accrue automatically, as of the last month end
CREATE FUNCTION accounting.rebate_monthly_run()
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a RECORD;
  v_month_end DATE := (date_trunc('month', current_date) - interval '1 day')::date;
  v_date DATE;
  n INT := 0;
BEGIN
  FOR a IN SELECT g.id, g.period_end FROM accounting.rebate_agreements g
           WHERE g.status = 'active' AND g.auto_accrue AND g.period_start <= v_month_end LOOP
    v_date := least(v_month_end, a.period_end);
    CONTINUE WHEN EXISTS (SELECT 1 FROM accounting.rebate_accruals r WHERE r.agreement_id = a.id AND r.reversed_at IS NULL AND r.as_of >= v_date);
    BEGIN
      PERFORM accounting.rebate_accrue_core(a.id, v_date, true);
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      UPDATE accounting.rebate_agreements SET last_error = left(SQLERRM, 500) WHERE id = a.id;
    END;
  END LOOP;
  RETURN n;
END;
$$;

-- Claim at period end. p: {date, amount (base currency, default the rebate earned), method, document_id, cash_account_id, note}
CREATE FUNCTION accounting.rebate_claim(p_tenant UUID, p_id UUID, p JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a accounting.rebate_agreements;
  pos JSONB;
  v_date DATE := coalesce(nullif(p->>'date', '')::date, current_date);
  v_method TEXT;
  v_computed NUMERIC;
  v_amount NUMERIC;
  v_bal UUID;
  v_pl UUID;
  v_claim UUID;
  v_docs JSONB := '[]';
  v_reason TEXT;
  v_left NUMERIC;
  v_take NUMERIC;
  v_doc_amount NUMERIC;
  v_doc UUID;
  v_cash UUID;
  v_entry UUID;
  v_live accounting.rebate_accruals;
  v_rev UUID;
  b accounting.bills;
  i accounting.invoices;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO a FROM accounting.rebate_agreements WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF a.status <> 'active' THEN RAISE EXCEPTION 'Only an active agreement can be claimed'; END IF;
  IF v_date < a.period_end THEN RAISE EXCEPTION 'Claim once the period has ended, on % or later', a.period_end; END IF;
  IF v_date > current_date THEN RAISE EXCEPTION 'The claim date cannot be in the future'; END IF;
  v_method := coalesce(nullif(p->>'method', ''), a.settlement);
  IF v_method NOT IN ('credit', 'cash', 'offset') THEN RAISE EXCEPTION 'Choose how the rebate settles'; END IF;
  IF length(coalesce(p->>'note', '')) > 1000 THEN RAISE EXCEPTION 'The note is too long'; END IF;

  pos := accounting.rebate_position(a.id, a.period_end);
  v_computed := (pos->'actual'->>'amount')::numeric;
  v_amount := round(coalesce(nullif(p->>'amount', '')::numeric, v_computed), 2);
  IF v_amount <= 0 THEN RAISE EXCEPTION 'No rebate was earned, so there is nothing to claim. Cancel the agreement instead.'; END IF;
  SELECT balance_id, pl_id INTO v_bal, v_pl FROM accounting.rebate_accounts(p_tenant, a.party_type);
  v_reason := format('Rebate %s, %s to %s', a.reference, to_char(a.period_start, 'DD Mon YYYY'), to_char(a.period_end, 'DD Mon YYYY'));

  INSERT INTO accounting.rebate_claims (tenant_id, agreement_id, claim_date, method, volume_value, volume_qty, tier_reached,
      computed_amount, amount, note, created_by)
    VALUES (p_tenant, a.id, v_date, v_method, (pos->'actual'->>'value')::numeric, (pos->'actual'->>'qty')::numeric,
      (pos->'actual'->>'tier')::int, v_computed, v_amount, coalesce(btrim(p->>'note'), ''), auth.uid())
    RETURNING id INTO v_claim;

  IF v_method = 'cash' THEN
    v_cash := nullif(p->>'cash_account_id', '')::uuid;
    IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = v_cash AND tenant_id = p_tenant AND is_active AND is_cash) THEN
      RAISE EXCEPTION 'Choose the bank or cash account';
    END IF;
    v_entry := accounting.insert_entry(p_tenant, v_date,
      CASE a.party_type WHEN 'supplier' THEN 'Rebate received ' ELSE 'Rebate paid ' END || a.reference, 'rebate', v_claim, NULL,
      CASE a.party_type
        WHEN 'supplier' THEN jsonb_build_array(jsonb_build_object('account_id', v_cash, 'debit', v_amount, 'credit', 0),
                                               jsonb_build_object('account_id', v_pl, 'debit', 0, 'credit', v_amount))
        ELSE jsonb_build_array(jsonb_build_object('account_id', v_pl, 'debit', v_amount, 'credit', 0),
                               jsonb_build_object('account_id', v_cash, 'debit', 0, 'credit', v_amount)) END);
  ELSE
    -- credit: one chosen document. offset: the party's open documents, oldest first, until the rebate is used up.
    v_left := v_amount;
    IF a.party_type = 'supplier' THEN
      FOR b IN SELECT * FROM accounting.bills x WHERE x.tenant_id = p_tenant AND x.vendor_id = a.vendor_id
               AND x.status IN ('open', 'partial') AND x.amount - x.amount_paid > 0
               AND (v_method = 'offset' OR x.id = nullif(p->>'document_id', '')::uuid)
               ORDER BY coalesce(x.due_date, x.bill_date), x.bill_date, x.bill_number LOOP
        EXIT WHEN v_left <= 0;
        v_take := least(v_left, round((b.amount - b.amount_paid) * b.exchange_rate, 2));
        v_doc_amount := CASE WHEN v_take = round((b.amount - b.amount_paid) * b.exchange_rate, 2) THEN b.amount - b.amount_paid
                             ELSE round(v_take / b.exchange_rate, 2) END;
        IF v_method = 'credit' AND v_take < v_left THEN
          RAISE EXCEPTION 'Bill % has % left to pay, less than the rebate. Choose offset to spread it, or a smaller amount.', b.bill_number, b.amount - b.amount_paid;
        END IF;
        v_doc := accounting.create_vendor_credit(p_tenant, b.id, v_date, v_doc_amount, v_pl, v_reason);
        v_docs := v_docs || jsonb_build_object('kind', 'vendor_credit', 'id', v_doc, 'document_id', b.id, 'document_number', b.bill_number,
          'number', (SELECT credit_number FROM accounting.vendor_credits WHERE id = v_doc), 'amount', v_doc_amount, 'currency', b.currency, 'base', v_take);
        v_left := v_left - v_take;
      END LOOP;
    ELSE
      FOR i IN SELECT * FROM accounting.invoices x WHERE x.tenant_id = p_tenant AND x.customer_id = a.customer_id
               AND x.status IN ('sent', 'partial') AND x.amount - x.amount_paid - x.amount_credited > 0
               AND (v_method = 'offset' OR x.id = nullif(p->>'document_id', '')::uuid)
               ORDER BY coalesce(x.due_date, x.invoice_date), x.invoice_date, x.invoice_number LOOP
        EXIT WHEN v_left <= 0;
        v_take := least(v_left, round((i.amount - i.amount_paid - i.amount_credited) * i.exchange_rate, 2));
        v_doc_amount := CASE WHEN v_take = round((i.amount - i.amount_paid - i.amount_credited) * i.exchange_rate, 2)
                             THEN i.amount - i.amount_paid - i.amount_credited ELSE round(v_take / i.exchange_rate, 2) END;
        IF v_method = 'credit' AND v_take < v_left THEN
          RAISE EXCEPTION 'Invoice % has % left to pay, less than the rebate. Choose offset to spread it, or a smaller amount.', i.invoice_number, i.amount - i.amount_paid - i.amount_credited;
        END IF;
        v_doc := accounting.create_credit_note(p_tenant, i.id, v_date, v_doc_amount, v_reason);
        v_docs := v_docs || jsonb_build_object('kind', 'credit_note', 'id', v_doc, 'document_id', i.id, 'document_number', i.invoice_number,
          'number', (SELECT credit_number FROM accounting.credit_notes WHERE id = v_doc), 'amount', v_doc_amount, 'currency', i.currency, 'base', v_take);
        v_left := v_left - v_take;
      END LOOP;
    END IF;
    IF jsonb_array_length(v_docs) = 0 THEN
      RAISE EXCEPTION '%', CASE WHEN v_method = 'credit'
        THEN CASE a.party_type WHEN 'supplier' THEN 'Choose an open bill from this supplier' ELSE 'Choose an open invoice for this customer' END
        ELSE CASE a.party_type WHEN 'supplier' THEN 'This supplier has no open bills to offset against. Settle in cash instead.'
                               ELSE 'This customer has no open invoices to offset against. Settle in cash instead.' END END;
    END IF;
    IF v_left > 0 THEN
      RAISE EXCEPTION 'Open % come to less than the rebate. Settle in cash, or claim a smaller amount.',
        CASE a.party_type WHEN 'supplier' THEN 'bills' ELSE 'invoices' END;
    END IF;
  END IF;

  -- The claim replaces the estimate: reverse the live accrual on the claim date
  SELECT * INTO v_live FROM accounting.rebate_accruals WHERE agreement_id = a.id AND reversed_at IS NULL;
  v_rev := accounting.rebate_reverse_live(a.id, v_date, 'claim');
  UPDATE accounting.rebate_claims SET documents = v_docs, cash_account_id = v_cash, entry_id = v_entry,
    accrual_id = v_live.id, accrual_reversal_entry_id = v_rev WHERE id = v_claim;
  UPDATE accounting.rebate_agreements SET status = 'claimed', last_error = NULL, updated_by = auth.uid(), updated_at = now() WHERE id = a.id;
  RETURN v_claim;
END;
$$;

-- Undo a claim: voids its vendor credits or credit notes, or reverses its cash journal, and reopens the agreement.
-- Accrue again afterwards to put the estimate back.
CREATE FUNCTION accounting.rebate_void_claim(p_tenant UUID, p_claim UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c accounting.rebate_claims;
  d JSONB;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM accounting.rebate_claims WHERE id = p_claim AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF c.status <> 'settled' THEN RAISE EXCEPTION 'This claim is already voided'; END IF;
  FOR d IN SELECT x FROM jsonb_array_elements(c.documents) x LOOP
    IF d->>'kind' = 'vendor_credit' AND EXISTS (SELECT 1 FROM accounting.vendor_credits WHERE id = (d->>'id')::uuid AND voided_at IS NULL) THEN
      PERFORM accounting.void_vendor_credit(p_tenant, (d->>'id')::uuid);
    ELSIF d->>'kind' = 'credit_note' AND EXISTS (SELECT 1 FROM accounting.credit_notes WHERE id = (d->>'id')::uuid AND voided_at IS NULL) THEN
      PERFORM accounting.void_credit_note(p_tenant, (d->>'id')::uuid);
    END IF;
  END LOOP;
  IF c.entry_id IS NOT NULL THEN PERFORM accounting.rebate_reverse(c.entry_id, current_date); END IF;
  UPDATE accounting.rebate_claims SET status = 'voided', voided_at = now(), voided_by = auth.uid() WHERE id = c.id;
  UPDATE accounting.rebate_agreements SET status = 'active', updated_by = auth.uid(), updated_at = now() WHERE id = c.agreement_id;
END;
$$;

-- draft -> active, active -> draft or cancelled (the live accrual is reversed), cancelled -> active
CREATE FUNCTION accounting.rebate_set_status(p_tenant UUID, p_id UUID, p_status TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a accounting.rebate_agreements;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO a FROM accounting.rebate_agreements WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF (a.status, p_status) IN (('draft', 'active'), ('cancelled', 'active')) THEN
    NULL;
  ELSIF a.status = 'active' AND p_status IN ('draft', 'cancelled') THEN
    PERFORM accounting.rebate_reverse_live(a.id, current_date, 'cancel');
  ELSE
    RAISE EXCEPTION 'A % agreement cannot be marked %', a.status, coalesce(p_status, 'that');
  END IF;
  UPDATE accounting.rebate_agreements SET status = p_status, last_error = NULL, updated_by = auth.uid(), updated_at = now() WHERE id = a.id;
END;
$$;

-- Delete path: an agreement with nothing posted to the ledger and no claims
CREATE FUNCTION accounting.rebate_delete(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.rebate_agreements WHERE id = p_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF EXISTS (SELECT 1 FROM accounting.rebate_accruals WHERE agreement_id = p_id AND entry_id IS NOT NULL)
     OR EXISTS (SELECT 1 FROM accounting.rebate_claims WHERE agreement_id = p_id) THEN
    RAISE EXCEPTION 'This agreement has journals or claims. Cancel it instead, so the history stays.';
  END IF;
  DELETE FROM accounting.rebate_agreements WHERE id = p_id AND tenant_id = p_tenant;
END;
$$;

-- ============================================================ grants
REVOKE EXECUTE ON FUNCTION accounting.rebate_volume(UUID, DATE), accounting.rebate_calc(UUID, NUMERIC, NUMERIC),
  accounting.rebate_position(UUID, DATE), accounting.rebate_accounts(UUID, TEXT), accounting.rebate_reverse(UUID, DATE),
  accounting.rebate_reverse_live(UUID, DATE, TEXT), accounting.rebate_accrue_core(UUID, DATE, BOOLEAN),
  accounting.rebate_row(UUID), accounting.rebate_monthly_run()
  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.rebate_is_member(UUID), accounting.rebate_manager(UUID),
  accounting.rebate_overview(UUID), accounting.rebate_detail(UUID, UUID), accounting.rebate_save(UUID, UUID, JSONB),
  accounting.rebate_accrue(UUID, UUID, DATE), accounting.rebate_accrue_all(UUID, DATE), accounting.rebate_claim(UUID, UUID, JSONB),
  accounting.rebate_void_claim(UUID, UUID), accounting.rebate_set_status(UUID, UUID, TEXT), accounting.rebate_delete(UUID, UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.rebate_is_member(UUID), accounting.rebate_manager(UUID),
  accounting.rebate_overview(UUID), accounting.rebate_detail(UUID, UUID), accounting.rebate_save(UUID, UUID, JSONB),
  accounting.rebate_accrue(UUID, UUID, DATE), accounting.rebate_accrue_all(UUID, DATE), accounting.rebate_claim(UUID, UUID, JSONB),
  accounting.rebate_void_claim(UUID, UUID), accounting.rebate_set_status(UUID, UUID, TEXT), accounting.rebate_delete(UUID, UUID)
  TO authenticated;

-- Accrue on the 1st of each month, as of the month just ended
SELECT cron.schedule('rebate-monthly-accrual', '10 5 1 * *', 'SELECT accounting.rebate_monthly_run()');

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
NOTIFY pgrst, 'reload schema';
