-- 8680: finance round 2 (SAP gap follow-ups)
--   1. Suggested defaults: pc_suggest reads past tagged lines and proposes a cost centre
--      for each customer, supplier and account that has none; pc_apply_suggestions sets them.
--   2. Product defaults: inventory.items.default_cost_center_id. An invoice with no cost
--      centre of its own and no customer default takes the products' cost centre when all
--      its products agree. Till sales are invoices, so tills are covered too.
--   5. Margin report: margin_analysis by product, customer, region or cost centre.
--      Cost is the invoice's real cost of sales where it was posted, else the item's cost now.
--   7. Internal orders: a budget for a one-off job. Expenses and bills are charged to it;
--      their journal lines carry dims.internal_order. Spent vs budget per order.
-- Already live, not rebuilt here: standard cost (8480), parallel ledgers (8001), grants,
-- cash pooling database side (treasury.pool_*).

-- ---------------------------------------------------------------- columns
ALTER TABLE inventory.items
  ADD COLUMN IF NOT EXISTS default_cost_center_id UUID REFERENCES accounting.cost_centers(id) ON DELETE SET NULL;
ALTER TABLE accounting.customers ADD COLUMN IF NOT EXISTS region TEXT;
DO $$ BEGIN
  ALTER TABLE accounting.customers ADD CONSTRAINT customers_region_len CHECK (region IS NULL OR char_length(region) <= 60);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE TABLE IF NOT EXISTS accounting.internal_orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code TEXT NOT NULL CHECK (char_length(code) BETWEEN 1 AND 30),
  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 120),
  budget NUMERIC NOT NULL DEFAULT 0 CHECK (budget >= 0),
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  cost_center_id UUID REFERENCES accounting.cost_centers(id) ON DELETE SET NULL,
  start_date DATE,
  end_date DATE,
  notes TEXT CHECK (notes IS NULL OR char_length(notes) <= 1000),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  closed_at TIMESTAMPTZ,
  CHECK (end_date IS NULL OR start_date IS NULL OR end_date >= start_date),
  UNIQUE (tenant_id, code)
);
ALTER TABLE accounting.internal_orders ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.internal_orders FROM PUBLIC, anon, authenticated;

ALTER TABLE accounting.expenses
  ADD COLUMN IF NOT EXISTS internal_order_id UUID REFERENCES accounting.internal_orders(id) ON DELETE SET NULL;
