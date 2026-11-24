-- 816: Equipment issued to staff in HR (/saas/hr/equipment). Items are laptops, phones, tablets, keys or access cards,
-- vehicles, tools, PPE, uniforms and anything else the company hands out. Each item has an asset tag, serial number,
-- value, condition and a status (in store, issued, in repair, lost, retired). An item can optionally point at the
-- fixed asset in accounting (accounting.fixed_assets) and at the serial-numbered unit in inventory (inventory.serials),
-- so nothing is typed twice and the asset registers stay the source of truth for cost and depreciation.
-- Two ways of tracking: one unit (a laptop, issued to one person at a time and returned), or by quantity (PPE,
-- consumables and similar, kept as a stock count and issued with no return expected).
-- Issues record the item, the employee, issued on, due back (optional), condition out, quantity and the employee's
-- acknowledgement (they confirm it themselves). Returns record returned on, condition back (or lost) and notes.
-- Nothing is overwritten, so the full history stays.
-- Who: owners, admins and anyone Access lets manage HR manage everything. Members see only what is issued to them and
-- acknowledge it. hr.equipment_outstanding gives offboarding the count of items a leaver still has to return.

CREATE TABLE IF NOT EXISTS hr.equipment_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (btrim(name) <> ''),
  kind text NOT NULL DEFAULT 'other' CHECK (kind IN ('laptop', 'phone', 'tablet', 'keys', 'vehicle', 'tool', 'ppe', 'uniform', 'other')),
  tracking text NOT NULL DEFAULT 'unit' CHECK (tracking IN ('unit', 'quantity')),
  asset_tag text,
  serial_number text,
  value numeric(14,2) CHECK (value IS NULL OR value >= 0),
  condition text NOT NULL DEFAULT 'good' CHECK (condition IN ('new', 'good', 'fair', 'poor', 'damaged')),
  status text NOT NULL DEFAULT 'in_store' CHECK (status IN ('in_store', 'issued', 'in_repair', 'lost', 'retired')),
  stock_qty int NOT NULL DEFAULT 0 CHECK (stock_qty >= 0),          -- quantity items only
  fixed_asset_id uuid REFERENCES accounting.fixed_assets(id) ON DELETE SET NULL,
  serial_id uuid REFERENCES inventory.serials(id) ON DELETE SET NULL,
  notes text,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS equipment_items_tag_idx ON hr.equipment_items (tenant_id, lower(asset_tag)) WHERE asset_tag IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS equipment_items_asset_idx ON hr.equipment_items (fixed_asset_id) WHERE fixed_asset_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS equipment_items_serial_idx ON hr.equipment_items (serial_id) WHERE serial_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS equipment_items_tenant_idx ON hr.equipment_items (tenant_id, status);

