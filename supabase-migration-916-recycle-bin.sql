-- 916: Recycle bin. Deleted invoices, bills, customers, suppliers, items and deals can be restored for 30 days.
-- Page /saas/setup/recycle-bin.
--
-- How it works (one generic approach, no change to any list page or delete route):
-- * The app deletes these records straight from their tables (accounting-service DELETE /invoices/:id and /bills/:id,
--   inventory-service DELETE /items/:id, crm-service DELETE /deals/:id, plus a few RPCs). So the bin is a trigger, not a
--   new delete RPC: every delete path is covered, including ones added later, and no service needs a redeploy.
-- * core.recycle_capture() is a BEFORE DELETE row trigger, named to run after every other BEFORE DELETE trigger. The
--   existing integrity rules run first and still stop the delete (protect_posted_invoice: only draft invoices can be
--   deleted; protect_posted_bill: only draft bills; protect_valued_item: no stock, value or history). When they stop it,
--   the whole statement rolls back and nothing reaches the bin.
-- * It copies the full row, plus every row that the delete removes through ON DELETE CASCADE (followed down to 4 levels,
--   up to 5,000 rows), plus the keys of rows whose link to it is set to null (ON DELETE SET NULL), into core.recycle_bin.
--   Invoice and bill lines are the line_items column, so they come back with the row.
-- * core.recycle_bin_restore() puts the row back with the same id, then the cascaded rows, parents first, then re-links
--   the rows that were unlinked if they are still unlinked. The table's own insert triggers run as for any new row, so
--   every rule still applies (a restored invoice or bill is a draft again, the customer or supplier must still exist,
--   an invoice number already used by another invoice is refused). Bills keep their old number if it is still free
--   (prepare_bill normally numbers every new bill; it keeps the number only while a restore is running).
--   If anything it points to no longer exists, or a rule refuses it, the restore stops, nothing is changed, and the
--   person sees a plain reason. The bin entry stays, so it can be restored once the reason is fixed.
-- * Audit trail (885) is untouched: the delete is still logged by accounting.audit_row() as 'delete', and the restore
--   is logged as an 'insert' of the same record id by the same trigger. Nothing is ever removed from the audit log.
-- * Entries are kept 30 days. The cron job recycle-bin-purge clears expired entries daily (and entries restored more
--   than 30 days ago). There is deliberately no "delete forever" button.
-- * Skipped: whole-company deletes (same rule as the audit trigger), and any delete run with
--   set_config('core.recycle_skip', 'on', true) (for future bulk clean-ups such as removing sample data).
--
-- Who can do what (the same checks the record tables use):
--   see     = a member who can read the module (access.readable_tenants('<module>.view')) and, for deals, the owner
--             scope of crm.view (access_own policy).
--   restore = see, not a viewer, Access does not deny '<module>.edit', and the person who deleted it, an owner or admin,
--             or someone Access allows '<module>.delete'.
-- Modules: invoice, bill, customer, vendor -> accounting; deal -> crm; item -> inventory.
-- RPCs: core.recycle_bin_list, core.recycle_bin_entry, core.recycle_bin_restore. Table read only through them.

-- ============================================================ the bin
CREATE TABLE IF NOT EXISTS core.recycle_bin (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  record_type text NOT NULL CHECK (record_type IN ('invoice', 'bill', 'customer', 'vendor', 'deal', 'item')),
  table_name text NOT NULL,
  record_id uuid NOT NULL,
  label text,
  row_data jsonb NOT NULL,
  children jsonb NOT NULL DEFAULT '[]'::jsonb,
  links jsonb NOT NULL DEFAULT '[]'::jsonb,
  children_capped boolean NOT NULL DEFAULT false,
  deleted_by uuid,
  deleted_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL DEFAULT now() + interval '30 days',
  restored_at timestamptz,
  restored_by uuid
);
CREATE INDEX IF NOT EXISTS idx_recycle_bin_tenant ON core.recycle_bin (tenant_id, deleted_at DESC) WHERE restored_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_recycle_bin_record ON core.recycle_bin (tenant_id, record_id);
CREATE INDEX IF NOT EXISTS idx_recycle_bin_expires ON core.recycle_bin (expires_at);
ALTER TABLE core.recycle_bin ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON core.recycle_bin FROM public, anon, authenticated;