ALTER TABLE accounting.bills
  ADD COLUMN IF NOT EXISTS internal_order_id UUID REFERENCES accounting.internal_orders(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS expenses_internal_order_idx ON accounting.expenses (internal_order_id) WHERE internal_order_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS bills_internal_order_idx ON accounting.bills (internal_order_id) WHERE internal_order_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS journal_lines_internal_order_idx ON accounting.journal_lines ((dims->>'internal_order'))
  WHERE dims ? 'internal_order';

-- A closed order, or one from another company, can't take new costs
CREATE OR REPLACE FUNCTION accounting.io_doc_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_status TEXT;
BEGIN
  IF NEW.internal_order_id IS NULL THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND NEW.internal_order_id IS NOT DISTINCT FROM OLD.internal_order_id THEN RETURN NEW; END IF;
  SELECT status INTO v_status FROM accounting.internal_orders
   WHERE id = NEW.internal_order_id AND tenant_id = NEW.tenant_id;
  IF v_status IS NULL THEN RAISE EXCEPTION 'Internal order not found'; END IF;
  IF v_status <> 'open' THEN RAISE EXCEPTION 'This internal order is closed. Reopen it to add costs.'; END IF;
  RETURN NEW;
END $function$;

DROP TRIGGER IF EXISTS b_io_guard ON accounting.expenses;
CREATE TRIGGER b_io_guard BEFORE INSERT OR UPDATE OF internal_order_id ON accounting.expenses
  FOR EACH ROW EXECUTE FUNCTION accounting.io_doc_guard();
DROP TRIGGER IF EXISTS b_io_guard ON accounting.bills;
CREATE TRIGGER b_io_guard BEFORE INSERT OR UPDATE OF internal_order_id ON accounting.bills
  FOR EACH ROW EXECUTE FUNCTION accounting.io_doc_guard();

-- ---------------------------------------------------------------- derivation
-- The internal order an entry belongs to (expense or bill only)
CREATE OR REPLACE FUNCTION accounting.io_for_entry(p_tenant UUID, p_entry UUID)
RETURNS UUID
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT CASE e.source_type
    WHEN 'expense' THEN (SELECT x.internal_order_id FROM accounting.expenses x WHERE x.id = e.source_id AND x.tenant_id = p_tenant)
    WHEN 'bill' THEN (SELECT b.internal_order_id FROM accounting.bills b WHERE b.id = e.source_id AND b.tenant_id = p_tenant)
  END
  FROM accounting.journal_entries e WHERE e.id = p_entry AND e.tenant_id = p_tenant;
$function$;

-- The one cost centre every product on an invoice agrees on, if any
CREATE OR REPLACE FUNCTION accounting.pc_items_cc(p_tenant UUID, p_invoice UUID)
RETURNS UUID
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT CASE WHEN count(*) > 0 AND count(*) = count(it.default_cost_center_id)
                   AND count(DISTINCT it.default_cost_center_id) = 1
              THEN (array_agg(it.default_cost_center_id))[1] END
  FROM accounting.invoices i
  CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(i.line_items) = 'array' THEN i.line_items ELSE '[]'::jsonb END) li
  LEFT JOIN inventory.items it ON it.tenant_id = p_tenant
   AND (li->>'item_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
   AND it.id = (li->>'item_id')::uuid
  WHERE i.id = p_invoice AND i.tenant_id = p_tenant;
$function$;

CREATE OR REPLACE FUNCTION accounting.pc_derive(p_tenant uuid, p_entry uuid, p_account uuid)
RETURNS uuid
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  e RECORD;
  v_cc UUID;
  v_invoice UUID;
  v_bill UUID;
  v_io UUID;
BEGIN
  SELECT source_type, source_id INTO e FROM accounting.journal_entries WHERE id = p_entry AND tenant_id = p_tenant;
  IF FOUND AND e.source_id IS NOT NULL THEN
    IF e.source_type IN ('invoice', 'invoice_cost', 'revenue') THEN
      v_invoice := e.source_id;
    ELSIF e.source_type = 'credit_note' THEN
      SELECT invoice_id INTO v_invoice FROM accounting.credit_notes WHERE id = e.source_id AND tenant_id = p_tenant;
    ELSIF e.source_type = 'payment' THEN
      SELECT invoice_id, bill_id INTO v_invoice, v_bill FROM accounting.payments WHERE id = e.source_id AND tenant_id = p_tenant;
    ELSIF e.source_type = 'bill' THEN
      v_bill := e.source_id;
    ELSIF e.source_type = 'vendor_credit' THEN
      SELECT bill_id INTO v_bill FROM accounting.vendor_credits WHERE id = e.source_id AND tenant_id = p_tenant;
    ELSIF e.source_type = 'expense' THEN
      SELECT cost_center_id INTO v_cc FROM accounting.expenses WHERE id = e.source_id AND tenant_id = p_tenant;
    ELSIF e.source_type IN ('asset', 'depreciation') THEN
      SELECT cost_center_id INTO v_cc FROM accounting.fixed_assets WHERE id = e.source_id AND tenant_id = p_tenant;
    END IF;
    IF v_cc IS NULL AND v_invoice IS NOT NULL THEN
      SELECT coalesce(i.cost_center_id, c.default_cost_center_id) INTO v_cc
        FROM accounting.invoices i LEFT JOIN accounting.customers c ON c.id = i.customer_id
        WHERE i.id = v_invoice AND i.tenant_id = p_tenant;
      IF v_cc IS NULL THEN v_cc := accounting.pc_items_cc(p_tenant, v_invoice); END IF;
    END IF;
    IF v_cc IS NULL AND e.source_type IN ('expense', 'bill') THEN
      v_io := accounting.io_for_entry(p_tenant, p_entry);
      IF v_io IS NOT NULL THEN
        SELECT cost_center_id INTO v_cc FROM accounting.internal_orders WHERE id = v_io AND tenant_id = p_tenant;
      END IF;
    END IF;
    IF v_cc IS NULL AND v_bill IS NOT NULL THEN
      SELECT v.default_cost_center_id INTO v_cc
        FROM accounting.bills b JOIN accounting.vendors v ON v.id = b.vendor_id
        WHERE b.id = v_bill AND b.tenant_id = p_tenant;
    END IF;
  END IF;
  IF v_cc IS NULL THEN
    SELECT cost_center_id INTO v_cc FROM accounting.cost_center_account_defaults
      WHERE tenant_id = p_tenant AND account_id = p_account;
  END IF;
  IF v_cc IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.cost_centers
      WHERE id = v_cc AND tenant_id = p_tenant AND is_active) THEN
    RETURN NULL;
  END IF;
  RETURN v_cc;
