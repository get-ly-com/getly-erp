-- 807: Full company data export (backup). Owner or admin only. Every row read is filtered by tenant_id,
-- table names come only from the fixed list below (never from the caller), and each export is logged.

CREATE TABLE IF NOT EXISTS accounting.data_exports (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID,
  user_email TEXT,
  format TEXT NOT NULL CHECK (format IN ('json', 'csv')),
  tables TEXT[] NOT NULL DEFAULT '{}',
  row_count INTEGER NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS data_exports_tenant_idx ON accounting.data_exports (tenant_id, created_at DESC);
ALTER TABLE accounting.data_exports ENABLE ROW LEVEL SECURITY;
-- No direct table access: read and write only through the functions below
REVOKE ALL ON accounting.data_exports FROM anon, authenticated;

-- The tables a backup covers, in export order. Missing tables are skipped.
CREATE OR REPLACE FUNCTION accounting.export_registry()
RETURNS TABLE (key TEXT, label TEXT, module TEXT)
LANGUAGE sql IMMUTABLE SET search_path TO '' AS $reg$
  SELECT * FROM (VALUES
    ('accounting.company_profiles', 'Company profile', 'Accounting'),
    ('accounting.accounts', 'Chart of accounts', 'Accounting'),
    ('accounting.customers', 'Customers', 'Accounting'),
    ('accounting.vendors', 'Vendors', 'Accounting'),
    ('accounting.invoices', 'Invoices', 'Accounting'),
    ('accounting.invoice_lines', 'Invoice lines', 'Accounting'),
    ('accounting.credit_notes', 'Credit notes', 'Accounting'),
    ('accounting.bills', 'Bills', 'Accounting'),
    ('accounting.bill_lines', 'Bill lines', 'Accounting'),
    ('accounting.vendor_credits', 'Vendor credits', 'Accounting'),
    ('accounting.payments', 'Payments', 'Accounting'),
    ('accounting.expenses', 'Expenses', 'Accounting'),
    ('accounting.journal_entries', 'Journal entries', 'Accounting'),
    ('accounting.journal_lines', 'Journal lines', 'Accounting'),
    ('accounting.bank_lines', 'Bank statement lines', 'Accounting'),
    ('accounting.purchase_orders', 'Purchase orders', 'Accounting'),
    ('accounting.recurring_invoices', 'Recurring invoices', 'Accounting'),
    ('accounting.tax_rates', 'Tax rates', 'Accounting'),
    ('inventory.items', 'Items', 'Inventory'),
    ('inventory.stock_levels', 'Stock levels', 'Inventory'),
    ('inventory.warehouses', 'Warehouses', 'Inventory'),
    ('inventory.stock_moves', 'Stock movements', 'Inventory'),
    ('commerce.settings', 'Shop settings', 'Shop'),
    ('commerce.products', 'Shop products', 'Shop'),
    ('commerce.product_variants', 'Product variants', 'Shop'),
    ('commerce.orders', 'Orders', 'Shop'),
    ('commerce.order_lines', 'Order lines', 'Shop'),
    ('commerce.order_payments', 'Order payments', 'Shop'),
    ('crm.companies', 'CRM companies', 'CRM'),
    ('crm.contacts', 'Contacts', 'CRM'),
    ('crm.leads', 'Leads', 'CRM'),
    ('crm.pipelines', 'Pipelines', 'CRM'),
    ('crm.deals', 'Deals', 'CRM'),
    ('crm.quotes', 'Quotes', 'CRM'),
    ('hr.employees', 'Employees', 'HR'),
    ('hr.expense_claims', 'Expense claims', 'HR'),
    ('hr.pay_lines', 'Pay lines', 'HR'),
    ('procure.quotes', 'Supplier quotes', 'Purchasing'),
    ('procure.receipts', 'Goods received', 'Purchasing'),
    ('projects.projects', 'Projects', 'Projects'),
    ('projects.tasks', 'Project tasks', 'Projects')
  ) AS r(key, label, module);
$reg$;

CREATE OR REPLACE FUNCTION accounting.require_export_admin(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE v_role TEXT;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL OR v_role NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only an owner or admin can download all company data' USING ERRCODE = '42501';
  END IF;
  RETURN v_role;
END $fn$;

-- What can be exported for this company, with row counts, plus recent exports
CREATE OR REPLACE FUNCTION accounting.export_catalog(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' SET statement_timeout TO '60s' AS $fn$
DECLARE r RECORD; v_n BIGINT; v_out JSONB := '[]'::jsonb;
BEGIN
  PERFORM accounting.require_export_admin(p_tenant);
  FOR r IN SELECT g.key, g.label, g.module, split_part(g.key, '.', 1) AS sch, split_part(g.key, '.', 2) AS tbl
           FROM accounting.export_registry() g
           WHERE EXISTS (SELECT 1 FROM information_schema.columns c JOIN information_schema.tables t
                           ON t.table_schema = c.table_schema AND t.table_name = c.table_name AND t.table_type = 'BASE TABLE'
                         WHERE c.table_schema = split_part(g.key, '.', 1) AND c.table_name = split_part(g.key, '.', 2)
                           AND c.column_name = 'tenant_id')
  LOOP
    EXECUTE format('SELECT count(*) FROM %I.%I WHERE tenant_id = $1', r.sch, r.tbl) INTO v_n USING p_tenant;
    v_out := v_out || jsonb_build_object('key', r.key, 'label', r.label, 'module', r.module, 'rows', v_n);
  END LOOP;
  RETURN json_build_object('tables', v_out,
    'history', (SELECT coalesce(json_agg(x ORDER BY x.created_at DESC), '[]'::json) FROM (
       SELECT id, user_email, format, coalesce(array_length(tables, 1), 0) AS table_count, row_count, created_at
       FROM accounting.data_exports WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 20) x));
END $fn$;

-- One page of rows from one listed table (only this company's rows)
CREATE OR REPLACE FUNCTION accounting.export_rows(p_tenant uuid, p_key text, p_offset integer DEFAULT 0, p_limit integer DEFAULT 2000)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' SET statement_timeout TO '60s' AS $fn$
DECLARE v_sch TEXT; v_tbl TEXT; v_order TEXT; v_rows JSON;
  v_lim INT := least(greatest(coalesce(p_limit, 2000), 1), 5000);
BEGIN
  PERFORM accounting.require_export_admin(p_tenant);
  SELECT split_part(g.key, '.', 1), split_part(g.key, '.', 2) INTO v_sch, v_tbl FROM accounting.export_registry() g WHERE g.key = p_key;
  IF v_sch IS NULL OR NOT EXISTS (SELECT 1 FROM information_schema.columns
       WHERE table_schema = v_sch AND table_name = v_tbl AND column_name = 'tenant_id') THEN
    RAISE EXCEPTION 'That table is not part of the export';
  END IF;
  v_order := CASE WHEN EXISTS (SELECT 1 FROM information_schema.columns
                               WHERE table_schema = v_sch AND table_name = v_tbl AND column_name = 'id')
                  THEN 'id' ELSE 'ctid' END;
  EXECUTE format(
    'SELECT coalesce(json_agg(to_jsonb(t) - ''__ord'' ORDER BY t.__ord), ''[]''::json) FROM (SELECT x.*, x.%1$I AS __ord FROM %2$I.%3$I x WHERE x.tenant_id = $1 ORDER BY x.%1$I OFFSET $2 LIMIT $3) t',
    v_order, v_sch, v_tbl)
    INTO v_rows USING p_tenant, greatest(coalesce(p_offset, 0), 0), v_lim;
  RETURN v_rows;
END $fn$;

CREATE OR REPLACE FUNCTION accounting.log_export(p_tenant uuid, p_format text, p_tables text[], p_rows integer)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE v_id UUID;
BEGIN
  PERFORM accounting.require_export_admin(p_tenant);
  IF p_format NOT IN ('json', 'csv') THEN RAISE EXCEPTION 'Unknown export format'; END IF;
  INSERT INTO accounting.data_exports (tenant_id, user_id, user_email, format, tables, row_count)
  VALUES (p_tenant, auth.uid(), (SELECT u.email FROM auth.users u WHERE u.id = auth.uid()), p_format,
          ARRAY(SELECT unnest(coalesce(p_tables, '{}'::text[])) INTERSECT SELECT g.key FROM accounting.export_registry() g),
          greatest(coalesce(p_rows, 0), 0))
  RETURNING id INTO v_id;
  RETURN json_build_object('id', v_id);
END $fn$;

REVOKE ALL ON FUNCTION accounting.export_catalog(uuid), accounting.export_rows(uuid, text, integer, integer),
  accounting.log_export(uuid, text, text[], integer), accounting.require_export_admin(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.export_catalog(uuid), accounting.export_rows(uuid, text, integer, integer),
  accounting.log_export(uuid, text, text[], integer) TO authenticated;
