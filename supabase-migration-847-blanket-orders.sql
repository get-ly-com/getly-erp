-- 847: Blanket purchase orders and call-offs (Inventory > Buying, /saas/inventory/blanket-orders)
--
-- A blanket order (BPO-0001) is an agreement with one supplier for a period: agreed prices per line, with a total quantity
-- and/or a value cap, and an optional minimum call-off. A manager activates it, so it is approved once.
-- A call-off picks lines and quantities and becomes a normal purchase order through accounting.save_purchase_order,
-- approved on the agreement (like procure.order_request does for purchase requests). Goods in, three-way match and bills
-- then work on that PO unchanged.
-- Rules: no call-off outside the agreement dates or over the remaining quantity or value; a warning (and a bell alert)
-- when a line passes 80% used. A daily job marks ended agreements as expired and sends expiry alerts 30 days ahead,
-- through crm.notifications like migration 812.
-- Formerly numbered 832 in the brief; round 5 assigned 847.

-- ============================================================ tables
CREATE TABLE procure.blanket_orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  vendor_id UUID NOT NULL REFERENCES accounting.vendors(id),
  title TEXT NOT NULL DEFAULT '' CHECK (length(title) <= 120),
  start_date DATE NOT NULL,
  end_date DATE NOT NULL,
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  payment_terms TEXT NOT NULL DEFAULT '' CHECK (length(payment_terms) <= 120),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'active', 'expired', 'closed')),
  notes TEXT NOT NULL DEFAULT '' CHECK (length(notes) <= 2000),
  created_by UUID,
  activated_by UUID,
  activated_at TIMESTAMPTZ,
  closed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number),
  CHECK (end_date >= start_date)
);
CREATE INDEX blanket_orders_vendor ON procure.blanket_orders (tenant_id, vendor_id);

CREATE TABLE procure.blanket_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES procure.blanket_orders(id) ON DELETE CASCADE,
  line_no INT NOT NULL,
  item_id UUID REFERENCES inventory.items(id),
  description TEXT NOT NULL CHECK (length(description) BETWEEN 1 AND 200),
  account_id UUID REFERENCES accounting.accounts(id),
  tax_rate_id UUID REFERENCES accounting.tax_rates(id),
  unit TEXT NOT NULL DEFAULT '' CHECK (length(unit) <= 20),
  agreed_price NUMERIC(14, 4) NOT NULL CHECK (agreed_price >= 0),
  total_qty NUMERIC(14, 2) CHECK (total_qty > 0),
  value_cap NUMERIC(14, 2) CHECK (value_cap > 0),
  min_qty NUMERIC(14, 2) CHECK (min_qty > 0),
  UNIQUE (order_id, line_no),
  CHECK (total_qty IS NOT NULL OR value_cap IS NOT NULL),
  CHECK (item_id IS NOT NULL OR account_id IS NOT NULL)
);
CREATE INDEX blanket_lines_item ON procure.blanket_lines (tenant_id, item_id) WHERE item_id IS NOT NULL;

-- One call-off is one purchase order. Deleting the PO (only possible while draft or rejected) frees the quantity again.
CREATE TABLE procure.blanket_calloffs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES procure.blanket_orders(id) ON DELETE RESTRICT,
  po_id UUID NOT NULL UNIQUE REFERENCES accounting.purchase_orders(id) ON DELETE CASCADE,
  request_id UUID REFERENCES procure.requests(id) ON DELETE SET NULL,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX blanket_calloffs_order ON procure.blanket_calloffs (order_id);

CREATE TABLE procure.blanket_calloff_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  calloff_id UUID NOT NULL REFERENCES procure.blanket_calloffs(id) ON DELETE CASCADE,
  line_id UUID NOT NULL REFERENCES procure.blanket_lines(id) ON DELETE RESTRICT,
  po_line INT NOT NULL,
  quantity NUMERIC(14, 2) NOT NULL CHECK (quantity > 0),
  unit_price NUMERIC(14, 4) NOT NULL,
  amount NUMERIC(14, 2) NOT NULL
);
CREATE INDEX blanket_calloff_lines_line ON procure.blanket_calloff_lines (line_id);

-- ============================================================ row level security (writes only through the functions)
ALTER TABLE procure.blanket_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE procure.blanket_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE procure.blanket_calloffs ENABLE ROW LEVEL SECURITY;
ALTER TABLE procure.blanket_calloff_lines ENABLE ROW LEVEL SECURITY;
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['blanket_orders', 'blanket_lines', 'blanket_calloffs', 'blanket_calloff_lines'] LOOP
    EXECUTE format('CREATE POLICY tenant_rows ON procure.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tenant_members.tenant_id FROM public.tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())))', t);
    EXECUTE format('REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON procure.%I FROM anon, authenticated', t);
  END LOOP;
END $$;
GRANT SELECT ON procure.blanket_orders, procure.blanket_lines, procure.blanket_calloffs, procure.blanket_calloff_lines TO authenticated;