END $function$;

CREATE OR REPLACE FUNCTION accounting.pc_tag_line()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_io UUID;
BEGIN
  IF NEW.cost_center_id IS NULL THEN
    NEW.cost_center_id := accounting.pc_derive(NEW.tenant_id, NEW.entry_id, NEW.account_id);
  END IF;
  IF NEW.dims IS NULL OR NOT (NEW.dims ? 'internal_order') THEN
    v_io := accounting.io_for_entry(NEW.tenant_id, NEW.entry_id);
    IF v_io IS NOT NULL THEN
      NEW.dims := coalesce(NEW.dims, '{}'::jsonb) || jsonb_build_object('internal_order', v_io);
    END IF;
  END IF;
  RETURN NEW;
END $function$;

-- Posted lines stay locked. Exceptions, only inside pc_fill / io_assign (setting on):
-- adding a missing cost centre, and adding a missing internal order. Nothing else may change.
CREATE OR REPLACE FUNCTION accounting.protect_journal()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenants WHERE id = OLD.tenant_id) THEN
    RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
  END IF;
  IF TG_OP = 'UPDATE' AND TG_TABLE_NAME = 'journal_lines'
     AND current_setting('erpjoy.pc_fill', true) = 'on'
     AND (to_jsonb(NEW) - 'cost_center_id' - 'dims') = (to_jsonb(OLD) - 'cost_center_id' - 'dims')
     AND (OLD.cost_center_id IS NULL OR NEW.cost_center_id IS NOT DISTINCT FROM OLD.cost_center_id)
     AND (coalesce(NEW.dims, '{}'::jsonb) - 'internal_order') = (coalesce(OLD.dims, '{}'::jsonb) - 'internal_order')
     AND (NOT (coalesce(OLD.dims, '{}'::jsonb) ? 'internal_order')
          OR NEW.dims->'internal_order' IS NOT DISTINCT FROM OLD.dims->'internal_order')
     AND NOT (NEW.cost_center_id IS NOT DISTINCT FROM OLD.cost_center_id
              AND NEW.dims IS NOT DISTINCT FROM OLD.dims) THEN
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'Posted journal entries can''t be changed or deleted. Post a reversing entry instead.';
END $function$;

-- ---------------------------------------------------------------- defaults (+ products, + region)
CREATE OR REPLACE FUNCTION accounting.pc_defaults(p_tenant UUID)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'customers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'cost_center_id', default_cost_center_id, 'region', region) ORDER BY name)
       FROM accounting.customers WHERE tenant_id = p_tenant AND is_active), '[]'),
    'vendors', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'cost_center_id', default_cost_center_id) ORDER BY name)
       FROM accounting.vendors WHERE tenant_id = p_tenant), '[]'),
    'items', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'sku', sku, 'cost_center_id', default_cost_center_id) ORDER BY name)
       FROM inventory.items WHERE tenant_id = p_tenant), '[]'),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'code', a.code, 'name', a.name, 'type', a.type, 'cost_center_id', d.cost_center_id) ORDER BY a.code)
       FROM accounting.accounts a LEFT JOIN accounting.cost_center_account_defaults d ON d.tenant_id = p_tenant AND d.account_id = a.id
       WHERE a.tenant_id = p_tenant AND a.type IN ('income', 'revenue', 'expense', 'cost_of_sales', 'other_income', 'other_expense')), '[]'));
END $function$;

