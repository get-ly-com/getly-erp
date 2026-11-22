-- Migration 250: 10-minute quick start (additive only)
-- quick_start_agents: switch on only the AI agents that fit the company's modules and size.
-- load_sample_data / remove_sample_data: a few sample customers, invoices and expenses so the
-- Finance cockpit has something to show before real data is imported. Every sample row is
-- tracked in accounting.sample_rows so it can be removed in one click.

CREATE TABLE IF NOT EXISTS accounting.sample_rows (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind TEXT NOT NULL,
  ref_id UUID NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, kind, ref_id)
);
ALTER TABLE accounting.sample_rows DROP CONSTRAINT IF EXISTS sample_rows_kind_check;
ALTER TABLE accounting.sample_rows ADD CONSTRAINT sample_rows_kind_check CHECK (kind IN ('customer', 'invoice', 'expense', 'journal', 'payment'));
ALTER TABLE accounting.sample_rows ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS sample_rows_member ON accounting.sample_rows;
CREATE POLICY sample_rows_member ON accounting.sample_rows FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid()));

CREATE OR REPLACE FUNCTION accounting.quick_start_agents(p_tenant UUID, p_size TEXT, p_modules TEXT[])
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_on TEXT[] := ARRAY['cfo', 'tax', 'ceo'];
  r RECORD;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_modules && ARRAY['crm', 'shop', 'pos', 'marketing'] THEN v_on := array_append(v_on, 'sales_ops'); END IF;
  IF p_modules && ARRAY['inventory', 'procurement', 'manufacturing', 'supply_chain'] THEN v_on := array_append(v_on, 'inventory'); END IF;
  IF p_modules && ARRAY['chat', 'field'] THEN v_on := array_append(v_on, 'support'); END IF;
  IF coalesce(p_size, '1') <> '1' THEN v_on := array_append(v_on, 'hr'); END IF;
  FOR r IN SELECT code FROM core.ai_agents LOOP
    INSERT INTO core.ai_agent_settings (tenant_id, agent, mode, updated_by, updated_at)
    VALUES (p_tenant, r.code, CASE WHEN r.code = ANY (v_on) THEN 'suggest' ELSE 'off' END, auth.uid(), now())
    ON CONFLICT (tenant_id, agent) DO UPDATE SET mode = EXCLUDED.mode, updated_by = EXCLUDED.updated_by, updated_at = now();
  END LOOP;
  RETURN json_build_object('on', (SELECT array_agg(code) FROM core.ai_agents WHERE code = ANY (v_on)),
                           'off', (SELECT coalesce(array_agg(code), '{}') FROM core.ai_agents WHERE NOT code = ANY (v_on)));
END $$;