-- ============================================================ helpers
CREATE OR REPLACE FUNCTION core.recycle_module(p_type text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE p_type WHEN 'deal' THEN 'crm' WHEN 'item' THEN 'inventory'
    WHEN 'invoice' THEN 'accounting' WHEN 'bill' THEN 'accounting' WHEN 'customer' THEN 'accounting' WHEN 'vendor' THEN 'accounting' END;
$$;

CREATE OR REPLACE FUNCTION core.recycle_label(p_type text, r jsonb)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT left(coalesce(nullif(btrim(CASE p_type
    WHEN 'invoice' THEN r->>'invoice_number'
    WHEN 'bill' THEN r->>'bill_number'
    WHEN 'deal' THEN r->>'title'
    WHEN 'item' THEN concat_ws(' ', r->>'name', '(' || nullif(r->>'sku', '') || ')')
    ELSE r->>'name' END), ''), 'Untitled'), 200);
$$;

-- "accounting.tax_rates" -> "tax rate", for plain error messages
CREATE OR REPLACE FUNCTION core.recycle_thing(p_rel regclass)
RETURNS text LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT CASE c.relname WHEN 'vendors' THEN 'supplier' WHEN 'stages' THEN 'pipeline stage' WHEN 'pipeline_stages' THEN 'pipeline stage'
    WHEN 'categories' THEN 'category' WHEN 'companies' THEN 'company' WHEN 'users' THEN 'person'
    ELSE regexp_replace(replace(c.relname, '_', ' '), 's$', '') END
  FROM pg_class c WHERE c.oid = p_rel;
$$;

-- WHERE clause matching rows of the child side of FK constraint p_con to the parent row in $1 (jsonb)
CREATE OR REPLACE FUNCTION core.recycle_fk_match(p_con oid, p_alias text)
RETURNS text LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT string_agg(format('%s.%I = ($1->>%L)::%s', p_alias, ca.attname, pa.attname, format_type(ca.atttypid, ca.atttypmod)), ' AND ' ORDER BY k.n)
  FROM pg_constraint con
  CROSS JOIN LATERAL unnest(con.conkey, con.confkey) WITH ORDINALITY k(ck, pk, n)
  JOIN pg_attribute ca ON ca.attrelid = con.conrelid AND ca.attnum = k.ck
  JOIN pg_attribute pa ON pa.attrelid = con.confrelid AND pa.attnum = k.pk
  WHERE con.oid = p_con;
$$;

-- Rows removed by ON DELETE CASCADE when the p_table row p_row goes, depth first, appended to p_out
CREATE OR REPLACE FUNCTION core.recycle_collect(p_table regclass, p_row jsonb, p_depth int, INOUT p_out jsonb, INOUT p_capped boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  con record;
  v_rows jsonb;
  v_child jsonb;
  v_item jsonb;
BEGIN
  FOR con IN
    SELECT c.oid, c.conrelid::regclass AS child FROM pg_constraint c
    WHERE c.contype = 'f' AND c.confrelid = p_table AND c.confdeltype = 'c'
    ORDER BY c.conrelid::regclass::text, c.conname
  LOOP
    EXECUTE format('SELECT coalesce(jsonb_agg(to_jsonb(x)), ''[]''::jsonb) FROM (SELECT * FROM %s c WHERE %s LIMIT 5001) x',
      con.child, core.recycle_fk_match(con.oid, 'c'))
      USING p_row INTO v_rows;
    FOR v_child IN SELECT value FROM jsonb_array_elements(v_rows) LOOP
      v_item := jsonb_build_object('t', con.child::text, 'd', p_depth, 'r', v_child);
      CONTINUE WHEN p_out @> jsonb_build_array(jsonb_build_object('t', con.child::text, 'r', v_child));
      IF jsonb_array_length(p_out) >= 5000 THEN
        p_capped := true;
        RETURN;
      END IF;
      p_out := p_out || jsonb_build_array(v_item);
      IF p_depth < 4 THEN
        SELECT o.p_out, o.p_capped INTO p_out, p_capped FROM core.recycle_collect(con.child, v_child, p_depth + 1, p_out, p_capped) o;
        IF p_capped THEN RETURN; END IF;
      END IF;
    END LOOP;
  END LOOP;
END;
$$;

-- Keys of rows whose link to the p_table row is set to null by the delete
CREATE OR REPLACE FUNCTION core.recycle_links(p_table regclass, p_row jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  con record;
  v_keys jsonb;
  v_out jsonb := '[]'::jsonb;
BEGIN
  FOR con IN
    SELECT c.oid, c.conname, c.conrelid::regclass AS child,
      (SELECT array_agg(a.attname ORDER BY a.attnum) FROM pg_index i JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = ANY (i.indkey)
        WHERE i.indrelid = c.conrelid AND i.indisprimary) AS pk
    FROM pg_constraint c
    WHERE c.contype = 'f' AND c.confrelid = p_table AND c.confdeltype = 'n'
    ORDER BY c.conrelid::regclass::text, c.conname
  LOOP
    CONTINUE WHEN con.pk IS NULL;
    EXECUTE format('SELECT jsonb_agg(k) FROM (SELECT (SELECT jsonb_object_agg(e.key, e.value) FROM jsonb_each(to_jsonb(c)) e WHERE e.key = ANY (%L::text[])) AS k FROM %s c WHERE %s LIMIT 5000) x',
      con.pk, con.child, core.recycle_fk_match(con.oid, 'c'))
      USING p_row INTO v_keys;
    IF v_keys IS NOT NULL THEN
      v_out := v_out || jsonb_build_array(jsonb_build_object('t', con.child::text, 'con', con.conname, 'keys', v_keys));
    END IF;
  END LOOP;
  RETURN v_out;
END;
$$;

-- Inserts one row from its jsonb copy (only columns present in the copy; generated columns left to the database)
CREATE OR REPLACE FUNCTION core.recycle_insert(p_table regclass, p_row jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_cols text;
BEGIN
  SELECT string_agg(quote_ident(a.attname), ', ' ORDER BY a.attnum) INTO v_cols
  FROM pg_attribute a
  WHERE a.attrelid = p_table AND a.attnum > 0 AND NOT a.attisdropped AND a.attgenerated = '' AND p_row ? a.attname;
  EXECUTE format('INSERT INTO %s (%s) OVERRIDING SYSTEM VALUE SELECT %s FROM jsonb_populate_record(NULL::%s, $1)',
    p_table, v_cols, v_cols, p_table) USING p_row;
END;
$$;

-- ============================================================ the trigger
CREATE OR REPLACE FUNCTION core.recycle_capture()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_row jsonb := to_jsonb(OLD);
  v_children jsonb := '[]'::jsonb;
  v_capped boolean := false;
BEGIN
  -- Whole company being deleted, or a clean-up that asked to skip the bin
  IF NOT EXISTS (SELECT 1 FROM public.tenants WHERE id = OLD.tenant_id)
     OR coalesce(current_setting('core.recycle_skip', true), '') = 'on' THEN
    RETURN OLD;
  END IF;

  SELECT o.p_out, o.p_capped INTO v_children, v_capped FROM core.recycle_collect(TG_RELID::regclass, v_row, 1, '[]'::jsonb, false) o;

  INSERT INTO core.recycle_bin (tenant_id, record_type, table_name, record_id, label, row_data, children, links, children_capped, deleted_by)
  VALUES (OLD.tenant_id, TG_ARGV[0], TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME, OLD.id, core.recycle_label(TG_ARGV[0], v_row),
    v_row, v_children, core.recycle_links(TG_RELID::regclass, v_row), v_capped, auth.uid());
  RETURN OLD;
END;
$$;

DROP TRIGGER IF EXISTS zzzz_recycle_bin ON accounting.invoices;
CREATE TRIGGER zzzz_recycle_bin BEFORE DELETE ON accounting.invoices FOR EACH ROW EXECUTE FUNCTION core.recycle_capture('invoice');
DROP TRIGGER IF EXISTS zzzz_recycle_bin ON accounting.bills;
CREATE TRIGGER zzzz_recycle_bin BEFORE DELETE ON accounting.bills FOR EACH ROW EXECUTE FUNCTION core.recycle_capture('bill');
DROP TRIGGER IF EXISTS zzzz_recycle_bin ON accounting.customers;
CREATE TRIGGER zzzz_recycle_bin BEFORE DELETE ON accounting.customers FOR EACH ROW EXECUTE FUNCTION core.recycle_capture('customer');
DROP TRIGGER IF EXISTS zzzz_recycle_bin ON accounting.vendors;
CREATE TRIGGER zzzz_recycle_bin BEFORE DELETE ON accounting.vendors FOR EACH ROW EXECUTE FUNCTION core.recycle_capture('vendor');
DROP TRIGGER IF EXISTS zzzz_recycle_bin ON crm.deals;
CREATE TRIGGER zzzz_recycle_bin BEFORE DELETE ON crm.deals FOR EACH ROW EXECUTE FUNCTION core.recycle_capture('deal');
DROP TRIGGER IF EXISTS zzzz_recycle_bin ON inventory.items;
CREATE TRIGGER zzzz_recycle_bin BEFORE DELETE ON inventory.items FOR EACH ROW EXECUTE FUNCTION core.recycle_capture('item');

-- ============================================================ bills keep their number when restored
-- prepare_bill gives every new bill the next number. While a restore runs (core.recycle_restore = 'on') it keeps the
-- bill's old number if no other bill uses it. Rewritten from the live definition; nothing else changes.
DO $x$
DECLARE src text; out text;
BEGIN
  src := pg_get_functiondef('accounting.prepare_bill()'::regprocedure);
  IF position('core.recycle_restore' IN src) = 0 THEN
    out := replace(src,
      $a$    NEW.bill_number := 'BILL-' || lpad(next_number::text, 4, '0');$a$,
      $b$    IF NOT (coalesce(current_setting('core.recycle_restore', true), '') = 'on'
        AND nullif(btrim(NEW.bill_number), '') IS NOT NULL
        AND NOT EXISTS (SELECT 1 FROM accounting.bills b WHERE b.tenant_id = NEW.tenant_id AND b.bill_number = NEW.bill_number)) THEN
      NEW.bill_number := 'BILL-' || lpad(next_number::text, 4, '0');
    END IF;$b$);
    IF out = src THEN RAISE EXCEPTION 'prepare_bill changed shape; update migration 916'; END IF;
    EXECUTE out;
  END IF;
END $x$;

-- ============================================================ gates
CREATE OR REPLACE FUNCTION core.recycle_can_see(b core.recycle_bin)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_owner uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = b.tenant_id AND m.user_id = auth.uid()) THEN
    RETURN false;
  END IF;
  IF b.tenant_id NOT IN (SELECT access.readable_tenants(core.recycle_module(b.record_type) || '.view')) THEN RETURN false; END IF;
  IF b.record_type = 'deal' AND b.tenant_id IN (SELECT rt.t FROM access.restricted_tenants('crm.view') rt) THEN
    v_owner := nullif(b.row_data->>'owner_id', '')::uuid;
    IF v_owner IS DISTINCT FROM auth.uid()
       AND NOT EXISTS (SELECT 1 FROM access.visible_owners('crm.view') vo WHERE vo.t = b.tenant_id AND vo.u = v_owner) THEN
      RETURN false;
    END IF;
  END IF;
  RETURN true;
END;
$$;

CREATE OR REPLACE FUNCTION core.recycle_can_restore(b core.recycle_bin)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT core.recycle_can_see(b)
    AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = b.tenant_id AND m.user_id = auth.uid() AND m.role <> 'viewer')
    AND access.gate(b.tenant_id, core.recycle_module(b.record_type) || '.edit') <> 'deny'
    AND (b.deleted_by = auth.uid()
      OR EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = b.tenant_id AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin'))
      OR access.gate(b.tenant_id, core.recycle_module(b.record_type) || '.delete') = 'allow');
$$;

-- Short facts for the list (amount, customer, email, value, SKU)
CREATE OR REPLACE FUNCTION core.recycle_summary(b core.recycle_bin)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT jsonb_strip_nulls(CASE b.record_type
    WHEN 'invoice' THEN jsonb_build_object('party', b.row_data->>'customer_name', 'amount', b.row_data->'amount', 'currency', b.row_data->>'currency',
      'lines', CASE WHEN jsonb_typeof(b.row_data->'line_items') = 'array' THEN jsonb_array_length(b.row_data->'line_items') END)
    WHEN 'bill' THEN jsonb_build_object('party', (SELECT v.name FROM accounting.vendors v WHERE v.id = nullif(b.row_data->>'vendor_id', '')::uuid),
      'amount', b.row_data->'amount', 'currency', b.row_data->>'currency',
      'lines', CASE WHEN jsonb_typeof(b.row_data->'line_items') = 'array' THEN jsonb_array_length(b.row_data->'line_items') END)
    WHEN 'deal' THEN jsonb_build_object('amount', b.row_data->'value')
    WHEN 'item' THEN jsonb_build_object('amount', b.row_data->'price', 'sku', b.row_data->>'sku')
    ELSE jsonb_build_object('email', b.row_data->>'email', 'phone', b.row_data->>'phone') END);
$$;

-- ============================================================ RPCs
-- What is in the bin. p_type: invoice, bill, customer, vendor, deal, item. p_search: text in the name or number.
CREATE OR REPLACE FUNCTION core.recycle_bin_list(p_tenant uuid, p_type text DEFAULT NULL, p_search text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_q text := nullif(btrim(coalesce(p_search, '')), '');
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'You are not a member of this company' USING ERRCODE = '42501';
  END IF;

  RETURN jsonb_build_object(
    'rows', (SELECT coalesce(jsonb_agg(jsonb_build_object(
        'id', (s.b).id, 'type', (s.b).record_type, 'record_id', (s.b).record_id, 'label', (s.b).label,
        'summary', core.recycle_summary(s.b), 'children', jsonb_array_length((s.b).children),
        'deleted_at', (s.b).deleted_at, 'deleted_by', (s.b).deleted_by, 'deleted_by_name', core.attachment_person((s.b).deleted_by),
        'expires_at', (s.b).expires_at, 'days_left', greatest(0, ceil(extract(epoch FROM (s.b).expires_at - now()) / 86400))::int,
        'can_restore', core.recycle_can_restore(s.b)) ORDER BY (s.b).deleted_at DESC), '[]'::jsonb)
      FROM (SELECT x AS b FROM core.recycle_bin x
        WHERE x.tenant_id = p_tenant AND x.restored_at IS NULL AND x.expires_at > now()
          AND (p_type IS NULL OR x.record_type = p_type)
          AND (v_q IS NULL OR x.label ILIKE '%' || v_q || '%' OR x.record_id::text = v_q)
          AND core.recycle_can_see(x)
        ORDER BY x.deleted_at DESC LIMIT 500) s),
    'counts', (SELECT coalesce(jsonb_object_agg(t, n), '{}'::jsonb) FROM (
        SELECT b.record_type AS t, count(*) AS n FROM core.recycle_bin b
        WHERE b.tenant_id = p_tenant AND b.restored_at IS NULL AND b.expires_at > now() AND core.recycle_can_see(b)
        GROUP BY b.record_type) c),
    'people', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', m.user_id, 'name', core.attachment_person(m.user_id),
        'role', m.role, 'is_me', m.user_id = auth.uid()) ORDER BY core.attachment_person(m.user_id)), '[]'::jsonb)
      FROM public.tenant_members m WHERE m.tenant_id = p_tenant),
    'keep_days', 30);