CREATE OR REPLACE FUNCTION accounting.pc_set_default(p_tenant UUID, p_kind TEXT, p_id UUID, p_cost_center UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_cost_center IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.cost_centers
      WHERE id = p_cost_center AND tenant_id = p_tenant AND is_active) THEN
    RAISE EXCEPTION 'Cost centre not found';
  END IF;
  IF p_kind = 'customer' THEN
    UPDATE accounting.customers SET default_cost_center_id = p_cost_center WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'vendor' THEN
    UPDATE accounting.vendors SET default_cost_center_id = p_cost_center WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'item' THEN
    UPDATE inventory.items SET default_cost_center_id = p_cost_center WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'account' THEN
    IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_id AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Account not found';
    END IF;
    IF p_cost_center IS NULL THEN
      DELETE FROM accounting.cost_center_account_defaults WHERE tenant_id = p_tenant AND account_id = p_id;
    ELSE
      INSERT INTO accounting.cost_center_account_defaults (tenant_id, account_id, cost_center_id, updated_by)
        VALUES (p_tenant, p_id, p_cost_center, auth.uid())
        ON CONFLICT (tenant_id, account_id) DO UPDATE SET cost_center_id = EXCLUDED.cost_center_id,
          updated_by = EXCLUDED.updated_by, updated_at = now();
    END IF;
  ELSE
    RAISE EXCEPTION 'Choose a customer, supplier, product or account';
  END IF;
  IF NOT FOUND AND p_kind <> 'account' THEN RAISE EXCEPTION 'Not found'; END IF;
END $function$;

CREATE OR REPLACE FUNCTION accounting.customer_set_region(p_tenant UUID, p_customer UUID, p_region TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF char_length(btrim(coalesce(p_region, ''))) > 60 THEN RAISE EXCEPTION 'Keep the region under 60 characters'; END IF;
  UPDATE accounting.customers SET region = nullif(btrim(p_region), '') WHERE id = p_customer AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Customer not found'; END IF;
END $function$;

-- ---------------------------------------------------------------- 1. suggested defaults
-- For each customer / supplier / account with no default: the cost centre most of its past
-- tagged lines used, when it was used at least 3 times and on at least 60% of them.
CREATE OR REPLACE FUNCTION accounting.pc_suggest(p_tenant UUID)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((
    WITH tagged AS (
      SELECT l.account_id, l.cost_center_id, e.source_type, e.source_id
      FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id
      WHERE l.tenant_id = p_tenant AND l.cost_center_id IS NOT NULL
    ), owners AS (
      SELECT 'customer' kind, i.customer_id id, t.cost_center_id cc FROM tagged t
        JOIN accounting.invoices i ON i.id = t.source_id AND i.tenant_id = p_tenant
        WHERE t.source_type IN ('invoice', 'invoice_cost', 'revenue') AND i.customer_id IS NOT NULL
      UNION ALL
      SELECT 'vendor', b.vendor_id, t.cost_center_id FROM tagged t
        JOIN accounting.bills b ON b.id = t.source_id AND b.tenant_id = p_tenant
        WHERE t.source_type = 'bill' AND b.vendor_id IS NOT NULL
      UNION ALL
      SELECT 'account', t.account_id, t.cost_center_id FROM tagged t
        JOIN accounting.accounts a ON a.id = t.account_id
        WHERE a.type IN ('income', 'revenue', 'expense', 'cost_of_sales', 'other_income', 'other_expense')
    ), counts AS (
      SELECT kind, id, cc, count(*) n, sum(count(*)) OVER (PARTITION BY kind, id) total,
             row_number() OVER (PARTITION BY kind, id ORDER BY count(*) DESC) rn
      FROM owners GROUP BY kind, id, cc
    ), picks AS (
      SELECT c.kind, c.id, c.cc, c.n, c.total FROM counts c
      JOIN accounting.cost_centers k ON k.id = c.cc AND k.tenant_id = p_tenant AND k.is_active
      WHERE c.rn = 1 AND c.n >= 3 AND c.n::numeric / c.total >= 0.6
    )
    SELECT jsonb_agg(jsonb_build_object('kind', p.kind, 'id', p.id, 'name', x.name,
             'cost_center_id', p.cc, 'cost_center', (SELECT code || ' ' || name FROM accounting.cost_centers WHERE id = p.cc),
             'uses', p.n, 'share', round(100 * p.n / p.total)) ORDER BY p.kind, x.name)
    FROM picks p
    CROSS JOIN LATERAL (
      SELECT CASE p.kind
        WHEN 'customer' THEN (SELECT name FROM accounting.customers WHERE id = p.id AND tenant_id = p_tenant AND default_cost_center_id IS NULL)
        WHEN 'vendor' THEN (SELECT name FROM accounting.vendors WHERE id = p.id AND tenant_id = p_tenant AND default_cost_center_id IS NULL)
        WHEN 'account' THEN (SELECT a.code || ' ' || a.name FROM accounting.accounts a WHERE a.id = p.id AND a.tenant_id = p_tenant
          AND NOT EXISTS (SELECT 1 FROM accounting.cost_center_account_defaults d WHERE d.tenant_id = p_tenant AND d.account_id = a.id))
      END AS name) x
    WHERE x.name IS NOT NULL
  ), '[]'::jsonb);
END $function$;

CREATE OR REPLACE FUNCTION accounting.pc_apply_suggestions(p_tenant UUID, p_items JSONB)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE r JSONB; v_n INT := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) > 2000 THEN
    RAISE EXCEPTION 'Send up to 2000 suggestions at a time';
  END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    IF r->>'kind' NOT IN ('customer', 'vendor', 'account') THEN RAISE EXCEPTION 'Unknown suggestion'; END IF;
    PERFORM accounting.pc_set_default(p_tenant, r->>'kind', (r->>'id')::uuid, (r->>'cost_center_id')::uuid);
    v_n := v_n + 1;
  END LOOP;
  RETURN jsonb_build_object('applied', v_n);