CREATE TABLE IF NOT EXISTS hr.equipment_issues (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id uuid NOT NULL REFERENCES hr.equipment_items(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  quantity int NOT NULL DEFAULT 1 CHECK (quantity BETWEEN 1 AND 100000),
  returnable boolean NOT NULL DEFAULT true,                          -- false for PPE and consumables issued by quantity
  issued_on date NOT NULL DEFAULT current_date,
  due_back date,
  condition_out text NOT NULL DEFAULT 'good' CHECK (condition_out IN ('new', 'good', 'fair', 'poor', 'damaged')),
  notes text,
  issued_by uuid DEFAULT auth.uid(),
  acknowledged_at timestamptz,
  acknowledged_by uuid,
  returned_on date,
  condition_back text CHECK (condition_back IN ('new', 'good', 'fair', 'poor', 'damaged', 'lost')),
  return_notes text,
  received_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (due_back IS NULL OR due_back >= issued_on),
  CHECK (returned_on IS NULL OR returned_on >= issued_on),
  CHECK (returnable OR (returned_on IS NULL AND due_back IS NULL)),
  CHECK ((returned_on IS NULL) = (condition_back IS NULL))
);
CREATE INDEX IF NOT EXISTS equipment_issues_item_idx ON hr.equipment_issues (item_id);
CREATE INDEX IF NOT EXISTS equipment_issues_employee_idx ON hr.equipment_issues (employee_id);
CREATE INDEX IF NOT EXISTS equipment_issues_tenant_idx ON hr.equipment_issues (tenant_id, returned_on);
-- A unit can only be out with one person at a time
CREATE UNIQUE INDEX IF NOT EXISTS equipment_issues_one_open_idx ON hr.equipment_issues (item_id) WHERE returnable AND returned_on IS NULL;

ALTER TABLE hr.equipment_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.equipment_issues ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.equipment_items, hr.equipment_issues FROM anon, authenticated;

-- 'manager' manages everything; 'member' sees and acknowledges only their own equipment
CREATE OR REPLACE FUNCTION hr.equipment_role(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  IF hr.is_manager(p_tenant) THEN RETURN 'manager'; END IF;
  IF access.base_role(p_tenant, auth.uid()) IS NOT NULL AND access.gate(p_tenant, 'hr.manage') = 'allow' THEN RETURN 'manager'; END IF;
  RETURN 'member';
END $$;

CREATE OR REPLACE FUNCTION hr.require_equipment_manager(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, true, hr.equipment_role(p_tenant) = 'manager', 'Only owners and admins can manage equipment');
END $$;

CREATE OR REPLACE FUNCTION hr.equipment_issue_json(i hr.equipment_issues, p_today date)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', i.id, 'item_id', i.item_id, 'item', it.name, 'kind', it.kind, 'tracking', it.tracking,
    'asset_tag', it.asset_tag, 'serial_number', it.serial_number,
    'employee_id', i.employee_id, 'employee', btrim(e.first_name || ' ' || coalesce(e.last_name, '')), 'job_title', e.job_title,
    'employee_left', e.end_date IS NOT NULL AND e.end_date < p_today, 'is_mine', e.user_id = auth.uid(),
    'quantity', i.quantity, 'returnable', i.returnable, 'issued_on', i.issued_on, 'due_back', i.due_back,
    'condition_out', i.condition_out, 'notes', i.notes, 'issued_by', hr.member_name(i.issued_by),
    'acknowledged_at', i.acknowledged_at, 'returned_on', i.returned_on, 'condition_back', i.condition_back,
    'return_notes', i.return_notes, 'received_by', CASE WHEN i.received_by IS NULL THEN NULL ELSE hr.member_name(i.received_by) END,
    'open', i.returnable AND i.returned_on IS NULL,
    'overdue', i.returnable AND i.returned_on IS NULL AND i.due_back IS NOT NULL AND i.due_back < p_today,
    'can_acknowledge', i.acknowledged_at IS NULL AND e.user_id = auth.uid() AND (i.returned_on IS NULL))
  FROM hr.equipment_items it, hr.employees e WHERE it.id = i.item_id AND e.id = i.employee_id;
$$;

-- The page: role, stats, items (managers), issues (managers: all, members: their own), employees and links
CREATE OR REPLACE FUNCTION hr.equipment_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.equipment_role(p_tenant); v_today date := current_date; v_mgr boolean;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot see equipment');
  v_mgr := v_role = 'manager';
  RETURN jsonb_build_object(
    'role', v_role, 'me', auth.uid(), 'today', v_today,
    'stats', CASE WHEN v_mgr THEN jsonb_build_object(
      'issued', (SELECT count(*) FROM hr.equipment_issues i WHERE i.tenant_id = p_tenant AND i.returnable AND i.returned_on IS NULL),
      'overdue', (SELECT count(*) FROM hr.equipment_issues i WHERE i.tenant_id = p_tenant AND i.returnable AND i.returned_on IS NULL AND i.due_back < v_today),
      'unacknowledged', (SELECT count(*) FROM hr.equipment_issues i WHERE i.tenant_id = p_tenant AND i.acknowledged_at IS NULL AND i.returned_on IS NULL),
      'lost_or_damaged', (SELECT count(*) FROM hr.equipment_items it WHERE it.tenant_id = p_tenant AND (it.status IN ('lost', 'in_repair') OR it.condition = 'damaged') AND it.status <> 'retired'),
      'items', (SELECT count(*) FROM hr.equipment_items it WHERE it.tenant_id = p_tenant AND it.status <> 'retired'),
      'in_store', (SELECT count(*) FROM hr.equipment_items it WHERE it.tenant_id = p_tenant AND it.status = 'in_store'),
      'value_out', (SELECT coalesce(sum(it.value * i.quantity), 0) FROM hr.equipment_issues i JOIN hr.equipment_items it ON it.id = i.item_id
        WHERE i.tenant_id = p_tenant AND i.returnable AND i.returned_on IS NULL))
    ELSE NULL END,
    'items', CASE WHEN v_mgr THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', it.id, 'name', it.name, 'kind', it.kind,
        'tracking', it.tracking, 'asset_tag', it.asset_tag, 'serial_number', it.serial_number, 'value', it.value,
        'condition', it.condition, 'status', it.status, 'stock_qty', it.stock_qty, 'notes', it.notes,
        'fixed_asset_id', it.fixed_asset_id, 'fixed_asset', fa.name, 'serial_id', it.serial_id, 'serial', sr.serial,
        'holder', (SELECT btrim(e.first_name || ' ' || coalesce(e.last_name, '')) FROM hr.equipment_issues i JOIN hr.employees e ON e.id = i.employee_id
          WHERE i.item_id = it.id AND i.returnable AND i.returned_on IS NULL LIMIT 1),
        'issues', (SELECT count(*) FROM hr.equipment_issues i WHERE i.item_id = it.id))
      ORDER BY it.status = 'retired', it.kind, lower(it.name), it.asset_tag NULLS LAST)
      FROM hr.equipment_items it
      LEFT JOIN accounting.fixed_assets fa ON fa.id = it.fixed_asset_id
      LEFT JOIN inventory.serials sr ON sr.id = it.serial_id
      WHERE it.tenant_id = p_tenant), '[]'::jsonb) ELSE '[]'::jsonb END,
    'issues', coalesce((SELECT jsonb_agg(hr.equipment_issue_json(i, v_today) ORDER BY i.returned_on DESC NULLS FIRST, i.issued_on DESC, i.created_at DESC)
      FROM (SELECT i.* FROM hr.equipment_issues i JOIN hr.employees e ON e.id = i.employee_id
        WHERE i.tenant_id = p_tenant AND (v_mgr OR e.user_id = auth.uid())
        ORDER BY i.returned_on DESC NULLS FIRST, i.issued_on DESC LIMIT 2000) i), '[]'::jsonb),
    'employees', CASE WHEN v_mgr THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id,
        'name', btrim(e.first_name || ' ' || coalesce(e.last_name, '')), 'job_title', e.job_title,
        'left', e.end_date IS NOT NULL AND e.end_date < v_today, 'user_id', e.user_id) ORDER BY e.first_name, e.last_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant), '[]'::jsonb) ELSE '[]'::jsonb END,
    'fixed_assets', CASE WHEN v_mgr THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', fa.id, 'name', fa.name, 'cost', fa.cost,
        'linked', EXISTS (SELECT 1 FROM hr.equipment_items x WHERE x.fixed_asset_id = fa.id)) ORDER BY fa.name)
      FROM accounting.fixed_assets fa WHERE fa.tenant_id = p_tenant AND fa.status = 'active'), '[]'::jsonb) ELSE '[]'::jsonb END,
    'serials', CASE WHEN v_mgr THEN coalesce((SELECT jsonb_agg(x.j) FROM (SELECT jsonb_build_object('id', sr.id, 'serial', sr.serial,
        'item', ii.name, 'status', sr.status, 'linked', EXISTS (SELECT 1 FROM hr.equipment_items x WHERE x.serial_id = sr.id)) AS j
      FROM inventory.serials sr JOIN inventory.items ii ON ii.id = sr.item_id
      WHERE sr.tenant_id = p_tenant AND sr.status IN ('in_stock', 'returned') ORDER BY ii.name, sr.serial LIMIT 1000) x), '[]'::jsonb) ELSE '[]'::jsonb END,
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.user_id, 'name', hr.member_name(m.user_id), 'role', m.role,
        'is_me', m.user_id = auth.uid()) ORDER BY hr.member_name(m.user_id))
      FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND (v_mgr OR m.user_id = auth.uid())), '[]'::jsonb)
  );
