-- 885: Company-wide audit trail (round 8-9). Viewer page /saas/setup/audit (owners and admins only).
-- Reuses the one audit log there already is: accounting.audit_log, written by the trigger accounting.audit_row()
-- (accounting, grc and public.tenant_members). This migration:
-- * Adds schema_name to accounting.audit_log (backfilled for old rows; names were unique across schemas) so rows from
--   tables with the same name in different schemas can be told apart. Existing readers (segregation of duties, anomaly
--   scan, AP queue, grc.auto_check) filter on accounting table names only and keep working unchanged.
-- * Extends accounting.audit_row() without changing what it does for the triggers already there:
--   - TG_ARGV[0] (optional): key columns, comma separated, for tables with no id column (hr.compensation is keyed by
--     employee_id). Defaults to the old id / user_id / tenant_id fallback.
--   - TG_ARGV[1] (optional): columns that are never copied into the log, only marked "[redacted]" (bank numbers,
--     national id numbers). The log shows that they changed, never what they were.
--   - More label columns (title, number, sku, a person's name) and, for HR rows keyed by employee_id, the employee name.
-- * Adds the trigger to the weightiest hr, crm, inventory, procure and pricing tables (list at the bottom). Left out on
--   purpose because they are high volume or already a ledger of their own: inventory.movements and stock_levels (the
--   stock ledger is the movement table; stock_levels only holds the running quantity), hr.attendance, hr.pay_lines
--   (rewritten on every recalculation; pay_runs carries the totals), crm.activities, crm.deal_history, crm.notifications,
--   procure.sales_history, automation runs, all logs and snapshots. inventory.items only fires on its master data
--   columns, so the quantity and average cost updates every stock movement makes are not logged twice.
-- * Privacy: hr and comp rows are private. accounting.audit_privacy() gives 'full' (pay, payroll, compensation, loans,
--   cases, private notes, personal profiles: every value and the record name hidden) or 'fields' (other hr tables: only
--   plain work fields such as job title, department, dates and status show). Values show only to HR: an owner or admin
--   (they run HR in this app) whom the Access Brain does not deny hr.manage, or anyone it allows hr.manage; 'full' rows
--   also need payroll.view not denied. A restrictive RLS policy applies the same rule to direct reads of the table.
-- * RPCs: accounting.audit_trail_options, accounting.audit_trail (filters by module, table, record, user, date, action,
--   with paging; the page builds its CSV export from it). The log is evidence, so there is deliberately no delete path.

-- ============================================================ the log
ALTER TABLE accounting.audit_log ADD COLUMN IF NOT EXISTS schema_name TEXT;

UPDATE accounting.audit_log l SET schema_name = x.nspname
FROM (
  SELECT DISTINCT c.relname, n.nspname FROM pg_trigger t
  JOIN pg_class c ON c.oid = t.tgrelid JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE t.tgfoid = 'accounting.audit_row()'::regprocedure
) x
WHERE l.schema_name IS NULL AND l.table_name = x.relname;

CREATE INDEX IF NOT EXISTS idx_audit_tenant_table ON accounting.audit_log (tenant_id, schema_name, table_name, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_tenant_user ON accounting.audit_log (tenant_id, user_id, created_at DESC);

-- ============================================================ the trigger, extended
CREATE OR REPLACE FUNCTION accounting.audit_row()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  old_row JSONB;
  new_row JSONB;
  source_row JSONB;
  change_set JSONB;
  key_cols TEXT[];
  hidden_cols TEXT[] := '{}';
  v_row_id TEXT;
  v_label TEXT;
BEGIN
  IF TG_OP <> 'INSERT' THEN old_row := to_jsonb(OLD); END IF;
  IF TG_OP <> 'DELETE' THEN new_row := to_jsonb(NEW); END IF;
  source_row := coalesce(new_row, old_row);

  -- Skipped while a whole company is being deleted
  IF NOT EXISTS (SELECT 1 FROM public.tenants WHERE id = (source_row->>'tenant_id')::uuid) THEN
    RETURN NULL;
  END IF;

  IF TG_NARGS > 0 AND coalesce(TG_ARGV[0], '') <> '' THEN key_cols := string_to_array(replace(TG_ARGV[0], ' ', ''), ','); END IF;
  IF TG_NARGS > 1 AND coalesce(TG_ARGV[1], '') <> '' THEN hidden_cols := string_to_array(replace(TG_ARGV[1], ' ', ''), ','); END IF;

  IF TG_OP = 'UPDATE' THEN
    SELECT jsonb_object_agg(key, CASE WHEN key = ANY (hidden_cols) THEN jsonb_build_object('from', '[redacted]', 'to', '[redacted]')
                                      ELSE jsonb_build_object('from', old_row->key, 'to', value) END) INTO change_set
      FROM jsonb_each(new_row)
      WHERE key <> 'updated_at' AND value IS DISTINCT FROM old_row->key;
    IF change_set IS NULL THEN
      RETURN NULL;
    END IF;
  ELSE
    change_set := source_row - 'tenant_id';
    IF cardinality(hidden_cols) > 0 THEN
      SELECT jsonb_object_agg(key, CASE WHEN key = ANY (hidden_cols) AND value <> 'null'::jsonb THEN to_jsonb('[redacted]'::text) ELSE value END)
        INTO change_set FROM jsonb_each(change_set);
    END IF;
  END IF;

  IF key_cols IS NOT NULL THEN
    SELECT string_agg(coalesce(source_row->>k, ''), ':') INTO v_row_id FROM unnest(key_cols) k;
  ELSE
    v_row_id := coalesce(source_row->>'id', source_row->>'user_id', source_row->>'tenant_id');
  END IF;

  v_label := coalesce(
    source_row->>'invoice_number', source_row->>'bill_number', source_row->>'credit_number', source_row->>'po_number',
    source_row->>'memo', source_row->>'name', source_row->>'description',
    source_row->>'title', source_row->>'quote_number', source_row->>'claim_number', source_row->>'loan_number',
    source_row->>'run_number', source_row->>'number', source_row->>'sku', source_row->>'quote_ref',
    nullif(btrim(concat_ws(' ', source_row->>'first_name', source_row->>'last_name')), ''));
  IF v_label IS NULL AND TG_TABLE_SCHEMA IN ('hr', 'comp') AND source_row ? 'employee_id' THEN
    SELECT nullif(btrim(concat_ws(' ', e.first_name, e.last_name)), '') INTO v_label
      FROM hr.employees e WHERE e.id = (source_row->>'employee_id')::uuid;
  END IF;

  INSERT INTO accounting.audit_log (tenant_id, schema_name, table_name, row_id, label, action, user_id, user_email, changes)
    VALUES (
      (source_row->>'tenant_id')::uuid,
      TG_TABLE_SCHEMA,
      TG_TABLE_NAME,
      v_row_id,
      v_label,
      lower(TG_OP),
      auth.uid(),
      auth.jwt()->>'email',
      change_set
    );
  RETURN NULL;
END;
$$;

-- ============================================================ privacy and module helpers
-- 'none' | 'fields' (values hidden except plain work fields) | 'full' (every value and the record name hidden)
CREATE OR REPLACE FUNCTION accounting.audit_privacy(p_schema TEXT, p_table TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE
    WHEN p_schema = 'comp' THEN 'full'
    WHEN p_schema = 'hr' AND p_table ~ '(compensation|pay|salary|loan|case|grievance|disciplin|private|personal|profile|bank|medical|health)' THEN 'full'
    WHEN p_schema = 'hr' THEN 'fields'
    ELSE 'none'
  END;
$$;

-- Work fields that are not personal and may show to a non-HR owner or admin on 'fields' tables
CREATE OR REPLACE FUNCTION accounting.audit_safe_fields()
RETURNS TEXT[]
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT ARRAY['id', 'status', 'employee_id', 'employee_number', 'first_name', 'last_name', 'job_title', 'department_id',
    'manager_id', 'employment_type', 'work_location', 'start_date', 'end_date', 'leave_type_id', 'half_day', 'days', 'name',
    'days_per_year', 'max_carry_over', 'paid', 'is_active', 'number', 'claim_number', 'work_date', 'kind', 'submitted_at',
    'decided_by', 'decided_at', 'created_by', 'created_at', 'cost_center_id'];
$$;

CREATE OR REPLACE FUNCTION accounting.audit_module(p_schema TEXT, p_table TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE
    WHEN p_schema = 'comp' OR (p_schema = 'hr' AND p_table ~ '(compensation|pay_run|pay_line|payroll|payslip|loan)') THEN 'payroll'
    WHEN p_schema = 'hr' THEN 'hr'
    WHEN p_schema = 'crm' THEN 'crm'
    WHEN p_schema = 'inventory' THEN 'inventory'
    WHEN p_schema = 'procure' THEN 'purchasing'
    WHEN p_schema = 'revenue' THEN 'pricing'
    WHEN p_schema = 'grc' THEN 'governance'
    WHEN p_schema = 'public' THEN 'team'
    WHEN p_table = 'purchase_orders' OR p_table LIKE 'vendor%' THEN 'purchasing'
    ELSE 'accounting'
  END;
$$;

-- Hides values the viewer may not see. p_keep: keys left as they are (NULL keeps none).
CREATE OR REPLACE FUNCTION accounting.audit_mask(p_changes JSONB, p_action TEXT, p_keep TEXT[])
RETURNS JSONB
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT coalesce(jsonb_object_agg(key,
    CASE WHEN key = ANY (coalesce(p_keep, '{}')) THEN value
         WHEN p_action = 'update' THEN jsonb_build_object('from', '[hidden]', 'to', '[hidden]')
         ELSE to_jsonb('[hidden]'::text) END), '{}'::jsonb)
  FROM jsonb_each(coalesce(p_changes, '{}'::jsonb));
$$;

-- Is the caller HR for this company? p_pay: also allowed to see pay (payroll.view not denied)
CREATE OR REPLACE FUNCTION accounting.audit_sees_hr(p_tenant UUID, p_pay BOOLEAN)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT access.base_role(p_tenant, auth.uid()) IS NOT NULL
    AND access.gate(p_tenant, 'hr.manage') <> 'deny'
    AND (hr.is_manager(p_tenant) OR access.gate(p_tenant, 'hr.manage') = 'allow')
    AND (NOT coalesce(p_pay, false) OR access.gate(p_tenant, 'payroll.view') <> 'deny');
$$;

-- Companies where the caller is HR (used by the row level security policy)
CREATE OR REPLACE FUNCTION accounting.audit_hr_tenants(p_pay BOOLEAN)
RETURNS SETOF UUID
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT m.tenant_id FROM public.tenant_members m
  WHERE m.user_id = auth.uid() AND accounting.audit_sees_hr(m.tenant_id, p_pay);
$$;

-- Direct reads of the log follow the same privacy rule as the viewer
DROP POLICY IF EXISTS audit_private_hr ON accounting.audit_log;
CREATE POLICY audit_private_hr ON accounting.audit_log AS RESTRICTIVE FOR SELECT TO authenticated USING (
  accounting.audit_privacy(coalesce(schema_name, ''), table_name) = 'none'
  OR (accounting.audit_privacy(coalesce(schema_name, ''), table_name) = 'fields' AND tenant_id IN (SELECT accounting.audit_hr_tenants(false)))
  OR tenant_id IN (SELECT accounting.audit_hr_tenants(true))
);

-- ============================================================ gate
CREATE OR REPLACE FUNCTION accounting.audit_require(p_tenant UUID)
RETURNS VOID
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF coalesce(access.base_role(p_tenant, auth.uid()), '') NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only an owner or admin can see the audit trail' USING ERRCODE = '42501';
  END IF;
END;
$$;

-- ============================================================ RPCs
-- Filters for the page: modules and tables that are audited, the team, and whether private values show
CREATE OR REPLACE FUNCTION accounting.audit_trail_options(p_tenant UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_tables JSONB; v_people JSONB;
BEGIN
  PERFORM accounting.audit_require(p_tenant);

  SELECT coalesce(jsonb_agg(jsonb_build_object('key', x.s || '.' || x.t, 'schema', x.s, 'table', x.t,
      'module', accounting.audit_module(x.s, x.t), 'private', accounting.audit_privacy(x.s, x.t))
    ORDER BY accounting.audit_module(x.s, x.t), x.t), '[]'::jsonb) INTO v_tables
  FROM (
    SELECT DISTINCT n.nspname AS s, c.relname AS t FROM pg_trigger tr
    JOIN pg_class c ON c.oid = tr.tgrelid JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE tr.tgfoid = 'accounting.audit_row()'::regprocedure AND NOT tr.tgisinternal
  ) x;

  SELECT coalesce(jsonb_agg(jsonb_build_object('id', m.user_id,
      'name', coalesce(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), nullif(btrim(u.raw_user_meta_data->>'name'), ''), u.email),
      'email', u.email, 'role', m.role, 'is_me', m.user_id = auth.uid()) ORDER BY u.email), '[]'::jsonb) INTO v_people
  FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant;

  RETURN jsonb_build_object(
    'tables', v_tables,
    'people', v_people,
    'sees_hr', accounting.audit_sees_hr(p_tenant, false),
    'sees_pay', accounting.audit_sees_hr(p_tenant, true),
    'oldest', (SELECT min(created_at) FROM accounting.audit_log WHERE tenant_id = p_tenant));
END;
$$;

-- One page of the trail, newest first. p_module: payroll, hr, crm, inventory, purchasing, pricing, accounting,
-- governance or team. p_table: 'schema.table'. p_record: a record id, or text in the record name.
CREATE OR REPLACE FUNCTION accounting.audit_trail(
  p_tenant UUID, p_module TEXT DEFAULT NULL, p_table TEXT DEFAULT NULL, p_record TEXT DEFAULT NULL,
  p_user UUID DEFAULT NULL, p_from DATE DEFAULT NULL, p_to DATE DEFAULT NULL, p_action TEXT DEFAULT NULL,
  p_limit INT DEFAULT 100, p_offset INT DEFAULT 0)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_hr BOOLEAN; v_pay BOOLEAN; v_rows JSONB; v_total BIGINT;
  v_limit INT := least(greatest(coalesce(p_limit, 100), 1), 1000);
  v_offset INT := greatest(coalesce(p_offset, 0), 0);
  v_record TEXT := nullif(btrim(coalesce(p_record, '')), '');
  v_safe TEXT[] := accounting.audit_safe_fields();
BEGIN
  PERFORM accounting.audit_require(p_tenant);
  v_hr := accounting.audit_sees_hr(p_tenant, false);
  v_pay := accounting.audit_sees_hr(p_tenant, true);

  WITH base AS (
    SELECT l.*, coalesce(l.schema_name, '') AS s, accounting.audit_privacy(coalesce(l.schema_name, ''), l.table_name) AS lvl
    FROM accounting.audit_log l
    WHERE l.tenant_id = p_tenant
      AND (p_table IS NULL OR p_table = '' OR coalesce(l.schema_name, '') || '.' || l.table_name = p_table)
      AND (p_user IS NULL OR l.user_id = p_user)
      AND (p_from IS NULL OR l.created_at >= p_from)
      AND (p_to IS NULL OR l.created_at < p_to + 1)
      AND (p_action IS NULL OR p_action = '' OR l.action = p_action)
  ), shown AS (
    SELECT b.*, (b.lvl = 'none' OR (b.lvl = 'fields' AND v_hr) OR (b.lvl = 'full' AND v_pay)) AS visible
    FROM base b
    WHERE (p_module IS NULL OR p_module = '' OR accounting.audit_module(b.s, b.table_name) = p_module)
  ), matched AS (
    SELECT * FROM shown sh
    WHERE v_record IS NULL OR sh.row_id = v_record
       OR ((sh.visible OR sh.lvl = 'fields') AND sh.label ILIKE '%' || v_record || '%')
  ), page AS (
    SELECT m.*, count(*) OVER () AS total FROM matched m
    ORDER BY m.created_at DESC, m.id DESC
    LIMIT v_limit OFFSET v_offset
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id, 'created_at', p.created_at, 'schema', p.s, 'table', p.table_name,
      'module', accounting.audit_module(p.s, p.table_name), 'row_id', p.row_id,
      'label', CASE WHEN p.visible OR p.lvl <> 'full' THEN p.label ELSE 'Private record' END,
      'action', p.action, 'user_id', p.user_id, 'user_email', p.user_email,
      'masked', NOT p.visible,
      'changes', CASE WHEN p.visible THEN coalesce(p.changes, '{}'::jsonb)
                      WHEN p.lvl = 'fields' THEN accounting.audit_mask(p.changes, p.action, v_safe)
                      ELSE accounting.audit_mask(p.changes, p.action, NULL) END)
    ORDER BY p.created_at DESC, p.id DESC), '[]'::jsonb), max(p.total)
  INTO v_rows, v_total FROM page p;

  IF v_total IS NULL AND v_offset > 0 THEN
    -- Past the last page: still say how many there are
    SELECT count(*) INTO v_total FROM accounting.audit_log l
    WHERE l.tenant_id = p_tenant
      AND (p_table IS NULL OR p_table = '' OR coalesce(l.schema_name, '') || '.' || l.table_name = p_table)
      AND (p_user IS NULL OR l.user_id = p_user)
      AND (p_from IS NULL OR l.created_at >= p_from)
      AND (p_to IS NULL OR l.created_at < p_to + 1)
      AND (p_action IS NULL OR p_action = '' OR l.action = p_action)
      AND (p_module IS NULL OR p_module = '' OR accounting.audit_module(coalesce(l.schema_name, ''), l.table_name) = p_module);
  END IF;

  RETURN jsonb_build_object('rows', v_rows, 'total', coalesce(v_total, 0), 'limit', v_limit, 'offset', v_offset,
    'sees_hr', v_hr, 'sees_pay', v_pay);
END;
$$;

REVOKE ALL ON FUNCTION accounting.audit_trail_options(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.audit_trail(UUID, TEXT, TEXT, TEXT, UUID, DATE, DATE, TEXT, INT, INT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.audit_require(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.audit_sees_hr(UUID, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.audit_hr_tenants(BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.audit_trail_options(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.audit_trail(UUID, TEXT, TEXT, TEXT, UUID, DATE, DATE, TEXT, INT, INT) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.audit_sees_hr(UUID, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.audit_hr_tenants(BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.audit_privacy(TEXT, TEXT) TO authenticated;

-- ============================================================ the triggers
DO $$
DECLARE r RECORD;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    -- HR (values private, see accounting.audit_privacy)
    ('hr', 'employees', '', '', ''),
    ('hr', 'compensation', 'employee_id', '', ''),
    ('hr', 'payroll_profiles', 'employee_id', 'national_id,iban,bank_code', ''),
    ('hr', 'pay_runs', '', '', ''),
    ('hr', 'leave_requests', '', '', ''),
    ('hr', 'leave_types', '', '', ''),
    ('hr', 'departments', '', '', ''),
    ('hr', 'expense_claims', '', '', ''),
    ('hr', 'staff_loans', '', '', ''),
    ('hr', 'overtime_requests', '', '', ''),
    ('hr', 'cases', '', '', ''),
    -- CRM
    ('crm', 'deals', '', '', ''),
    ('crm', 'companies', '', '', ''),
    ('crm', 'contacts', '', '', ''),
    ('crm', 'leads', '', '', ''),
    ('crm', 'quotes', '', '', ''),
    ('crm', 'pipelines', '', '', ''),
    -- Inventory (items: master data columns only, so stock movements are not logged twice)
    ('inventory', 'items', '', '', 'sku,name,price,reorder_level,reorder_to,category_id,unit,barcode,vendor_id,tracks_lots,weight_kg,hs_code_id'),
    ('inventory', 'locations', '', '', ''),
    ('inventory', 'categories', '', '', ''),
    ('inventory', 'counts', '', '', ''),
    ('inventory', 'transfers', '', '', ''),
    -- Purchasing (suppliers and purchase orders are accounting.vendors and accounting.purchase_orders, already audited)
    ('procure', 'requests', '', '', ''),
    ('procure', 'rfqs', '', '', ''),
    ('procure', 'quotes', '', '', ''),
    ('procure', 'receipts', '', '', ''),
    ('procure', 'blanket_orders', '', '', ''),
    ('procure', 'approval_rules', '', '', ''),
    ('procure', 'vendor_terms', 'vendor_id', '', ''),
    -- Prices
    ('revenue', 'price_books', '', '', ''),
    ('revenue', 'price_book_entries', '', '', '')
  ) v(s, t, keys, hidden, upd_cols)
  LOOP
    CONTINUE WHEN to_regclass(format('%I.%I', r.s, r.t)) IS NULL;
    EXECUTE format('DROP TRIGGER IF EXISTS audit_row ON %I.%I', r.s, r.t);
    EXECUTE format('CREATE TRIGGER audit_row AFTER INSERT OR DELETE OR UPDATE%s ON %I.%I FOR EACH ROW EXECUTE FUNCTION accounting.audit_row(%L, %L)',
      CASE WHEN r.upd_cols = '' THEN '' ELSE ' OF ' || r.upd_cols END, r.s, r.t, r.keys, r.hidden);
  END LOOP;
END;
$$;