END $function$;

-- ---------------------------------------------------------------- 5. margin report
CREATE OR REPLACE FUNCTION accounting.margin_analysis(p_tenant UUID, p_from DATE, p_to DATE, p_by TEXT DEFAULT 'product')
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_rows JSONB; v_tot JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN RAISE EXCEPTION 'Choose a period'; END IF;
  IF p_to - p_from > 3660 THEN RAISE EXCEPTION 'Pick up to ten years'; END IF;
  IF p_by NOT IN ('product', 'customer', 'region', 'cost_centre') THEN RAISE EXCEPTION 'Group by product, customer, region or cost centre'; END IF;

  WITH inv AS (
    SELECT i.id, i.customer_id, coalesce(i.customer_name, 'No customer') customer_name, i.cost_center_id,
           coalesce(i.exchange_rate, 1) rate,
           coalesce(i.subtotal, coalesce(i.amount, 0) - coalesce(i.tax_amount, 0)) net,
           CASE WHEN jsonb_typeof(i.line_items) = 'array' AND jsonb_array_length(i.line_items) > 0 THEN i.line_items
                ELSE jsonb_build_array(jsonb_build_object('quantity', 1, 'unit_price', coalesce(i.subtotal, i.amount, 0), 'description', coalesce(i.description, 'Invoice'))) END items
    FROM accounting.invoices i
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid')
      AND coalesce(i.invoice_date, i.created_at::date) BETWEEN p_from AND p_to
  ), li AS (
    SELECT inv.*, ord,
           coalesce(nullif(e->>'quantity', '')::numeric, 1) qty,
           coalesce(nullif(e->>'quantity', '')::numeric, 1) * coalesce(nullif(e->>'unit_price', '')::numeric, 0) raw,
           CASE WHEN (e->>'item_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                THEN (e->>'item_id')::uuid END item_id,
           left(coalesce(e->>'description', ''), 80) descr
    FROM inv CROSS JOIN LATERAL jsonb_array_elements(inv.items) WITH ORDINALITY AS x(e, ord)
  ), li2 AS (
    SELECT li.*, it.name item_name, coalesce(it.standard_cost, it.avg_cost, 0) * li.qty est_cost,
           sum(li.raw) OVER (PARTITION BY li.id) inv_raw
    FROM li LEFT JOIN inventory.items it ON it.id = li.item_id AND it.tenant_id = p_tenant
  ), cogs AS (
    SELECT e.source_id inv_id, sum(l.debit - l.credit) amt
    FROM inv
    JOIN accounting.journal_entries e ON e.source_type = 'invoice_cost' AND e.source_id = inv.id AND e.tenant_id = p_tenant
    JOIN accounting.journal_lines l ON l.entry_id = e.id
    JOIN accounting.accounts a ON a.id = l.account_id AND a.type IN ('expense', 'cost_of_sales')
    GROUP BY e.source_id
  ), lines AS (
    SELECT l.*,
      CASE WHEN l.inv_raw = 0 THEN l.net * l.rate / count(*) OVER (PARTITION BY l.id) ELSE l.raw / l.inv_raw * l.net * l.rate END revenue,
      CASE WHEN c.amt IS NOT NULL THEN
             c.amt * CASE WHEN sum(l.est_cost) OVER (PARTITION BY l.id) > 0
                          THEN l.est_cost / sum(l.est_cost) OVER (PARTITION BY l.id)
                          WHEN l.inv_raw > 0 THEN l.raw / l.inv_raw ELSE 0 END
           ELSE l.est_cost END cost,
      c.amt IS NULL estimated
    FROM li2 l LEFT JOIN cogs c ON c.inv_id = l.id
  ), keyed AS (
    SELECT CASE p_by
        WHEN 'product' THEN coalesce(l.item_id::text, 'other:' || lower(nullif(btrim(l.descr), '')), 'other')
        WHEN 'customer' THEN coalesce(l.customer_id::text, 'none')
        WHEN 'region' THEN lower(coalesce(cu.region, tp.country, 'Not set'))
        ELSE coalesce(coalesce(l.cost_center_id, cu.default_cost_center_id)::text, 'none') END k,
      CASE p_by
        WHEN 'product' THEN coalesce(l.item_name, nullif(btrim(l.descr), ''), 'Other lines')
        WHEN 'customer' THEN coalesce(cu.name, l.customer_name)
        WHEN 'region' THEN coalesce(cu.region, tp.country, 'Not set')
        ELSE coalesce((SELECT code || ' ' || name FROM accounting.cost_centers WHERE id = coalesce(l.cost_center_id, cu.default_cost_center_id)), 'No cost centre') END label,
      l.id inv_id, l.revenue, l.cost, l.estimated
    FROM lines l
    LEFT JOIN accounting.customers cu ON cu.id = l.customer_id AND cu.tenant_id = p_tenant
    LEFT JOIN LATERAL (SELECT country FROM accounting.tax_customer_profiles
      WHERE customer_id = l.customer_id AND tenant_id = p_tenant ORDER BY updated_at DESC NULLS LAST LIMIT 1) tp ON true
  ), grouped AS (
    SELECT k, min(label) label, round(sum(revenue), 2) revenue, round(sum(cost), 2) cost,
           count(DISTINCT inv_id) invoices, bool_or(estimated) has_estimate
    FROM keyed GROUP BY k
  )
  SELECT
    coalesce((SELECT jsonb_agg(jsonb_build_object('key', k, 'label', label, 'revenue', revenue, 'cost', cost,
        'margin', revenue - cost, 'margin_pct', CASE WHEN revenue = 0 THEN NULL ELSE round(100 * (revenue - cost) / revenue, 1) END,
        'invoices', invoices, 'estimated', has_estimate) ORDER BY revenue DESC)
      FROM (SELECT * FROM grouped ORDER BY revenue DESC LIMIT 500) g), '[]'::jsonb),
    (SELECT jsonb_build_object('revenue', coalesce(sum(revenue), 0), 'cost', coalesce(sum(cost), 0),
        'margin', coalesce(sum(revenue) - sum(cost), 0),
        'margin_pct', CASE WHEN coalesce(sum(revenue), 0) = 0 THEN NULL ELSE round(100 * (sum(revenue) - sum(cost)) / sum(revenue), 1) END,
        'groups', count(*)) FROM grouped)
  INTO v_rows, v_tot;

  RETURN jsonb_build_object('by', p_by, 'from', p_from, 'to', p_to, 'rows', v_rows, 'totals', v_tot,
    'currency', accounting.base_currency(p_tenant));
END $function$;

-- ---------------------------------------------------------------- 7. internal orders
CREATE OR REPLACE FUNCTION accounting.io_list(p_tenant UUID)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object('id', o.id, 'code', o.code, 'name', o.name, 'budget', o.budget, 'status', o.status,
      'cost_center_id', o.cost_center_id, 'start_date', o.start_date, 'end_date', o.end_date, 'notes', o.notes,
      'spent', coalesce(s.spent, 0), 'left', o.budget - coalesce(s.spent, 0),
      'used_pct', CASE WHEN o.budget = 0 THEN NULL ELSE round(100 * coalesce(s.spent, 0) / o.budget, 1) END,
      'docs', (SELECT count(*) FROM accounting.expenses x WHERE x.internal_order_id = o.id)
            + (SELECT count(*) FROM accounting.bills b WHERE b.internal_order_id = o.id))
      ORDER BY o.status, o.code)
    FROM accounting.internal_orders o
    LEFT JOIN LATERAL (
      SELECT sum(l.debit - l.credit) spent FROM accounting.journal_lines l
      JOIN accounting.accounts a ON a.id = l.account_id AND a.type IN ('expense', 'cost_of_sales', 'other_expense')
      WHERE l.tenant_id = p_tenant AND l.dims->>'internal_order' = o.id::text) s ON true
    WHERE o.tenant_id = p_tenant), '[]'::jsonb);