-- ============================================================ helpers
CREATE FUNCTION procure.blanket_is_manager(p_tenant UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT coalesce(procure.my_role(p_tenant) IN ('owner', 'admin'), false) $$;

-- Called off, received and value per agreement line. Received is what arrived less what was rejected.
CREATE FUNCTION procure.blanket_usage(p_order UUID)
RETURNS TABLE (line_id UUID, called_qty NUMERIC, called_value NUMERIC, received NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT l.id,
    coalesce((SELECT sum(cl.quantity) FROM procure.blanket_calloff_lines cl WHERE cl.line_id = l.id), 0),
    coalesce((SELECT sum(cl.amount) FROM procure.blanket_calloff_lines cl WHERE cl.line_id = l.id), 0),
    coalesce((SELECT sum(rl.quantity - rl.rejected)
      FROM procure.blanket_calloff_lines cl
      JOIN procure.blanket_calloffs c ON c.id = cl.calloff_id
      JOIN procure.receipts rc ON rc.po_id = c.po_id
      JOIN procure.receipt_lines rl ON rl.receipt_id = rc.id AND rl.po_line = cl.po_line
      WHERE cl.line_id = l.id), 0)
  FROM procure.blanket_lines l WHERE l.order_id = p_order
$$;

-- Share used: the higher of quantity used and value used, in percent
CREATE FUNCTION procure.blanket_used_pct(p_total_qty NUMERIC, p_value_cap NUMERIC, p_qty NUMERIC, p_value NUMERIC)
RETURNS NUMERIC
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT round(greatest(
    CASE WHEN p_total_qty > 0 THEN p_qty / p_total_qty * 100 ELSE 0 END,
    CASE WHEN p_value_cap > 0 THEN p_value / p_value_cap * 100 ELSE 0 END), 1)
$$;

-- Shown status: an active agreement past its end date reads as expired even before the daily job runs
CREATE FUNCTION procure.blanket_status(b procure.blanket_orders)
RETURNS TEXT
LANGUAGE sql STABLE SET search_path = ''
AS $$ SELECT CASE WHEN b.status = 'active' AND b.end_date < current_date THEN 'expired' ELSE b.status END $$;

-- Bell alert to owners and admins, and to whoever set the agreement up (not the person acting)
CREATE FUNCTION procure.blanket_notify(b procure.blanket_orders, p_title TEXT, p_body TEXT, p_key TEXT)
RETURNS VOID
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT b.tenant_id, m.user_id, left(p_title, 200), left(p_body, 1000), '/saas/inventory/blanket-orders?open=' || b.id, p_key
  FROM public.tenant_members m
  WHERE m.tenant_id = b.tenant_id AND (m.role IN ('owner', 'admin') OR m.user_id = b.created_by)
    AND m.user_id IS DISTINCT FROM auth.uid()
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
$$;

CREATE FUNCTION procure.blanket_json(b procure.blanket_orders)
RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'id', b.id, 'number', procure.ref('BPO', b.number), 'title', b.title, 'vendor_id', b.vendor_id,
    'vendor_name', (SELECT v.name FROM accounting.vendors v WHERE v.id = b.vendor_id),
    'start_date', b.start_date, 'end_date', b.end_date, 'days_left', b.end_date - current_date,
    'currency', b.currency, 'payment_terms', b.payment_terms, 'status', procure.blanket_status(b), 'notes', b.notes,
    'created_by', b.created_by, 'activated_by', b.activated_by, 'activated_at', b.activated_at, 'created_at', b.created_at,
    'lines', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
          'id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'sku', i.sku, 'description', l.description,
          'account_id', l.account_id, 'tax_rate_id', l.tax_rate_id, 'unit', l.unit, 'agreed_price', l.agreed_price,
          'total_qty', l.total_qty, 'value_cap', l.value_cap, 'min_qty', l.min_qty,
          'called_qty', u.called_qty, 'called_value', u.called_value, 'received', u.received,
          'remaining_qty', CASE WHEN l.total_qty IS NOT NULL THEN greatest(l.total_qty - u.called_qty, 0) END,
          'remaining_value', CASE WHEN l.value_cap IS NOT NULL THEN greatest(l.value_cap - u.called_value, 0) END,
          'used_pct', procure.blanket_used_pct(l.total_qty, l.value_cap, u.called_qty, u.called_value))
        ORDER BY l.line_no)
      FROM procure.blanket_lines l
      JOIN procure.blanket_usage(b.id) u ON u.line_id = l.id
      LEFT JOIN inventory.items i ON i.id = l.item_id), '[]'::jsonb),
    'calloffs', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
          'id', c.id, 'po_id', p.id, 'po_number', p.po_number, 'po_status', p.status, 'order_date', p.order_date,
          'expected_date', p.expected_date, 'amount', p.amount, 'created_at', c.created_at,
          'request', (SELECT procure.ref('PR', r.number) FROM procure.requests r WHERE r.id = c.request_id),
          'lines', (SELECT jsonb_agg(jsonb_build_object('line_id', cl.line_id, 'quantity', cl.quantity, 'amount', cl.amount) ORDER BY cl.po_line)
                    FROM procure.blanket_calloff_lines cl WHERE cl.calloff_id = c.id))
        ORDER BY c.created_at DESC)
      FROM procure.blanket_calloffs c JOIN accounting.purchase_orders p ON p.id = c.po_id
      WHERE c.order_id = b.id), '[]'::jsonb)
  )
$$;

