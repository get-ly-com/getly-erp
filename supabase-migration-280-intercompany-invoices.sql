-- 280: Intercompany invoices for groups.
-- The seller raises one invoice; Get-ly creates the matching bill in the buyer's books,
-- registers the pair so consolidation removes the sale, the purchase and the open
-- receivable/payable, and checks permissions in every company through the Access Brain.
-- Additive only: new table + new functions; consolidation_build gets a text-patched
-- replacement that keeps every existing section and adds one.

CREATE TABLE IF NOT EXISTS accounting.intercompany_invoices (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id UUID NOT NULL REFERENCES accounting.company_groups(id) ON DELETE CASCADE,
  from_tenant UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  to_tenant UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  invoice_id UUID NOT NULL REFERENCES accounting.invoices(id) ON DELETE CASCADE,
  bill_id UUID NOT NULL REFERENCES accounting.bills(id) ON DELETE CASCADE,
  ic_entry_id UUID REFERENCES accounting.intercompany_entries(id) ON DELETE SET NULL,
  rate NUMERIC NOT NULL,
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (invoice_id), UNIQUE (bill_id)
);
CREATE INDEX IF NOT EXISTS intercompany_invoices_group_idx ON accounting.intercompany_invoices (group_id);
ALTER TABLE accounting.intercompany_invoices ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS intercompany_invoices_read ON accounting.intercompany_invoices;
CREATE POLICY intercompany_invoices_read ON accounting.intercompany_invoices FOR SELECT
  USING (EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.user_id = auth.uid() AND m.tenant_id IN (from_tenant, to_tenant)));
GRANT SELECT ON accounting.intercompany_invoices TO authenticated;

-- Group-level permission: the caller must hold the permission in EVERY company of the group.
-- Owners/admins pass; anyone else needs an Access Brain rule that allows p_key in that company.
CREATE OR REPLACE FUNCTION access.group_allows(p_group uuid, p_key text, p_user uuid DEFAULT NULL)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_user uuid := coalesce(p_user, auth.uid()); c record; v_role text;
BEGIN
  IF v_user IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.group_companies WHERE group_id = p_group) THEN RETURN false; END IF;
  FOR c IN SELECT tenant_id FROM accounting.group_companies WHERE group_id = p_group LOOP
    SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = c.tenant_id AND user_id = v_user;
    IF v_role IS NULL THEN RETURN false; END IF;
    IF access.policy_block(c.tenant_id) IS NOT NULL THEN RETURN false; END IF;
    IF v_role IN ('owner', 'admin') THEN
      -- an explicit deny rule still wins over the base role
      IF access.has_layer(c.tenant_id, v_user) AND (access.decide(c.tenant_id, v_user, p_key) ->> 'why') <> 'No rule gives this permission'
         AND NOT (access.decide(c.tenant_id, v_user, p_key) ->> 'allowed')::boolean THEN RETURN false; END IF;
      CONTINUE;
    END IF;
    IF NOT coalesce((access.decide(c.tenant_id, v_user, p_key) ->> 'allowed')::boolean, false) THEN RETURN false; END IF;
  END LOOP;
  RETURN true;