CREATE OR REPLACE FUNCTION accounting.load_sample_data(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_cur TEXT;
  v_cust UUID;
  v_id UUID;
  v_names TEXT[] := ARRAY['Sample: Northwind Traders', 'Sample: Blue Harbor Cafe', 'Sample: Atlas Builders'];
  v_inv JSONB := '[[0,1200,"paid",-40,-30],[0,850,"sent",-35,-5],[1,430,"sent",-12,18],[2,2600,"sent",-50,-20],[1,640,"paid",-25,-10],[2,1900,"draft",-2,28]]';
  v_exp JSONB := '[["Rent",900,-28],["Software",120,-20],["Utilities",210,-14],["Travel",340,-6]]';
  v_custs UUID[] := '{}';
  e JSONB;
  n INT := 0;
  v_bank UUID;
  v_equity UUID;
  v_paid INT := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF EXISTS (SELECT 1 FROM accounting.sample_rows WHERE tenant_id = p_tenant) THEN
    RETURN json_build_object('already', true);
  END IF;
  SELECT base_currency INTO v_cur FROM accounting.settings WHERE tenant_id = p_tenant;
  v_cur := coalesce(nullif(v_cur, ''), 'USD');
  -- An opening bank balance, so the cockpit starts from a believable cash position
  SELECT id INTO v_bank FROM accounting.accounts WHERE tenant_id = p_tenant AND is_cash AND is_active ORDER BY code LIMIT 1;
  SELECT id INTO v_equity FROM accounting.accounts WHERE tenant_id = p_tenant AND type = 'equity' AND is_active ORDER BY code LIMIT 1;
  IF v_bank IS NOT NULL AND v_equity IS NOT NULL THEN
    v_id := accounting.create_journal_entry(p_tenant, current_date - 60, 'Sample: opening bank balance', jsonb_build_array(
      jsonb_build_object('account_id', v_bank, 'debit', 25000, 'credit', 0),
      jsonb_build_object('account_id', v_equity, 'debit', 0, 'credit', 25000)));
    INSERT INTO accounting.sample_rows (tenant_id, kind, ref_id) VALUES (p_tenant, 'journal', v_id);
  END IF;
  FOR i IN 1 .. array_length(v_names, 1) LOOP
    INSERT INTO accounting.customers (tenant_id, name, email) VALUES (p_tenant, v_names[i], 'sample' || i || '@example.com') RETURNING id INTO v_cust;
    INSERT INTO accounting.sample_rows (tenant_id, kind, ref_id) VALUES (p_tenant, 'customer', v_cust);
    v_custs := v_custs || v_cust;
  END LOOP;
  FOR e IN SELECT * FROM jsonb_array_elements(v_inv) LOOP
    n := n + 1;
    -- Invoices always start as drafts (prepare_invoice); the sample ones are then marked sent
    INSERT INTO accounting.invoices (tenant_id, invoice_number, amount, description, customer_id, customer_name,
      invoice_date, due_date, currency, line_items)
    VALUES (p_tenant, 'SAMPLE-' || to_char(clock_timestamp(), 'YYMMDDHH24MISSMS') || '-' || n, (e->>1)::numeric, 'Sample invoice',
      v_custs[(e->>0)::int + 1], v_names[(e->>0)::int + 1],
      current_date + (e->>3)::int, current_date + (e->>4)::int, v_cur,
      jsonb_build_array(jsonb_build_object('description', 'Sample service', 'quantity', 1, 'unit_price', (e->>1)::numeric)))
    RETURNING id INTO v_id;
    IF e->>2 <> 'draft' THEN UPDATE accounting.invoices SET status = 'sent' WHERE id = v_id; END IF;
    INSERT INTO accounting.sample_rows (tenant_id, kind, ref_id) VALUES (p_tenant, 'invoice', v_id);
    -- Paid invoices go through record_payment so the books and "days to get paid" are real
    IF e->>2 = 'paid' AND v_bank IS NOT NULL THEN
      INSERT INTO accounting.sample_rows (tenant_id, kind, ref_id) VALUES (p_tenant, 'payment',
        accounting.record_payment(p_tenant, v_id, NULL, v_bank, current_date + (e->>4)::int - 3, (e->>1)::numeric, 'Sample payment', NULL));
      v_paid := v_paid + 1;
    END IF;
  END LOOP;
  FOR e IN SELECT * FROM jsonb_array_elements(v_exp) LOOP
    INSERT INTO accounting.expenses (tenant_id, amount, category, description, expense_date)
    VALUES (p_tenant, (e->>1)::numeric, e->>0, 'Sample expense', current_date + (e->>2)::int) RETURNING id INTO v_id;
    INSERT INTO accounting.sample_rows (tenant_id, kind, ref_id) VALUES (p_tenant, 'expense', v_id);
  END LOOP;
  RETURN json_build_object('customers', 3, 'invoices', n, 'paid', v_paid, 'opening_balance', v_bank IS NOT NULL, 'expenses', jsonb_array_length(v_exp), 'currency', v_cur);
END $$;

CREATE OR REPLACE FUNCTION accounting.remove_sample_data(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_void INT;
  r RECORD;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  FOR r IN SELECT ref_id FROM accounting.sample_rows WHERE tenant_id = p_tenant AND kind = 'payment' LOOP
    BEGIN PERFORM accounting.void_payment(p_tenant, r.ref_id); EXCEPTION WHEN OTHERS THEN NULL; END;
  END LOOP;
  FOR r IN SELECT ref_id FROM accounting.sample_rows WHERE tenant_id = p_tenant AND kind = 'journal' LOOP
    BEGIN PERFORM accounting.reverse_journal_entry(p_tenant, r.ref_id); EXCEPTION WHEN OTHERS THEN NULL; END;
  END LOOP;
  -- Sent invoices cannot be deleted (protect_posted_invoice), so they are voided and kept for the audit trail
  UPDATE accounting.invoices SET status = 'void' WHERE tenant_id = p_tenant AND status <> 'draft' AND status <> 'void'
    AND id IN (SELECT ref_id FROM accounting.sample_rows WHERE tenant_id = p_tenant AND kind = 'invoice');
  GET DIAGNOSTICS v_void = ROW_COUNT;
  DELETE FROM accounting.invoices WHERE tenant_id = p_tenant AND status = 'draft'
    AND id IN (SELECT ref_id FROM accounting.sample_rows WHERE tenant_id = p_tenant AND kind = 'invoice');
  DELETE FROM accounting.expenses WHERE tenant_id = p_tenant AND id IN (SELECT ref_id FROM accounting.sample_rows WHERE tenant_id = p_tenant AND kind = 'expense');
  DELETE FROM accounting.customers c WHERE c.tenant_id = p_tenant
    AND c.id IN (SELECT ref_id FROM accounting.sample_rows WHERE tenant_id = p_tenant AND kind = 'customer')
    AND NOT EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.customer_id = c.id);
  DELETE FROM accounting.sample_rows WHERE tenant_id = p_tenant;
  RETURN json_build_object('removed', true, 'voided', v_void, 'left', 0);
END $$;

CREATE OR REPLACE FUNCTION accounting.has_sample_data(p_tenant UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT EXISTS (SELECT 1 FROM accounting.sample_rows WHERE tenant_id = p_tenant)
  AND EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) $$;

REVOKE ALL ON FUNCTION accounting.quick_start_agents(UUID, TEXT, TEXT[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.load_sample_data(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.remove_sample_data(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.has_sample_data(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.quick_start_agents(UUID, TEXT, TEXT[]) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.load_sample_data(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.remove_sample_data(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.has_sample_data(UUID) TO authenticated;