-- ============================================================ list (everything the page needs, plus a people list)
CREATE FUNCTION procure.blanket_order_list(p_tenant UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r TEXT := procure.require_read(p_tenant);
BEGIN
  RETURN jsonb_build_object(
    'can_manage', r IN ('owner', 'admin'),
    'can_edit', r IS DISTINCT FROM 'viewer',
    'me', auth.uid(),
    'base_currency', accounting.base_currency(p_tenant),
    'orders', coalesce((SELECT jsonb_agg(procure.blanket_json(b) ORDER BY b.number DESC)
                        FROM procure.blanket_orders b WHERE b.tenant_id = p_tenant), '[]'::jsonb),
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.user_id, 'name', procure.user_name(m.user_id)) ORDER BY procure.user_name(m.user_id))
                        FROM public.tenant_members m WHERE m.tenant_id = p_tenant), '[]'::jsonb),
    'vendors', coalesce((SELECT jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name, 'is_active', v.is_active) ORDER BY v.name)
                         FROM accounting.vendors v WHERE v.tenant_id = p_tenant), '[]'::jsonb),
    'items', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'sku', i.sku, 'unit', i.unit, 'price', i.avg_cost) ORDER BY i.name)
                       FROM inventory.items i WHERE i.tenant_id = p_tenant), '[]'::jsonb),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'code', a.code, 'name', a.name) ORDER BY a.code)
                          FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND procure.buy_account_ok(p_tenant, a.id) AND a.code <> '1400'), '[]'::jsonb),
    'tax_rates', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'rate', t.rate, 'is_active', t.is_active) ORDER BY t.name)
                           FROM accounting.tax_rates t WHERE t.tenant_id = p_tenant), '[]'::jsonb),
    'suggestions', procure.blanket_suggestions(p_tenant)
  );
END;
$$;

-- Agreements in force that cover these items (for the purchase request screen to suggest a call-off)
CREATE FUNCTION procure.blanket_for_items(p_tenant UUID, p_items UUID[])
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM procure.require_read(p_tenant);
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object('order_id', b.id, 'number', procure.ref('BPO', b.number), 'vendor_id', b.vendor_id,
        'vendor_name', v.name, 'end_date', b.end_date, 'item_id', l.item_id, 'line_id', l.id, 'agreed_price', l.agreed_price,
        'remaining_qty', CASE WHEN l.total_qty IS NOT NULL THEN greatest(l.total_qty - u.called_qty, 0) END,
        'remaining_value', CASE WHEN l.value_cap IS NOT NULL THEN greatest(l.value_cap - u.called_value, 0) END)
      ORDER BY b.end_date)
    FROM procure.blanket_orders b
    JOIN accounting.vendors v ON v.id = b.vendor_id
    JOIN procure.blanket_lines l ON l.order_id = b.id
    JOIN procure.blanket_usage(b.id) u ON u.line_id = l.id
    WHERE b.tenant_id = p_tenant AND b.status = 'active' AND current_date BETWEEN b.start_date AND b.end_date
      AND l.item_id = ANY (p_items)), '[]'::jsonb);
END;
$$;

-- Approved purchase requests not yet ordered whose stock lines are all on one agreement in force
CREATE FUNCTION procure.blanket_suggestions(p_tenant UUID)
RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('request_id', s.request_id, 'request', procure.ref('PR', s.req_number), 'title', s.title,
      'needed_by', s.needed_by, 'order_id', s.order_id, 'order', procure.ref('BPO', s.bpo_number), 'vendor_name', s.vendor_name,
      'lines', s.lines) ORDER BY s.req_number), '[]'::jsonb)
  FROM (
    SELECT DISTINCT ON (r.id) r.id AS request_id, r.number AS req_number, r.title, r.needed_by, b.id AS order_id, b.number AS bpo_number,
      v.name AS vendor_name,
      (SELECT jsonb_agg(jsonb_build_object('line_id', (SELECT bl.id FROM procure.blanket_lines bl WHERE bl.order_id = b.id AND bl.item_id = rl.item_id ORDER BY bl.line_no LIMIT 1),
          'quantity', rl.quantity) ORDER BY rl.line_no)
        FROM procure.request_lines rl WHERE rl.request_id = r.id) AS lines
    FROM procure.requests r
    JOIN procure.blanket_orders b ON b.tenant_id = r.tenant_id AND b.status = 'active' AND current_date BETWEEN b.start_date AND b.end_date
    JOIN accounting.vendors v ON v.id = b.vendor_id
    WHERE r.tenant_id = p_tenant AND r.status = 'approved' AND r.po_id IS NULL
      AND NOT EXISTS (SELECT 1 FROM procure.rfqs q WHERE q.request_id = r.id AND q.status = 'open')
      AND NOT EXISTS (SELECT 1 FROM procure.request_lines rl WHERE rl.request_id = r.id
        AND (rl.item_id IS NULL OR NOT EXISTS (SELECT 1 FROM procure.blanket_lines bl WHERE bl.order_id = b.id AND bl.item_id = rl.item_id)))
    ORDER BY r.id, b.end_date
  ) s
$$;