END $function$;

CREATE OR REPLACE FUNCTION accounting.io_save(p_tenant UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_id UUID := nullif(p_data->>'id', '')::uuid;
  v_cc UUID := nullif(p_data->>'cost_center_id', '')::uuid;
  v_code TEXT := upper(btrim(coalesce(p_data->>'code', '')));
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_budget NUMERIC := coalesce(nullif(p_data->>'budget', '')::numeric, 0);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_code = '' OR v_name = '' THEN RAISE EXCEPTION 'Give the order a code and a name'; END IF;
  IF v_budget < 0 THEN RAISE EXCEPTION 'The budget cannot be below zero'; END IF;
  IF v_cc IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.cost_centers WHERE id = v_cc AND tenant_id = p_tenant AND is_active) THEN
    RAISE EXCEPTION 'Cost centre not found';
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.internal_orders WHERE tenant_id = p_tenant AND code = v_code AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'Another order already uses the code %', v_code;
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO accounting.internal_orders (tenant_id, code, name, budget, cost_center_id, start_date, end_date, notes, created_by)
    VALUES (p_tenant, v_code, v_name, round(v_budget, 2), v_cc, nullif(p_data->>'start_date', '')::date,
            nullif(p_data->>'end_date', '')::date, nullif(btrim(coalesce(p_data->>'notes', '')), ''), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.internal_orders SET code = v_code, name = v_name, budget = round(v_budget, 2), cost_center_id = v_cc,
      start_date = nullif(p_data->>'start_date', '')::date, end_date = nullif(p_data->>'end_date', '')::date,
      notes = nullif(btrim(coalesce(p_data->>'notes', '')), '')
    WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Internal order not found'; END IF;
  END IF;
  RETURN v_id;
END $function$;

CREATE OR REPLACE FUNCTION accounting.io_set_status(p_tenant UUID, p_id UUID, p_open BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE accounting.internal_orders
     SET status = CASE WHEN p_open THEN 'open' ELSE 'closed' END,
         closed_at = CASE WHEN p_open THEN NULL ELSE now() END
   WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Internal order not found'; END IF;
END $function$;

-- Costs on an order, plus recent expenses and bills not yet on any order (to add)
CREATE OR REPLACE FUNCTION accounting.io_detail(p_tenant UUID, p_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.internal_orders WHERE id = p_id AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Internal order not found';
  END IF;
  RETURN jsonb_build_object(
    'docs', coalesce((SELECT jsonb_agg(d ORDER BY d->>'date' DESC) FROM (
        SELECT jsonb_build_object('kind', 'expense', 'id', x.id, 'date', x.expense_date, 'ref', coalesce(x.category, 'Expense'),
          'description', x.description, 'amount', x.amount) d
        FROM accounting.expenses x WHERE x.tenant_id = p_tenant AND x.internal_order_id = p_id
        UNION ALL
        SELECT jsonb_build_object('kind', 'bill', 'id', b.id, 'date', b.bill_date, 'ref', coalesce(b.bill_number, 'Bill'),
          'description', (SELECT name FROM accounting.vendors WHERE id = b.vendor_id), 'amount', coalesce(b.base_amount, b.amount))
        FROM accounting.bills b WHERE b.tenant_id = p_tenant AND b.internal_order_id = p_id) q), '[]'::jsonb),
    'available', coalesce((SELECT jsonb_agg(d ORDER BY d->>'date' DESC) FROM (
        (SELECT jsonb_build_object('kind', 'expense', 'id', x.id, 'date', x.expense_date, 'ref', coalesce(x.category, 'Expense'),
          'description', x.description, 'amount', x.amount) d
         FROM accounting.expenses x WHERE x.tenant_id = p_tenant AND x.internal_order_id IS NULL
         ORDER BY x.expense_date DESC NULLS LAST LIMIT 100)
        UNION ALL
        (SELECT jsonb_build_object('kind', 'bill', 'id', b.id, 'date', b.bill_date, 'ref', coalesce(b.bill_number, 'Bill'),
          'description', (SELECT name FROM accounting.vendors WHERE id = b.vendor_id), 'amount', coalesce(b.base_amount, b.amount))
         FROM accounting.bills b WHERE b.tenant_id = p_tenant AND b.internal_order_id IS NULL AND b.status <> 'void'
         ORDER BY b.bill_date DESC NULLS LAST LIMIT 100)) q), '[]'::jsonb));
END $function$;

-- Put an expense or bill on an order (or take it off). Its posted journal lines follow.
CREATE OR REPLACE FUNCTION accounting.io_assign(p_tenant UUID, p_kind TEXT, p_doc UUID, p_order UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_old UUID; v_lines INT := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_kind = 'expense' THEN
    SELECT internal_order_id INTO v_old FROM accounting.expenses WHERE id = p_doc AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Expense not found'; END IF;
  ELSIF p_kind = 'bill' THEN
    SELECT internal_order_id INTO v_old FROM accounting.bills WHERE id = p_doc AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Bill not found'; END IF;
  ELSE
    RAISE EXCEPTION 'Choose an expense or a bill';
  END IF;
  IF v_old IS NOT NULL AND p_order IS NULL THEN
    -- Posted lines keep their order: the books can't be rewritten silently.
    RAISE EXCEPTION 'Costs already charged to an order stay there. Post a correcting journal to move them.';
  END IF;
  IF v_old IS NOT NULL AND v_old <> p_order THEN
    RAISE EXCEPTION 'This is already on another order. Post a correcting journal to move it.';
  END IF;
  IF p_order IS NULL THEN RAISE EXCEPTION 'Choose an internal order'; END IF;
  IF v_old = p_order THEN RETURN jsonb_build_object('lines', 0); END IF;

  IF p_kind = 'expense' THEN
    UPDATE accounting.expenses SET internal_order_id = p_order WHERE id = p_doc AND tenant_id = p_tenant;
  ELSE
    UPDATE accounting.bills SET internal_order_id = p_order WHERE id = p_doc AND tenant_id = p_tenant;
  END IF;

  PERFORM set_config('erpjoy.pc_fill', 'on', true);
  UPDATE accounting.journal_lines l
     SET dims = coalesce(l.dims, '{}'::jsonb) || jsonb_build_object('internal_order', p_order),
         cost_center_id = coalesce(l.cost_center_id,
           (SELECT o.cost_center_id FROM accounting.internal_orders o JOIN accounting.cost_centers c ON c.id = o.cost_center_id AND c.is_active
             WHERE o.id = p_order AND o.tenant_id = p_tenant))
   FROM accounting.journal_entries e
   WHERE e.id = l.entry_id AND e.tenant_id = p_tenant AND l.tenant_id = p_tenant
     AND e.source_type = p_kind AND e.source_id = p_doc
     AND NOT (coalesce(l.dims, '{}'::jsonb) ? 'internal_order');
  GET DIAGNOSTICS v_lines = ROW_COUNT;
  PERFORM set_config('erpjoy.pc_fill', 'off', true);
  RETURN jsonb_build_object('lines', v_lines);
END $function$;

-- ---------------------------------------------------------------- grants
REVOKE ALL ON FUNCTION accounting.io_doc_guard() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.io_for_entry(UUID, UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.pc_items_cc(UUID, UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.pc_derive(UUID, UUID, UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.pc_tag_line() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.pc_defaults(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.pc_set_default(UUID, TEXT, UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.customer_set_region(UUID, UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.pc_suggest(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.pc_apply_suggestions(UUID, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.margin_analysis(UUID, DATE, DATE, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.io_list(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.io_save(UUID, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.io_set_status(UUID, UUID, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.io_detail(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.io_assign(UUID, TEXT, UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.pc_defaults(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.pc_set_default(UUID, TEXT, UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.customer_set_region(UUID, UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.pc_suggest(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.pc_apply_suggestions(UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.margin_analysis(UUID, DATE, DATE, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.io_list(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.io_save(UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.io_set_status(UUID, UUID, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.io_detail(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.io_assign(UUID, TEXT, UUID, UUID) TO authenticated;
