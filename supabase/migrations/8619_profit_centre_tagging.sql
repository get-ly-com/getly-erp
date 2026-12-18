-- 8619 Automatic profit centre tagging.
-- Cost centres + segments already give profit centre reports, but almost no journal lines carry
-- a cost centre (about 1%), so nearly everything showed as unallocated. This fills it in
-- automatically, SAP style, from the most specific default:
--   1. the line's own cost centre (never overwritten)
--   2. the source document's cost centre (invoice, expense, fixed asset)
--   3. the customer's or supplier's default cost centre (invoices, credit notes, payments, bills)
--   4. a default cost centre for the account
-- Past lines can be filled for a period from the Segments screen. That is the only change ever
-- allowed on a posted line: adding a missing cost centre. Amounts and accounts stay locked.

ALTER TABLE accounting.customers ADD COLUMN IF NOT EXISTS default_cost_center_id UUID
  REFERENCES accounting.cost_centers(id) ON DELETE SET NULL;
ALTER TABLE accounting.vendors ADD COLUMN IF NOT EXISTS default_cost_center_id UUID
  REFERENCES accounting.cost_centers(id) ON DELETE SET NULL;

CREATE TABLE IF NOT EXISTS accounting.cost_center_account_defaults (
  tenant_id UUID NOT NULL,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  cost_center_id UUID NOT NULL REFERENCES accounting.cost_centers(id) ON DELETE CASCADE,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, account_id)
);
ALTER TABLE accounting.cost_center_account_defaults ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.cost_center_account_defaults FROM PUBLIC, anon, authenticated;

-- Which cost centre a line should carry, or NULL if nothing applies
CREATE OR REPLACE FUNCTION accounting.pc_derive(p_tenant UUID, p_entry UUID, p_account UUID)
RETURNS UUID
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

  -- Only an active cost centre of this company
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
BEGIN
  IF NEW.cost_center_id IS NULL THEN
    NEW.cost_center_id := accounting.pc_derive(NEW.tenant_id, NEW.entry_id, NEW.account_id);
  END IF;
  RETURN NEW;
END $function$;

DROP TRIGGER IF EXISTS a_pc_tag_line ON accounting.journal_lines;
CREATE TRIGGER a_pc_tag_line
  BEFORE INSERT ON accounting.journal_lines
  FOR EACH ROW EXECUTE FUNCTION accounting.pc_tag_line();

-- Posted lines stay locked. The one exception: pc_fill adding a missing cost centre.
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
     AND OLD.cost_center_id IS NULL AND NEW.cost_center_id IS NOT NULL
     AND (to_jsonb(NEW) - 'cost_center_id') = (to_jsonb(OLD) - 'cost_center_id') THEN
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'Posted journal entries can''t be changed or deleted. Post a reversing entry instead.';
END $function$;

-- Fill past untagged lines in a period
CREATE OR REPLACE FUNCTION accounting.pc_fill(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_count INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN RAISE EXCEPTION 'Choose a period'; END IF;
  IF p_to - p_from > 3660 THEN RAISE EXCEPTION 'Fill up to ten years at a time'; END IF;
  PERFORM set_config('erpjoy.pc_fill', 'on', true);
  WITH c AS (
    SELECT l.id, accounting.pc_derive(p_tenant, l.entry_id, l.account_id) cc
    FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id
    WHERE l.tenant_id = p_tenant AND l.cost_center_id IS NULL AND e.entry_date BETWEEN p_from AND p_to
  )
  UPDATE accounting.journal_lines l SET cost_center_id = c.cc FROM c WHERE l.id = c.id AND c.cc IS NOT NULL;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  PERFORM set_config('erpjoy.pc_fill', 'off', true);
  RETURN jsonb_build_object('filled', v_count) || accounting.pc_coverage(p_tenant, p_from, p_to);
END $function$;

-- How much of the profit and loss carries a cost centre
CREATE OR REPLACE FUNCTION accounting.pc_coverage(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE r RECORD;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT coalesce(sum(abs(l.debit - l.credit)), 0) total,
         coalesce(sum(abs(l.debit - l.credit)) FILTER (WHERE l.cost_center_id IS NOT NULL), 0) tagged,
         count(*) FILTER (WHERE l.cost_center_id IS NULL) untagged_lines,
         count(*) FILTER (WHERE l.cost_center_id IS NULL
           AND accounting.pc_derive(p_tenant, l.entry_id, l.account_id) IS NOT NULL) fillable_lines
    INTO r
    FROM accounting.journal_lines l
    JOIN accounting.journal_entries e ON e.id = l.entry_id
    JOIN accounting.accounts a ON a.id = l.account_id
    WHERE l.tenant_id = p_tenant AND e.entry_date BETWEEN p_from AND p_to
      AND a.type IN ('income', 'revenue', 'expense', 'cost_of_sales', 'other_income', 'other_expense');
  RETURN jsonb_build_object(
    'pl_total', r.total, 'pl_tagged', r.tagged,
    'coverage_pct', CASE WHEN r.total = 0 THEN NULL ELSE round(100 * r.tagged / r.total, 1) END,
    'untagged_lines', r.untagged_lines, 'fillable_lines', r.fillable_lines);
END $function$;

-- Defaults: who and what goes to which cost centre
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
    'customers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'cost_center_id', default_cost_center_id) ORDER BY name)
       FROM accounting.customers WHERE tenant_id = p_tenant AND is_active), '[]'),
    'vendors', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'cost_center_id', default_cost_center_id) ORDER BY name)
       FROM accounting.vendors WHERE tenant_id = p_tenant), '[]'),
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
    RAISE EXCEPTION 'Choose a customer, supplier or account';
  END IF;
  IF NOT FOUND AND p_kind <> 'account' THEN RAISE EXCEPTION 'Not found'; END IF;
END $function$;

REVOKE ALL ON FUNCTION accounting.pc_derive(UUID, UUID, UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.pc_tag_line() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.pc_fill(UUID, DATE, DATE) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.pc_coverage(UUID, DATE, DATE) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.pc_defaults(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.pc_set_default(UUID, TEXT, UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.pc_fill(UUID, DATE, DATE) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.pc_coverage(UUID, DATE, DATE) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.pc_defaults(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.pc_set_default(UUID, TEXT, UUID, UUID) TO authenticated;