-- ============================================================ save (draft: everything; in force: dates, terms and notes)
CREATE FUNCTION procure.save_blanket_order(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  b procure.blanket_orders;
  v_saved UUID := p_id;
  v_home TEXT := accounting.base_currency(p_tenant);
  v_vendor UUID;
  v_start DATE;
  v_end DATE;
  v_currency TEXT;
  v_lines JSONB := p_data->'lines';
  v_bad TEXT;
  v_next INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_id IS NOT NULL THEN
    SELECT * INTO b FROM procure.blanket_orders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    IF b.status = 'closed' THEN RAISE EXCEPTION 'This agreement is closed'; END IF;
  END IF;

  BEGIN
    v_start := nullif(p_data->>'start_date', '')::date;
    v_end := nullif(p_data->>'end_date', '')::date;
  EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter valid dates';
  END;
  IF v_start IS NULL OR v_end IS NULL THEN RAISE EXCEPTION 'Enter a start and end date'; END IF;
  IF v_end < v_start THEN RAISE EXCEPTION 'The end date can''t be before the start date'; END IF;
  IF length(coalesce(p_data->>'title', '')) > 120 THEN RAISE EXCEPTION 'Keep the title under 120 characters'; END IF;
  IF length(coalesce(p_data->>'payment_terms', '')) > 120 THEN RAISE EXCEPTION 'Keep the payment terms under 120 characters'; END IF;
  IF length(coalesce(p_data->>'notes', '')) > 2000 THEN RAISE EXCEPTION 'Keep the notes under 2,000 characters'; END IF;

  -- In force or expired: a manager can move the dates and change the terms. Prices and caps stay as agreed.
  IF p_id IS NOT NULL AND b.status IN ('active', 'expired') THEN
    PERFORM accounting.require_manager(p_tenant);
    IF v_start > (SELECT min(p.order_date) FROM procure.blanket_calloffs c JOIN accounting.purchase_orders p ON p.id = c.po_id WHERE c.order_id = b.id) THEN
      RAISE EXCEPTION 'There are call-offs before that start date';
    END IF;
    UPDATE procure.blanket_orders SET start_date = v_start, end_date = v_end,
      title = btrim(coalesce(p_data->>'title', '')), payment_terms = btrim(coalesce(p_data->>'payment_terms', '')),
      notes = btrim(coalesce(p_data->>'notes', '')),
      status = CASE WHEN v_end >= current_date THEN 'active' ELSE 'expired' END, updated_at = now()
      WHERE id = b.id;
    RETURN b.id;
  END IF;

  -- New or draft: the whole agreement
  v_vendor := CASE WHEN procure.is_uuid(p_data->>'vendor_id') THEN (p_data->>'vendor_id')::uuid END;
  IF NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = v_vendor AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a supplier'; END IF;
  v_currency := upper(coalesce(nullif(btrim(p_data->>'currency'), ''), v_home));
  IF v_currency !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Enter a three-letter currency code'; END IF;
  IF jsonb_typeof(v_lines) IS DISTINCT FROM 'array' OR jsonb_array_length(v_lines) = 0 THEN RAISE EXCEPTION 'Add at least one line'; END IF;
  IF jsonb_array_length(v_lines) > 200 THEN RAISE EXCEPTION 'Keep it to 200 lines'; END IF;

  -- Check every line before saving anything
  SELECT CASE
      WHEN coalesce(l->>'item_id', '') <> '' AND NOT EXISTS (SELECT 1 FROM inventory.items i WHERE procure.is_uuid(l->>'item_id') AND i.id = (l->>'item_id')::uuid AND i.tenant_id = p_tenant)
        THEN 'Line ' || n || ': item not found'
      WHEN coalesce(l->>'item_id', '') = '' AND coalesce(btrim(l->>'description'), '') = '' THEN 'Line ' || n || ': choose an item or describe it'
      WHEN coalesce(l->>'item_id', '') = '' AND NOT (procure.is_uuid(l->>'account_id') AND procure.buy_account_ok(p_tenant, (l->>'account_id')::uuid)
        AND (SELECT a.code FROM accounting.accounts a WHERE a.id = (l->>'account_id')::uuid) <> '1400')
        THEN 'Line ' || n || ': choose an expense or asset account'
      WHEN coalesce(l->>'tax_rate_id', '') <> '' AND NOT EXISTS (SELECT 1 FROM accounting.tax_rates t WHERE procure.is_uuid(l->>'tax_rate_id') AND t.id = (l->>'tax_rate_id')::uuid AND t.tenant_id = p_tenant)
        THEN 'Line ' || n || ': tax rate not found'
      WHEN coalesce(l->>'agreed_price', '') !~ '^\d{1,10}(\.\d{1,4})?$' THEN 'Line ' || n || ': enter the agreed price'
      WHEN coalesce(nullif(l->>'total_qty', ''), '0') !~ '^\d{1,10}(\.\d{1,2})?$' OR coalesce(nullif(l->>'value_cap', ''), '0') !~ '^\d{1,12}(\.\d{1,2})?$'
        OR coalesce(nullif(l->>'min_qty', ''), '0') !~ '^\d{1,10}(\.\d{1,2})?$' THEN 'Line ' || n || ': quantities and caps are numbers'
      WHEN coalesce(nullif(l->>'total_qty', ''), '0')::numeric = 0 AND coalesce(nullif(l->>'value_cap', ''), '0')::numeric = 0
        THEN 'Line ' || n || ': set a total quantity, a value cap or both'
      WHEN coalesce(l->>'item_id', '') <> '' AND (coalesce(nullif(l->>'total_qty', ''), '0')::numeric % 1 <> 0 OR coalesce(nullif(l->>'min_qty', ''), '0')::numeric % 1 <> 0)
        THEN 'Line ' || n || ': stock items need whole quantities'
      WHEN coalesce(nullif(l->>'total_qty', ''), '0')::numeric > 0 AND coalesce(nullif(l->>'min_qty', ''), '0')::numeric > coalesce(nullif(l->>'total_qty', ''), '0')::numeric
        THEN 'Line ' || n || ': the minimum call-off is more than the total'
      WHEN length(coalesce(l->>'unit', '')) > 20 THEN 'Line ' || n || ': keep the unit short'
      WHEN length(coalesce(l->>'description', '')) > 200 THEN 'Line ' || n || ': keep the description under 200 characters'
    END
    INTO v_bad
    FROM jsonb_array_elements(v_lines) WITH ORDINALITY x(l, n)
    WHERE CASE
      WHEN coalesce(l->>'item_id', '') <> '' AND NOT EXISTS (SELECT 1 FROM inventory.items i WHERE procure.is_uuid(l->>'item_id') AND i.id = (l->>'item_id')::uuid AND i.tenant_id = p_tenant) THEN true
      WHEN coalesce(l->>'item_id', '') = '' AND coalesce(btrim(l->>'description'), '') = '' THEN true
      WHEN coalesce(l->>'item_id', '') = '' AND NOT (procure.is_uuid(l->>'account_id') AND procure.buy_account_ok(p_tenant, (l->>'account_id')::uuid)
        AND (SELECT a.code FROM accounting.accounts a WHERE a.id = (l->>'account_id')::uuid) <> '1400') THEN true
      WHEN coalesce(l->>'tax_rate_id', '') <> '' AND NOT EXISTS (SELECT 1 FROM accounting.tax_rates t WHERE procure.is_uuid(l->>'tax_rate_id') AND t.id = (l->>'tax_rate_id')::uuid AND t.tenant_id = p_tenant) THEN true
      WHEN coalesce(l->>'agreed_price', '') !~ '^\d{1,10}(\.\d{1,4})?$' THEN true
      WHEN coalesce(nullif(l->>'total_qty', ''), '0') !~ '^\d{1,10}(\.\d{1,2})?$' OR coalesce(nullif(l->>'value_cap', ''), '0') !~ '^\d{1,12}(\.\d{1,2})?$'
        OR coalesce(nullif(l->>'min_qty', ''), '0') !~ '^\d{1,10}(\.\d{1,2})?$' THEN true
      WHEN coalesce(nullif(l->>'total_qty', ''), '0')::numeric = 0 AND coalesce(nullif(l->>'value_cap', ''), '0')::numeric = 0 THEN true
      WHEN coalesce(l->>'item_id', '') <> '' AND (coalesce(nullif(l->>'total_qty', ''), '0')::numeric % 1 <> 0 OR coalesce(nullif(l->>'min_qty', ''), '0')::numeric % 1 <> 0) THEN true
      WHEN coalesce(nullif(l->>'total_qty', ''), '0')::numeric > 0 AND coalesce(nullif(l->>'min_qty', ''), '0')::numeric > coalesce(nullif(l->>'total_qty', ''), '0')::numeric THEN true
      WHEN length(coalesce(l->>'unit', '')) > 20 OR length(coalesce(l->>'description', '')) > 200 THEN true
      ELSE false END
    ORDER BY n LIMIT 1;
  IF v_bad IS NOT NULL THEN RAISE EXCEPTION '%', v_bad; END IF;

  IF v_saved IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 8470));
    SELECT coalesce(max(number), 0) + 1 INTO v_next FROM procure.blanket_orders WHERE tenant_id = p_tenant;
    INSERT INTO procure.blanket_orders (tenant_id, number, vendor_id, title, start_date, end_date, currency, payment_terms, notes, created_by)
      VALUES (p_tenant, v_next, v_vendor, btrim(coalesce(p_data->>'title', '')), v_start, v_end, v_currency,
        btrim(coalesce(p_data->>'payment_terms', '')), btrim(coalesce(p_data->>'notes', '')), auth.uid())
      RETURNING id INTO v_saved;
  ELSE
    UPDATE procure.blanket_orders SET vendor_id = v_vendor, title = btrim(coalesce(p_data->>'title', '')), start_date = v_start, end_date = v_end,
      currency = v_currency, payment_terms = btrim(coalesce(p_data->>'payment_terms', '')), notes = btrim(coalesce(p_data->>'notes', '')), updated_at = now()
      WHERE id = v_saved;
    DELETE FROM procure.blanket_lines WHERE order_id = v_saved;
  END IF;

  INSERT INTO procure.blanket_lines (tenant_id, order_id, line_no, item_id, description, account_id, tax_rate_id, unit, agreed_price, total_qty, value_cap, min_qty)
    SELECT p_tenant, v_saved, n::int, i.id,
      coalesce(nullif(btrim(l->>'description'), ''), i.name),
      CASE WHEN i.id IS NULL THEN (l->>'account_id')::uuid END,
      CASE WHEN procure.is_uuid(l->>'tax_rate_id') THEN (l->>'tax_rate_id')::uuid END,
      coalesce(nullif(btrim(l->>'unit'), ''), i.unit, ''),
      (l->>'agreed_price')::numeric,
      nullif(coalesce(nullif(l->>'total_qty', ''), '0')::numeric, 0),
      nullif(coalesce(nullif(l->>'value_cap', ''), '0')::numeric, 0),
      nullif(coalesce(nullif(l->>'min_qty', ''), '0')::numeric, 0)
    FROM jsonb_array_elements(v_lines) WITH ORDINALITY x(l, n)
    LEFT JOIN inventory.items i ON procure.is_uuid(l->>'item_id') AND i.id = (l->>'item_id')::uuid;
  RETURN v_saved;