END $$;

-- Add or change an item
CREATE OR REPLACE FUNCTION hr.equipment_item_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; v_name text := btrim(left(coalesce(p_data->>'name', ''), 120));
  v_kind text := coalesce(nullif(p_data->>'kind', ''), 'other'); v_track text := coalesce(nullif(p_data->>'tracking', ''), 'unit');
  v_tag text := nullif(btrim(left(p_data->>'asset_tag', 60)), ''); v_serial text := nullif(btrim(left(p_data->>'serial_number', 80)), '');
  v_value numeric := nullif(p_data->>'value', '')::numeric; v_cond text := coalesce(nullif(p_data->>'condition', ''), 'good');
  v_status text := nullif(p_data->>'status', ''); v_qty int := coalesce(nullif(p_data->>'stock_qty', '')::int, 0);
  v_asset uuid := nullif(p_data->>'fixed_asset_id', '')::uuid; v_ser uuid := nullif(p_data->>'serial_id', '')::uuid;
  old hr.equipment_items; v_open int := 0;
BEGIN
  PERFORM hr.require_equipment_manager(p_tenant);
  IF v_name = '' THEN RAISE EXCEPTION 'Name the item, for example MacBook Air 13 or Hard hat'; END IF;
  IF v_kind NOT IN ('laptop', 'phone', 'tablet', 'keys', 'vehicle', 'tool', 'ppe', 'uniform', 'other') THEN RAISE EXCEPTION 'Choose a type for the item'; END IF;
  IF v_track NOT IN ('unit', 'quantity') THEN RAISE EXCEPTION 'Choose one unit or by quantity'; END IF;
  IF v_cond NOT IN ('new', 'good', 'fair', 'poor', 'damaged') THEN RAISE EXCEPTION 'Choose the condition'; END IF;
  IF v_value IS NOT NULL AND v_value < 0 THEN RAISE EXCEPTION 'The value cannot be negative'; END IF;
  IF v_qty < 0 THEN RAISE EXCEPTION 'The quantity in store cannot be negative'; END IF;
  IF v_track = 'quantity' THEN v_ser := NULL; v_asset := NULL; END IF;
  IF v_asset IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.fixed_assets WHERE id = v_asset AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'That fixed asset was not found';
  END IF;
  IF v_ser IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM inventory.serials WHERE id = v_ser AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'That serial number was not found'; END IF;
    IF v_serial IS NULL THEN v_serial := (SELECT serial FROM inventory.serials WHERE id = v_ser); END IF;
  END IF;
  IF v_asset IS NOT NULL AND EXISTS (SELECT 1 FROM hr.equipment_items WHERE fixed_asset_id = v_asset AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'That fixed asset is already linked to another item';
  END IF;
  IF v_ser IS NOT NULL AND EXISTS (SELECT 1 FROM hr.equipment_items WHERE serial_id = v_ser AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'That serial number is already linked to another item';
  END IF;
  IF v_tag IS NOT NULL AND EXISTS (SELECT 1 FROM hr.equipment_items WHERE tenant_id = p_tenant AND lower(asset_tag) = lower(v_tag) AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'Asset tag % is already used', v_tag;
  END IF;

  IF v_id IS NULL THEN
    v_status := coalesce(v_status, 'in_store');
    IF v_status NOT IN ('in_store', 'in_repair', 'lost', 'retired') THEN RAISE EXCEPTION 'Issue the item to someone to mark it issued'; END IF;
    INSERT INTO hr.equipment_items (tenant_id, name, kind, tracking, asset_tag, serial_number, value, condition, status, stock_qty,
        fixed_asset_id, serial_id, notes)
      VALUES (p_tenant, v_name, v_kind, v_track, v_tag, CASE WHEN v_track = 'unit' THEN v_serial END, v_value, v_cond, v_status,
        CASE WHEN v_track = 'quantity' THEN v_qty ELSE 0 END, v_asset, v_ser, nullif(btrim(left(p_data->>'notes', 2000)), ''))
      RETURNING id INTO v_id;
  ELSE
    SELECT * INTO old FROM hr.equipment_items WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'That item was not found'; END IF;
    SELECT count(*) INTO v_open FROM hr.equipment_issues WHERE item_id = v_id AND returnable AND returned_on IS NULL;
    IF v_track <> old.tracking AND EXISTS (SELECT 1 FROM hr.equipment_issues WHERE item_id = v_id) THEN
      RAISE EXCEPTION 'This item has been issued before, so it cannot switch between one unit and by quantity';
    END IF;
    v_status := coalesce(v_status, old.status);
    IF v_open > 0 AND v_status <> 'issued' THEN RAISE EXCEPTION 'This item is out with someone. Record the return first'; END IF;
    IF v_open = 0 AND v_status = 'issued' THEN RAISE EXCEPTION 'Issue the item to someone to mark it issued'; END IF;
    UPDATE hr.equipment_items SET name = v_name, kind = v_kind, tracking = v_track, asset_tag = v_tag,
      serial_number = CASE WHEN v_track = 'unit' THEN v_serial END, value = v_value, condition = v_cond, status = v_status,
      stock_qty = CASE WHEN v_track = 'quantity' THEN v_qty ELSE 0 END, fixed_asset_id = v_asset, serial_id = v_ser,
      notes = nullif(btrim(left(p_data->>'notes', 2000)), ''), updated_at = now()
      WHERE id = v_id;
  END IF;
  RETURN v_id;
END $$;

-- Delete an item that has never been issued. Items with history are retired instead, so the history stays.
CREATE OR REPLACE FUNCTION hr.equipment_item_delete(p_tenant uuid, p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n int;
BEGIN
  PERFORM hr.require_equipment_manager(p_tenant);
  PERFORM 1 FROM hr.equipment_items WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That item was not found'; END IF;
  SELECT count(*) INTO n FROM hr.equipment_issues WHERE item_id = p_id;
  IF n > 0 THEN
    RAISE EXCEPTION 'This item has % issue %. Retire it instead so the history is kept', n, CASE WHEN n = 1 THEN 'record' ELSE 'records' END;
  END IF;
  DELETE FROM hr.equipment_items WHERE id = p_id AND tenant_id = p_tenant;
  RETURN true;
END $$;

-- Issue an item to an employee. One unit goes out to one person and is expected back; quantity items come out of stock
-- with no return expected.
CREATE OR REPLACE FUNCTION hr.equipment_issue(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_item uuid := nullif(p_data->>'item_id', '')::uuid; v_emp uuid := nullif(p_data->>'employee_id', '')::uuid;
  v_on date := coalesce(nullif(p_data->>'issued_on', '')::date, current_date); v_due date := nullif(p_data->>'due_back', '')::date;
  v_qty int := coalesce(nullif(p_data->>'quantity', '')::int, 1); v_cond text; it hr.equipment_items; e hr.employees; v_id uuid;
BEGIN
  PERFORM hr.require_equipment_manager(p_tenant);
  IF v_item IS NULL THEN RAISE EXCEPTION 'Choose the item'; END IF;
  IF v_emp IS NULL THEN RAISE EXCEPTION 'Choose who it is issued to'; END IF;
  SELECT * INTO it FROM hr.equipment_items WHERE id = v_item AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That item was not found'; END IF;
  SELECT * INTO e FROM hr.employees WHERE id = v_emp AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That employee was not found'; END IF;
  IF e.end_date IS NOT NULL AND e.end_date < v_on THEN RAISE EXCEPTION '% left on %, so nothing can be issued to them', e.first_name, to_char(e.end_date, 'DD Mon YYYY'); END IF;
  IF v_on > current_date + 30 THEN RAISE EXCEPTION 'The issue date can be at most 30 days ahead'; END IF;
  IF v_due IS NOT NULL AND v_due < v_on THEN RAISE EXCEPTION 'Due back must be on or after the issue date'; END IF;
  v_cond := coalesce(nullif(p_data->>'condition_out', ''), it.condition);
  IF v_cond NOT IN ('new', 'good', 'fair', 'poor', 'damaged') THEN RAISE EXCEPTION 'Choose the condition it goes out in'; END IF;

  IF it.tracking = 'unit' THEN
    IF it.status = 'issued' THEN
      RAISE EXCEPTION '% is already out with %. Record the return first', it.name,
        (SELECT btrim(x.first_name || ' ' || coalesce(x.last_name, '')) FROM hr.equipment_issues i JOIN hr.employees x ON x.id = i.employee_id
          WHERE i.item_id = it.id AND i.returnable AND i.returned_on IS NULL LIMIT 1);
    END IF;
    IF it.status <> 'in_store' THEN
      RAISE EXCEPTION '% is %, so it cannot be issued', it.name, CASE it.status WHEN 'in_repair' THEN 'in repair' WHEN 'lost' THEN 'marked lost' ELSE 'retired' END;
    END IF;
    INSERT INTO hr.equipment_issues (tenant_id, item_id, employee_id, quantity, returnable, issued_on, due_back, condition_out, notes)
      VALUES (p_tenant, v_item, v_emp, 1, true, v_on, v_due, v_cond, nullif(btrim(left(p_data->>'notes', 2000)), ''))
      RETURNING id INTO v_id;
    UPDATE hr.equipment_items SET status = 'issued', condition = v_cond, updated_at = now() WHERE id = v_item;
  ELSE
    IF it.status = 'retired' THEN RAISE EXCEPTION '% is retired, so it cannot be issued', it.name; END IF;
    IF v_qty < 1 THEN RAISE EXCEPTION 'Issue at least 1'; END IF;
    IF v_qty > it.stock_qty THEN RAISE EXCEPTION 'Only % of % in store', it.stock_qty, it.name; END IF;
    INSERT INTO hr.equipment_issues (tenant_id, item_id, employee_id, quantity, returnable, issued_on, due_back, condition_out, notes)
      VALUES (p_tenant, v_item, v_emp, v_qty, false, v_on, NULL, v_cond, nullif(btrim(left(p_data->>'notes', 2000)), ''))
      RETURNING id INTO v_id;
    UPDATE hr.equipment_items SET stock_qty = stock_qty - v_qty, updated_at = now() WHERE id = v_item;
  END IF;
  RETURN v_id;
END $$;

-- Record a return. Condition back 'lost' marks the item lost; 'damaged' sends it for repair; otherwise back in store.
CREATE OR REPLACE FUNCTION hr.equipment_return(p_tenant uuid, p_issue uuid, p_data jsonb)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE i hr.equipment_issues; v_on date := coalesce(nullif(p_data->>'returned_on', '')::date, current_date);
  v_cond text := coalesce(nullif(p_data->>'condition_back', ''), 'good');
BEGIN
  PERFORM hr.require_equipment_manager(p_tenant);
  SELECT * INTO i FROM hr.equipment_issues WHERE id = p_issue AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That issue was not found'; END IF;
  IF NOT i.returnable THEN RAISE EXCEPTION 'This was issued with no return expected'; END IF;
  IF i.returned_on IS NOT NULL THEN RAISE EXCEPTION 'This was already returned on %', to_char(i.returned_on, 'DD Mon YYYY'); END IF;
  IF v_cond NOT IN ('new', 'good', 'fair', 'poor', 'damaged', 'lost') THEN RAISE EXCEPTION 'Choose the condition it came back in'; END IF;
  IF v_on < i.issued_on THEN RAISE EXCEPTION 'The return date cannot be before it was issued (%)', to_char(i.issued_on, 'DD Mon YYYY'); END IF;
  IF v_on > current_date THEN RAISE EXCEPTION 'The return date cannot be in the future'; END IF;
  PERFORM 1 FROM hr.equipment_items WHERE id = i.item_id FOR UPDATE;
  UPDATE hr.equipment_issues SET returned_on = v_on, condition_back = v_cond, return_notes = nullif(btrim(left(p_data->>'notes', 2000)), ''),
    received_by = auth.uid(), updated_at = now() WHERE id = p_issue;
  UPDATE hr.equipment_items SET
    status = CASE v_cond WHEN 'lost' THEN 'lost' WHEN 'damaged' THEN 'in_repair' ELSE 'in_store' END,
    condition = CASE WHEN v_cond = 'lost' THEN condition ELSE v_cond END, updated_at = now()
    WHERE id = i.item_id;
  RETURN true;
END $$;

-- The employee confirms they have received the item
CREATE OR REPLACE FUNCTION hr.equipment_acknowledge(p_tenant uuid, p_issue uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE i hr.equipment_issues;
BEGIN
  PERFORM hr.equipment_role(p_tenant);
  PERFORM access.check(p_tenant, false, true, 'You cannot see equipment');
  SELECT * INTO i FROM hr.equipment_issues WHERE id = p_issue AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That issue was not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = i.employee_id AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Only the person it was issued to can acknowledge it' USING ERRCODE = '42501';
  END IF;
  IF i.acknowledged_at IS NOT NULL THEN RAISE EXCEPTION 'You already acknowledged this on %', to_char(i.acknowledged_at, 'DD Mon YYYY'); END IF;
  IF i.returned_on IS NOT NULL THEN RAISE EXCEPTION 'This has already been returned'; END IF;
  UPDATE hr.equipment_issues SET acknowledged_at = now(), acknowledged_by = auth.uid(), updated_at = now() WHERE id = p_issue;
  RETURN true;
END $$;

-- Delete an issue recorded by mistake. An open unit goes back in store; a quantity issue goes back into stock.
CREATE OR REPLACE FUNCTION hr.equipment_issue_delete(p_tenant uuid, p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE i hr.equipment_issues;
BEGIN
  PERFORM hr.require_equipment_manager(p_tenant);
  SELECT * INTO i FROM hr.equipment_issues WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That issue was not found'; END IF;
  PERFORM 1 FROM hr.equipment_items WHERE id = i.item_id FOR UPDATE;
  IF i.returnable AND i.returned_on IS NULL THEN
    UPDATE hr.equipment_items SET status = 'in_store', updated_at = now() WHERE id = i.item_id AND status = 'issued';
  ELSIF NOT i.returnable THEN
    UPDATE hr.equipment_items SET stock_qty = stock_qty + i.quantity, updated_at = now() WHERE id = i.item_id;
  END IF;
  DELETE FROM hr.equipment_issues WHERE id = p_id;
  RETURN true;
END $$;

-- What an employee still has to return (for offboarding). Managers, or the employee themselves.
CREATE OR REPLACE FUNCTION hr.equipment_outstanding(p_tenant uuid, p_employee uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.equipment_role(p_tenant); v_today date := current_date;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'That employee was not found'; END IF;
  IF v_role <> 'manager' AND NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'You can only see your own equipment' USING ERRCODE = '42501';
  END IF;
  RETURN jsonb_build_object(
    'count', (SELECT count(*) FROM hr.equipment_issues i WHERE i.tenant_id = p_tenant AND i.employee_id = p_employee AND i.returnable AND i.returned_on IS NULL),
    'value', (SELECT coalesce(sum(it.value), 0) FROM hr.equipment_issues i JOIN hr.equipment_items it ON it.id = i.item_id
      WHERE i.tenant_id = p_tenant AND i.employee_id = p_employee AND i.returnable AND i.returned_on IS NULL),
    'items', coalesce((SELECT jsonb_agg(hr.equipment_issue_json(i, v_today) ORDER BY i.issued_on)
      FROM hr.equipment_issues i WHERE i.tenant_id = p_tenant AND i.employee_id = p_employee AND i.returnable AND i.returned_on IS NULL), '[]'::jsonb));
END $$;

REVOKE ALL ON FUNCTION hr.equipment_role(uuid), hr.require_equipment_manager(uuid), hr.equipment_issue_json(hr.equipment_issues, date)
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.equipment_overview(uuid), hr.equipment_item_save(uuid, jsonb), hr.equipment_item_delete(uuid, uuid),
  hr.equipment_issue(uuid, jsonb), hr.equipment_return(uuid, uuid, jsonb), hr.equipment_acknowledge(uuid, uuid),
  hr.equipment_issue_delete(uuid, uuid), hr.equipment_outstanding(uuid, uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.equipment_overview(uuid), hr.equipment_item_save(uuid, jsonb), hr.equipment_item_delete(uuid, uuid),
  hr.equipment_issue(uuid, jsonb), hr.equipment_return(uuid, uuid, jsonb), hr.equipment_acknowledge(uuid, uuid),
  hr.equipment_issue_delete(uuid, uuid), hr.equipment_outstanding(uuid, uuid)
  TO authenticated;