END;
$$;

-- One entry with its saved values and what comes back with it
CREATE OR REPLACE FUNCTION core.recycle_bin_entry(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE b core.recycle_bin;
BEGIN
  SELECT * INTO b FROM core.recycle_bin WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND OR NOT core.recycle_can_see(b) THEN RAISE EXCEPTION 'This item is not in the recycle bin'; END IF;
  RETURN jsonb_build_object(
    'id', b.id, 'type', b.record_type, 'record_id', b.record_id, 'label', b.label, 'summary', core.recycle_summary(b),
    'values', b.row_data - 'tenant_id',
    'related', (SELECT coalesce(jsonb_agg(jsonb_build_object('table', x.t, 'name', core.recycle_thing(x.t::regclass), 'count', x.n) ORDER BY x.t), '[]'::jsonb)
      FROM (SELECT c->>'t' AS t, count(*) AS n FROM jsonb_array_elements(b.children) c GROUP BY 1) x WHERE to_regclass(x.t) IS NOT NULL),
    'relinks', (SELECT coalesce(jsonb_agg(jsonb_build_object('table', l->>'t', 'name', core.recycle_thing((l->>'t')::regclass), 'count', jsonb_array_length(l->'keys'))), '[]'::jsonb)
      FROM jsonb_array_elements(b.links) l WHERE to_regclass(l->>'t') IS NOT NULL),
    'children_capped', b.children_capped,
    'deleted_at', b.deleted_at, 'deleted_by_name', core.attachment_person(b.deleted_by), 'expires_at', b.expires_at,
    'restored_at', b.restored_at, 'can_restore', core.recycle_can_restore(b) AND b.restored_at IS NULL AND b.expires_at > now());
END;
$$;

-- Puts a record back. All or nothing: any missing reference or broken rule stops it with a plain reason.
CREATE OR REPLACE FUNCTION core.recycle_bin_restore(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  b core.recycle_bin;
  v_table regclass;
  c jsonb;
  l jsonb;
  v_child regclass;
  v_set text;
  v_match text;
  v_pk text;
  v_n int;
  v_children int := 0;
  v_relinked int := 0;
  v_cleared text[] := '{}';
  v_con text; v_tab text; v_sch text; v_ref regclass; v_msg text;
BEGIN
  SELECT * INTO b FROM core.recycle_bin WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR NOT core.recycle_can_see(b) THEN RAISE EXCEPTION 'This item is not in the recycle bin'; END IF;
  IF b.restored_at IS NOT NULL THEN RAISE EXCEPTION '% has already been restored', b.label; END IF;
  IF b.expires_at <= now() THEN RAISE EXCEPTION '% was deleted more than 30 days ago and can no longer be restored', b.label; END IF;
  IF NOT core.recycle_can_restore(b) THEN
    IF EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = b.tenant_id AND m.user_id = auth.uid() AND m.role = 'viewer') THEN
      RAISE EXCEPTION 'You have view-only access, so you can''t restore deleted records' USING ERRCODE = '42501';
    END IF;
    RAISE EXCEPTION 'Only the person who deleted %, or an owner or admin, can restore it', b.label USING ERRCODE = '42501';
  END IF;
  v_table := to_regclass(b.table_name);
  IF v_table IS NULL THEN RAISE EXCEPTION '% can''t be restored because its table no longer exists', b.label; END IF;
  EXECUTE format('SELECT count(*) FROM %s WHERE id = $1', v_table) USING b.record_id INTO v_n;
  IF v_n > 0 THEN RAISE EXCEPTION '% is already back in the list', b.label; END IF;

  PERFORM set_config('core.recycle_restore', 'on', true);
  BEGIN
    PERFORM core.recycle_insert(v_table, b.row_data);

    -- Rows that went with it, parents first. Rows the insert triggers just made for the same record in those tables
    -- (a new stage history line, for example) are cleared first so the record comes back exactly as it was.
    FOR c IN SELECT value FROM jsonb_array_elements(b.children) ORDER BY (value->>'d')::int LOOP
      v_child := to_regclass(c->>'t');
      IF v_child IS NULL THEN RAISE EXCEPTION 'TABLE_GONE'; END IF;
      IF (c->>'d')::int = 1 AND NOT (c->>'t' = ANY (v_cleared)) THEN
        FOR v_match IN SELECT core.recycle_fk_match(con.oid, 'x') FROM pg_constraint con
          WHERE con.contype = 'f' AND con.confrelid = v_table AND con.conrelid = v_child AND con.confdeltype = 'c'
        LOOP
          EXECUTE format('DELETE FROM %s x WHERE %s', v_child, v_match) USING b.row_data;
        END LOOP;
        v_cleared := v_cleared || (c->>'t');
      END IF;
      PERFORM core.recycle_insert(v_child, c->'r');
      v_children := v_children + 1;
    END LOOP;

    -- Re-link rows that were unlinked, only where they are still unlinked
    FOR l IN SELECT value FROM jsonb_array_elements(b.links) LOOP
      v_child := to_regclass(l->>'t');
      CONTINUE WHEN v_child IS NULL;
      SELECT string_agg(format('%I = ($1->>%L)::%s', ca.attname, pa.attname, format_type(ca.atttypid, ca.atttypmod)), ', '),
             string_agg(format('x.%I IS NULL', ca.attname), ' AND ')
        INTO v_set, v_match
      FROM pg_constraint con
      CROSS JOIN LATERAL unnest(con.conkey, con.confkey) k(ck, pk)
      JOIN pg_attribute ca ON ca.attrelid = con.conrelid AND ca.attnum = k.ck
      JOIN pg_attribute pa ON pa.attrelid = con.confrelid AND pa.attnum = k.pk
      WHERE con.conrelid = v_child AND con.conname = l->>'con' AND con.confrelid = v_table;
      CONTINUE WHEN v_set IS NULL;
      SELECT string_agg(format('x.%I = (e->>%L)::%s', a.attname, a.attname, format_type(a.atttypid, a.atttypmod)), ' AND ')
        INTO v_pk
      FROM pg_index i JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = ANY (i.indkey)
      WHERE i.indrelid = v_child AND i.indisprimary;
      CONTINUE WHEN v_pk IS NULL;
      BEGIN
        EXECUTE format('UPDATE %s x SET %s WHERE %s AND EXISTS (SELECT 1 FROM jsonb_array_elements($2) e WHERE %s)', v_child, v_set, v_match, v_pk)
          USING b.row_data, l->'keys';
        GET DIAGNOSTICS v_n = ROW_COUNT;
        v_relinked := v_relinked + v_n;
      EXCEPTION WHEN OTHERS THEN
        NULL; -- a row that may no longer be linked (closed, posted) keeps its current state; the record itself is back
      END;
    END LOOP;
  EXCEPTION
    WHEN foreign_key_violation THEN
      GET STACKED DIAGNOSTICS v_con = CONSTRAINT_NAME, v_tab = TABLE_NAME, v_sch = SCHEMA_NAME;
      SELECT con.confrelid::regclass INTO v_ref FROM pg_constraint con
        WHERE con.conname = v_con AND con.conrelid = to_regclass(quote_ident(v_sch) || '.' || quote_ident(v_tab));
      PERFORM set_config('core.recycle_restore', '', true);
      RAISE EXCEPTION '% can''t be restored because the % it is linked to has been deleted. Restore or add that first, then try again.',
        b.label, coalesce(core.recycle_thing(v_ref), 'record');
    WHEN unique_violation THEN
      PERFORM set_config('core.recycle_restore', '', true);
      RAISE EXCEPTION '% can''t be restored because another record now uses the same number, code or name. Change that one first, then try again.', b.label;
    WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT;
      PERFORM set_config('core.recycle_restore', '', true);
      IF v_msg = 'TABLE_GONE' THEN
        RAISE EXCEPTION '% can''t be restored because part of it was stored in a table that no longer exists', b.label;
      END IF;
      IF v_msg ~* 'not found$' THEN
        RAISE EXCEPTION '% can''t be restored: %. If it was deleted too, restore it from the recycle bin first, then try again.', b.label, v_msg;
      END IF;
      RAISE EXCEPTION '% can''t be restored: %', b.label, v_msg;
  END;
  PERFORM set_config('core.recycle_restore', '', true);

  UPDATE core.recycle_bin SET restored_at = now(), restored_by = auth.uid() WHERE id = b.id;
  RETURN jsonb_build_object('restored', true, 'id', b.id, 'type', b.record_type, 'record_id', b.record_id, 'label', b.label,
    'children', v_children, 'relinked', v_relinked);
END;
$$;

-- Daily clear-out: expired entries, and entries restored more than 30 days ago
CREATE OR REPLACE FUNCTION core.recycle_bin_purge()
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE n int;
BEGIN
  DELETE FROM core.recycle_bin WHERE expires_at <= now() OR (restored_at IS NOT NULL AND restored_at < now() - interval '30 days');
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END;
$$;

SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname = 'recycle-bin-purge';
SELECT cron.schedule('recycle-bin-purge', '35 3 * * *', 'SELECT core.recycle_bin_purge()');

-- ============================================================ grants
REVOKE ALL ON FUNCTION core.recycle_module(text), core.recycle_label(text, jsonb), core.recycle_thing(regclass),
  core.recycle_fk_match(oid, text), core.recycle_collect(regclass, jsonb, int, jsonb, boolean), core.recycle_links(regclass, jsonb),
  core.recycle_insert(regclass, jsonb), core.recycle_capture(), core.recycle_can_see(core.recycle_bin),
  core.recycle_can_restore(core.recycle_bin), core.recycle_summary(core.recycle_bin), core.recycle_bin_purge()
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION core.recycle_bin_list(uuid, text, text), core.recycle_bin_entry(uuid, uuid), core.recycle_bin_restore(uuid, uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION core.recycle_bin_list(uuid, text, text), core.recycle_bin_entry(uuid, uuid), core.recycle_bin_restore(uuid, uuid)
  TO authenticated;

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
NOTIFY pgrst, 'reload schema';