END;
$$;

-- ============================================================ activate or close (managers)
CREATE FUNCTION procure.set_blanket_status(p_tenant UUID, p_id UUID, p_status TEXT)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE b procure.blanket_orders;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO b FROM procure.blanket_orders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_status = 'active' THEN
    IF b.status <> 'draft' THEN RAISE EXCEPTION 'Only a draft agreement can be activated'; END IF;
    IF b.end_date < current_date THEN RAISE EXCEPTION 'The end date has passed. Move it first.'; END IF;
    IF NOT EXISTS (SELECT 1 FROM procure.blanket_lines WHERE order_id = b.id) THEN RAISE EXCEPTION 'Add at least one line'; END IF;
    -- Call-offs are approved on the agreement, so the person who wrote it can't approve it if someone else can
    IF b.created_by = auth.uid() AND EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant
        AND role IN ('owner', 'admin') AND user_id <> auth.uid()) THEN
      RAISE EXCEPTION 'Someone else must activate an agreement you wrote';
    END IF;
    UPDATE procure.blanket_orders SET status = 'active', activated_by = auth.uid(), activated_at = now(), updated_at = now() WHERE id = b.id;
  ELSIF p_status = 'closed' THEN
    IF b.status NOT IN ('active', 'expired') THEN RAISE EXCEPTION 'Only an agreement in force or expired can be closed'; END IF;
    UPDATE procure.blanket_orders SET status = 'closed', closed_at = now(), updated_at = now() WHERE id = b.id;
  ELSE
    RAISE EXCEPTION 'Choose active or closed';
  END IF;
  SELECT * INTO b FROM procure.blanket_orders WHERE id = p_id;
  RETURN procure.blanket_json(b);