END $$;
GRANT EXECUTE ON FUNCTION access.group_allows(uuid, text, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION access.require_group_permission(p_group uuid, p_key text)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT access.group_allows(p_group, p_key) THEN
    RAISE EXCEPTION 'You need % permission in every company of this group', p_key USING ERRCODE = '42501';
  END IF;
END $$;

-- Raise an intercompany invoice from p_tenant (seller) to p_to (buyer).
-- p_lines: [{description, quantity, unit_price, expense_account}] — expense_account is the buyer's.
-- The invoice is in the seller's currency; the bill is in the same currency at p_rate (seller -> buyer home).
CREATE OR REPLACE FUNCTION accounting.create_intercompany_invoice(
  p_tenant uuid, p_to uuid, p_date date, p_due date, p_lines jsonb, p_rate numeric, p_memo text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  the_group uuid := accounting.require_group(p_tenant);
  seller_cur text := accounting.base_currency(p_tenant);
  buyer_cur text := accounting.base_currency(p_to);
  rate numeric;
  v_customer uuid; v_vendor uuid;
  seller_name text; buyer_name text;
  inv_lines jsonb; bill_lines jsonb;
  total numeric;
  v_inv uuid; v_bill uuid; v_ie uuid; v_id uuid;
  inv_no text; bill_no text;
  inv_entry uuid; bill_entry uuid;
  note text := trim(coalesce(p_memo, ''));
BEGIN
  PERFORM access.require_group_permission(the_group, 'accounting.manage');
  IF p_to = p_tenant THEN RAISE EXCEPTION 'Choose another company in the group'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.group_companies WHERE group_id = the_group AND tenant_id = p_to) THEN
    RAISE EXCEPTION 'Both companies must be in the group';
  END IF;
  IF jsonb_typeof(p_lines) <> 'array' OR jsonb_array_length(p_lines) = 0 THEN RAISE EXCEPTION 'Add at least one line'; END IF;
  IF length(note) = 0 THEN RAISE EXCEPTION 'Enter a description'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_lines) l
      WHERE coalesce((l->>'quantity')::numeric, 0) <= 0 OR coalesce((l->>'unit_price')::numeric, 0) <= 0
         OR NOT EXISTS (SELECT 1 FROM accounting.accounts a WHERE a.id::text = l->>'expense_account'
                          AND a.tenant_id = p_to AND a.type IN ('expense', 'asset') AND a.is_active)) THEN
    RAISE EXCEPTION 'Each line needs a quantity, a price and an expense account in the buying company';
  END IF;

  IF seller_cur = buyer_cur THEN rate := 1;
  ELSIF coalesce(p_rate, 0) <= 0 THEN RAISE EXCEPTION 'Enter the rate from % to %', seller_cur, buyer_cur;
  ELSE rate := p_rate; END IF;

  SELECT name INTO seller_name FROM public.tenants WHERE id = p_tenant;
  SELECT name INTO buyer_name FROM public.tenants WHERE id = p_to;

  SELECT id INTO v_customer FROM accounting.customers WHERE tenant_id = p_tenant AND name = buyer_name LIMIT 1;
  IF v_customer IS NULL THEN
    INSERT INTO accounting.customers (tenant_id, name) VALUES (p_tenant, buyer_name) RETURNING id INTO v_customer;
  END IF;
  SELECT id INTO v_vendor FROM accounting.vendors WHERE tenant_id = p_to AND name = seller_name LIMIT 1;
  IF v_vendor IS NULL THEN
    INSERT INTO accounting.vendors (tenant_id, name) VALUES (p_to, seller_name) RETURNING id INTO v_vendor;
  END IF;

  SELECT jsonb_agg(jsonb_build_object('description', coalesce(l->>'description', note),
           'quantity', (l->>'quantity')::numeric, 'unit_price', (l->>'unit_price')::numeric)),
         jsonb_agg(jsonb_build_object('description', coalesce(l->>'description', note), 'account_id', l->>'expense_account',
           'amount', round((l->>'quantity')::numeric * (l->>'unit_price')::numeric, 2))),
         sum(round((l->>'quantity')::numeric * (l->>'unit_price')::numeric, 2))
    INTO inv_lines, bill_lines, total
    FROM jsonb_array_elements(p_lines) l;

  inv_no := 'IC-' || to_char(p_date, 'YYMMDD') || '-' || upper(substr(md5(gen_random_uuid()::text), 1, 5));
  bill_no := inv_no;

  INSERT INTO accounting.invoices (tenant_id, invoice_number, amount, status, description, customer_id, customer_name,
      invoice_date, due_date, line_items, currency, exchange_rate)
    VALUES (p_tenant, inv_no, total, 'draft', 'Intercompany: ' || note, v_customer, buyer_name,
      p_date, p_due, inv_lines, seller_cur, 1)
    RETURNING id INTO v_inv;
  UPDATE accounting.invoices SET status = 'sent' WHERE id = v_inv;

  INSERT INTO accounting.bills (tenant_id, vendor_id, bill_number, vendor_ref, bill_date, due_date, status, line_items,
      amount, notes, currency, exchange_rate)
    VALUES (p_to, v_vendor, bill_no, inv_no, p_date, p_due, 'draft', bill_lines,
      total, 'Intercompany: ' || note, seller_cur, rate)
    RETURNING id INTO v_bill;
  UPDATE accounting.bills SET status = 'open' WHERE id = v_bill;

  SELECT id INTO inv_entry FROM accounting.journal_entries WHERE tenant_id = p_tenant AND source_type = 'invoice' AND source_id = v_inv AND reversal_of IS NULL ORDER BY created_at DESC LIMIT 1;
  SELECT id INTO bill_entry FROM accounting.journal_entries WHERE tenant_id = p_to AND source_type = 'bill' AND source_id = v_bill AND reversal_of IS NULL ORDER BY created_at DESC LIMIT 1;

  -- Registered as a 'charge' so consolidation removes the sale and the purchase.
  INSERT INTO accounting.intercompany_entries (group_id, kind, from_tenant, to_tenant, entry_date, from_amount, to_amount,
      memo, from_entry, to_entry, created_by)
    VALUES (the_group, 'charge', p_tenant, p_to, p_date, total, round(total * rate, 2), 'Invoice ' || inv_no || ': ' || note,
      inv_entry, bill_entry, auth.uid())
    RETURNING id INTO v_ie;

  INSERT INTO accounting.intercompany_invoices (group_id, from_tenant, to_tenant, invoice_id, bill_id, ic_entry_id, rate, created_by)
    VALUES (the_group, p_tenant, p_to, v_inv, v_bill, v_ie, rate, auth.uid())
    RETURNING id INTO v_id;
  RETURN v_id;