END;
$$;

-- ============================================================ call-off: a normal purchase order at the agreed prices
-- p_data: { lines: [{ line_id, quantity }], expected_date, exchange_rate, request_id, notes }
CREATE FUNCTION procure.create_calloff(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  b procure.blanket_orders;
  r procure.requests;
  v_ref TEXT;
  v_lines JSONB;
  v_bad TEXT;
  v_po UUID;
  v_calloff UUID;
  v_expected DATE;
  v_rate NUMERIC;
  v_warn JSONB;
  w RECORD;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO b FROM procure.blanket_orders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  v_ref := procure.ref('BPO', b.number);
  IF b.status = 'draft' THEN RAISE EXCEPTION '% isn''t active yet. A manager activates it first.', v_ref; END IF;
  IF b.status = 'closed' THEN RAISE EXCEPTION '% is closed', v_ref; END IF;
  IF b.status = 'expired' OR current_date > b.end_date THEN RAISE EXCEPTION '% ended on %. Call-offs are no longer allowed.', v_ref, to_char(b.end_date, 'DD Mon YYYY'); END IF;
  IF current_date < b.start_date THEN RAISE EXCEPTION '% starts on %', v_ref, to_char(b.start_date, 'DD Mon YYYY'); END IF;

  BEGIN
    v_expected := nullif(p_data->>'expected_date', '')::date;
    v_rate := nullif(p_data->>'exchange_rate', '')::numeric;
  EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter a valid date and exchange rate';
  END;
  IF v_expected < current_date THEN RAISE EXCEPTION 'The expected date can''t be in the past'; END IF;
  IF length(coalesce(p_data->>'notes', '')) > 500 THEN RAISE EXCEPTION 'Keep the notes under 500 characters'; END IF;

  IF procure.is_uuid(p_data->>'request_id') THEN
    SELECT * INTO r FROM procure.requests WHERE id = (p_data->>'request_id')::uuid AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Request not found'; END IF;
    IF r.status <> 'approved' OR r.po_id IS NOT NULL THEN RAISE EXCEPTION 'Only approved requests not yet ordered can be called off'; END IF;
    IF EXISTS (SELECT 1 FROM procure.rfqs WHERE request_id = r.id AND status = 'open') THEN
      RAISE EXCEPTION 'This request has quotes open. Award one of them, or cancel the request for quotes first.';
    END IF;
  END IF;

  IF jsonb_typeof(p_data->'lines') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Choose what to call off'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_data->'lines') x
      WHERE coalesce(nullif(x->>'quantity', ''), '0') !~ '^\d{1,10}(\.\d{1,2})?$'
        OR NOT EXISTS (SELECT 1 FROM procure.blanket_lines l WHERE procure.is_uuid(x->>'line_id') AND l.id = (x->>'line_id')::uuid AND l.order_id = b.id)) THEN
    RAISE EXCEPTION 'Each line is on % and has a quantity of zero or more', v_ref;
  END IF;
  -- Merge repeated lines and drop zeros
  SELECT coalesce(jsonb_agg(jsonb_build_object('line_id', k.line_id, 'quantity', k.q) ORDER BY k.line_no), '[]'::jsonb) INTO v_lines
    FROM (
      SELECT l.id AS line_id, l.line_no, sum(coalesce(nullif(x->>'quantity', ''), '0')::numeric) AS q
      FROM jsonb_array_elements(p_data->'lines') x
      JOIN procure.blanket_lines l ON procure.is_uuid(x->>'line_id') AND l.id = (x->>'line_id')::uuid AND l.order_id = b.id
      GROUP BY l.id, l.line_no
      HAVING sum(coalesce(nullif(x->>'quantity', ''), '0')::numeric) > 0
    ) k;
  IF jsonb_array_length(v_lines) = 0 THEN RAISE EXCEPTION 'Enter a quantity on at least one line'; END IF;

  -- The rules, line by line, against what is already called off
  SELECT CASE
      WHEN l.item_id IS NOT NULL AND q % 1 <> 0 THEN l.description || ': stock items need whole quantities'
      WHEN l.min_qty IS NOT NULL AND q < l.min_qty THEN l.description || ': the minimum call-off is ' || procure.num(l.min_qty)
      WHEN l.total_qty IS NOT NULL AND u.called_qty + q > l.total_qty THEN
        l.description || ': only ' || procure.num(greatest(l.total_qty - u.called_qty, 0)) || ' left of ' || procure.num(l.total_qty) || ' on ' || v_ref
      WHEN l.value_cap IS NOT NULL AND u.called_value + round(q * l.agreed_price, 2) > l.value_cap THEN
        l.description || ': that is ' || to_char(round(q * l.agreed_price, 2), 'FM999,999,999,990.00') || ' ' || b.currency || ', but only '
          || to_char(greatest(l.value_cap - u.called_value, 0), 'FM999,999,999,990.00') || ' ' || b.currency || ' is left on ' || v_ref
    END INTO v_bad
    FROM (SELECT (x->>'line_id')::uuid AS line_id, (x->>'quantity')::numeric AS q FROM jsonb_array_elements(v_lines) x) c
    JOIN procure.blanket_lines l ON l.id = c.line_id
    JOIN procure.blanket_usage(b.id) u ON u.line_id = l.id
    WHERE (l.item_id IS NOT NULL AND q % 1 <> 0) OR (l.min_qty IS NOT NULL AND q < l.min_qty)
      OR (l.total_qty IS NOT NULL AND u.called_qty + q > l.total_qty)
      OR (l.value_cap IS NOT NULL AND u.called_value + round(q * l.agreed_price, 2) > l.value_cap)
    ORDER BY l.line_no LIMIT 1;
  IF v_bad IS NOT NULL THEN RAISE EXCEPTION '%', v_bad; END IF;

  -- Lines passing 80% with this call-off
  SELECT coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'description', l.description,
      'used_pct', procure.blanket_used_pct(l.total_qty, l.value_cap, u.called_qty + q, u.called_value + round(q * l.agreed_price, 2))) ORDER BY l.line_no), '[]'::jsonb)
    INTO v_warn
    FROM (SELECT (x->>'line_id')::uuid AS line_id, (x->>'quantity')::numeric AS q FROM jsonb_array_elements(v_lines) x) c
    JOIN procure.blanket_lines l ON l.id = c.line_id
    JOIN procure.blanket_usage(b.id) u ON u.line_id = l.id
    WHERE procure.blanket_used_pct(l.total_qty, l.value_cap, u.called_qty + q, u.called_value + round(q * l.agreed_price, 2)) >= 80;

  -- Through the normal purchase order function, so numbering, checks, budget control and events all apply
  v_po := accounting.save_purchase_order(p_tenant, NULL, b.vendor_id, current_date, coalesce(v_expected, r.needed_by), b.currency, v_rate,
    (SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
        'description', l.description, 'account_id', l.account_id, 'item_id', l.item_id, 'tax_rate_id', l.tax_rate_id,
        'quantity', CASE WHEN l.item_id IS NOT NULL THEN to_jsonb(c.q::bigint) ELSE to_jsonb(c.q) END,
        'unit_price', l.agreed_price, 'cost_center_id', r.cost_center_id)) ORDER BY c.n)
      FROM (SELECT (x->>'line_id')::uuid AS line_id, (x->>'quantity')::numeric AS q, n FROM jsonb_array_elements(v_lines) WITH ORDINALITY y(x, n)) c
      JOIN procure.blanket_lines l ON l.id = c.line_id),
    'Call-off on ' || v_ref || CASE WHEN r.id IS NOT NULL THEN ' for ' || procure.ref('PR', r.number) ELSE '' END
      || CASE WHEN coalesce(btrim(p_data->>'notes'), '') <> '' THEN ': ' || btrim(p_data->>'notes') ELSE '' END);

  -- Approved on the agreement, which a manager approved when activating it
  UPDATE accounting.purchase_orders SET status = 'approved', decided_by = coalesce(b.activated_by, auth.uid()), decided_at = now(),
      decision_note = 'Approved on ' || v_ref
    WHERE id = v_po AND status IN ('draft', 'pending');

  INSERT INTO procure.blanket_calloffs (tenant_id, order_id, po_id, request_id, created_by)
    VALUES (p_tenant, b.id, v_po, r.id, auth.uid()) RETURNING id INTO v_calloff;
  INSERT INTO procure.blanket_calloff_lines (tenant_id, calloff_id, line_id, po_line, quantity, unit_price, amount)
    SELECT p_tenant, v_calloff, l.id, c.n::int, c.q, l.agreed_price, round(c.q * l.agreed_price, 2)
    FROM (SELECT (x->>'line_id')::uuid AS line_id, (x->>'quantity')::numeric AS q, n FROM jsonb_array_elements(v_lines) WITH ORDINALITY y(x, n)) c
    JOIN procure.blanket_lines l ON l.id = c.line_id;

  IF r.id IS NOT NULL THEN
    UPDATE procure.requests SET status = 'ordered', po_id = v_po, updated_at = now() WHERE id = r.id;
  END IF;

  FOR w IN SELECT * FROM jsonb_to_recordset(v_warn) AS t(line_id UUID, description TEXT, used_pct NUMERIC) LOOP
    PERFORM procure.blanket_notify(b, v_ref || ' is ' || CASE WHEN w.used_pct >= 100 THEN 'used up' ELSE w.used_pct || '% used' END,
      w.description || ' on the agreement with ' || (SELECT v.name FROM accounting.vendors v WHERE v.id = b.vendor_id),
      'bpo-80:' || w.line_id || CASE WHEN w.used_pct >= 100 THEN ':100' ELSE '' END);
  END LOOP;

  RETURN jsonb_build_object('po_id', v_po, 'po_number', (SELECT po_number FROM accounting.purchase_orders WHERE id = v_po),
    'status', (SELECT status FROM accounting.purchase_orders WHERE id = v_po), 'warnings', v_warn);