END $$;
GRANT EXECUTE ON FUNCTION accounting.create_intercompany_invoice(uuid, uuid, date, date, jsonb, numeric, text) TO authenticated;

-- List for the group screen
CREATE OR REPLACE FUNCTION accounting.intercompany_invoice_list(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE the_group uuid := accounting.require_group(p_tenant);
BEGIN
  IF NOT access.group_allows(the_group, 'accounting.view') AND NOT access.group_allows(the_group, 'accounting.manage') THEN
    RAISE EXCEPTION 'You need accounting access in every company of this group' USING ERRCODE = '42501';
  END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object(
      'id', x.id, 'number', i.invoice_number, 'date', i.invoice_date, 'memo', i.description,
      'seller', ts.name, 'buyer', tb.name, 'currency', i.currency, 'amount', i.amount,
      'seller_paid', i.amount_paid, 'buyer_paid', b.amount_paid, 'buyer_amount', b.base_amount,
      'buyer_currency', accounting.base_currency(x.to_tenant), 'invoice_status', i.status, 'bill_status', b.status)
      ORDER BY i.invoice_date DESC, x.created_at DESC)
    FROM accounting.intercompany_invoices x
    JOIN accounting.invoices i ON i.id = x.invoice_id
    JOIN accounting.bills b ON b.id = x.bill_id
    JOIN public.tenants ts ON ts.id = x.from_tenant
    JOIN public.tenants tb ON tb.id = x.to_tenant
    WHERE x.group_id = the_group), '[]'::jsonb);
END $$;
GRANT EXECUTE ON FUNCTION accounting.intercompany_invoice_list(uuid) TO authenticated;