END;
$$;

-- ============================================================ delete (no call-offs yet)
CREATE FUNCTION procure.delete_blanket_order(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE b procure.blanket_orders;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO b FROM procure.blanket_orders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT (procure.blanket_is_manager(p_tenant) OR (b.status = 'draft' AND b.created_by = auth.uid())) THEN
    RAISE EXCEPTION 'Only a manager, or whoever wrote the draft, can delete it';
  END IF;
  IF EXISTS (SELECT 1 FROM procure.blanket_calloffs WHERE order_id = b.id) THEN
    RAISE EXCEPTION 'It has call-offs, so close it instead';
  END IF;
  DELETE FROM procure.blanket_orders WHERE id = b.id;
END;
$$;

-- ============================================================ daily: expire ended agreements, warn 30 days ahead
CREATE FUNCTION procure.blanket_alerts()
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE b procure.blanket_orders;
BEGIN
  FOR b IN UPDATE procure.blanket_orders SET status = 'expired', updated_at = now()
      WHERE status = 'active' AND end_date < current_date RETURNING * LOOP
    PERFORM procure.blanket_notify(b, procure.ref('BPO', b.number) || ' has expired',
      'The agreement with ' || (SELECT v.name FROM accounting.vendors v WHERE v.id = b.vendor_id) || ' ended on ' || to_char(b.end_date, 'DD Mon YYYY')
        || '. Renew it or raise normal purchase orders.', 'bpo-expired:' || b.id || ':' || b.end_date);
  END LOOP;
  FOR b IN SELECT * FROM procure.blanket_orders WHERE status = 'active' AND end_date BETWEEN current_date AND current_date + 30 LOOP
    PERFORM procure.blanket_notify(b, procure.ref('BPO', b.number) || ' ends in ' || (b.end_date - current_date) || ' days',
      'The agreement with ' || (SELECT v.name FROM accounting.vendors v WHERE v.id = b.vendor_id) || ' ends on ' || to_char(b.end_date, 'DD Mon YYYY')
        || '. Agree a renewal in time.', 'bpo-expiry:' || b.id || ':' || b.end_date);
  END LOOP;
END;
$$;

-- ============================================================ grants
REVOKE ALL ON FUNCTION procure.blanket_is_manager(UUID), procure.blanket_usage(UUID), procure.blanket_used_pct(NUMERIC, NUMERIC, NUMERIC, NUMERIC),
  procure.blanket_status(procure.blanket_orders), procure.blanket_notify(procure.blanket_orders, TEXT, TEXT, TEXT), procure.blanket_json(procure.blanket_orders),
  procure.blanket_order_list(UUID), procure.blanket_for_items(UUID, UUID[]), procure.blanket_suggestions(UUID),
  procure.save_blanket_order(UUID, UUID, JSONB), procure.set_blanket_status(UUID, UUID, TEXT), procure.create_calloff(UUID, UUID, JSONB),
  procure.delete_blanket_order(UUID, UUID), procure.blanket_alerts()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION procure.blanket_order_list(UUID), procure.blanket_for_items(UUID, UUID[]),
  procure.save_blanket_order(UUID, UUID, JSONB), procure.set_blanket_status(UUID, UUID, TEXT), procure.create_calloff(UUID, UUID, JSONB),
  procure.delete_blanket_order(UUID, UUID)
  TO authenticated;

SELECT cron.schedule('blanket-order-alerts', '55 6 * * *', 'SELECT procure.blanket_alerts()');
SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
NOTIFY pgrst, 'reload schema';