-- Consolidation: add elimination of open intercompany invoice balances (seller AR 1200 vs buyer AP 2000),
-- and keep invoice-backed charges out of the Due-from/Due-to pairs (they live in AR/AP, not 1300/2300).
DO $patch$
DECLARE def text; marker text := '  -- 3. Acquisitions:';
  block text := $blk$
  -- 2b. Intercompany invoices still open: the seller's receivable against the buyer's payable
  FOR ch IN
    SELECT x.from_tenant, x.to_tenant, i.invoice_number, i.amount AS inv_amount, i.amount_paid AS inv_paid,
      b.amount AS bill_amount, b.amount_paid AS bill_paid, b.base_amount AS bill_base
    FROM accounting.intercompany_invoices x
    JOIN accounting.invoices i ON i.id = x.invoice_id
    JOIN accounting.bills b ON b.id = x.bill_id
    WHERE x.group_id = p_group AND i.invoice_date <= p_to AND i.status IN ('sent', 'partial', 'paid')
      AND EXISTS (SELECT 1 FROM jsonb_array_elements(members) m WHERE (m->>'id')::uuid = x.from_tenant)
      AND EXISTS (SELECT 1 FROM jsonb_array_elements(members) m WHERE (m->>'id')::uuid = x.to_tenant)
  LOOP
    v := round(greatest(ch.inv_amount - ch.inv_paid, 0) * accounting.group_rate(p_group, accounting.base_currency(ch.from_tenant), p_to, false), 2);
    v2 := round(ch.bill_base * greatest(ch.bill_amount - ch.bill_paid, 0) / nullif(ch.bill_amount, 0)
            * accounting.group_rate(p_group, accounting.base_currency(ch.to_tenant), p_to, false), 2);
    IF coalesce(v, 0) <> 0 OR coalesce(v2, 0) <> 0 THEN
      elims := elims || jsonb_build_array(
        jsonb_build_object('kind', 'intercompany', 'description', 'Remove intercompany receivable: ' || ch.invoice_number,
          'entity', ch.from_tenant, 'code', '1200', 'name', 'Accounts Receivable', 'type', 'asset', 'amount', -coalesce(v, 0)),
        jsonb_build_object('kind', 'intercompany', 'description', 'Remove intercompany payable: ' || ch.invoice_number,
          'entity', ch.to_tenant, 'code', '2000', 'name', 'Accounts Payable', 'type', 'liability', 'amount', coalesce(v2, 0)));
      IF coalesce(v, 0) <> coalesce(v2, 0) THEN
        elims := elims || jsonb_build_array(jsonb_build_object('kind', 'intercompany',
          'description', 'Exchange difference on intercompany invoice ' || ch.invoice_number,
          'code', '3360', 'name', 'Foreign currency translation reserve', 'type', 'equity', 'amount', coalesce(v, 0) - coalesce(v2, 0)));
      END IF;
    END IF;
  END LOOP;

$blk$;
BEGIN
  def := pg_get_functiondef('accounting.consolidation_build(uuid,date,date)'::regprocedure);
  IF position('2b. Intercompany invoices' IN def) > 0 THEN RETURN; END IF;
  IF position(marker IN def) = 0 THEN RAISE EXCEPTION 'consolidation_build layout changed; patch by hand'; END IF;
  def := replace(def, marker, block || marker);
  def := replace(def, 'WHERE i.group_id = p_group AND i.voided_at IS NULL AND i.entry_date <= p_to',
    'WHERE i.group_id = p_group AND i.voided_at IS NULL AND i.entry_date <= p_to'
    || ' AND NOT EXISTS (SELECT 1 FROM accounting.intercompany_invoices xi WHERE xi.ic_entry_id = i.id)');
  EXECUTE def;
END $patch$;

-- Voiding an invoice-backed register row through void_intercompany would reverse the invoice's own entry.
CREATE OR REPLACE FUNCTION accounting.guard_ic_invoice_void() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF NEW.voided_at IS NOT NULL AND OLD.voided_at IS NULL
     AND EXISTS (SELECT 1 FROM accounting.intercompany_invoices WHERE ic_entry_id = NEW.id) THEN
    RAISE EXCEPTION 'This came from an intercompany invoice: void or credit the invoice and the bill instead';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS guard_ic_invoice_void ON accounting.intercompany_entries;
CREATE TRIGGER guard_ic_invoice_void BEFORE UPDATE ON accounting.intercompany_entries
  FOR EACH ROW EXECUTE FUNCTION accounting.guard_ic_invoice_void();

-- Form options: the other group companies, their currency and their expense accounts
CREATE OR REPLACE FUNCTION accounting.intercompany_invoice_options(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE the_group uuid := accounting.require_group(p_tenant);
BEGIN
  RETURN jsonb_build_object(
    'currency', accounting.base_currency(p_tenant),
    'can_create', access.group_allows(the_group, 'accounting.manage'),
    'companies', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.tenant_id, 'name', t.name,
        'currency', accounting.base_currency(c.tenant_id),
        'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'code', a.code, 'name', a.name) ORDER BY a.code)
          FROM accounting.accounts a WHERE a.tenant_id = c.tenant_id AND a.type = 'expense' AND a.is_active), '[]'::jsonb))
        ORDER BY t.name)
      FROM accounting.group_companies c JOIN public.tenants t ON t.id = c.tenant_id
      WHERE c.group_id = the_group AND c.tenant_id <> p_tenant
        AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = c.tenant_id AND m.user_id = auth.uid())), '[]'::jsonb));
END $$;
GRANT EXECUTE ON FUNCTION accounting.intercompany_invoice_options(uuid) TO authenticated;
