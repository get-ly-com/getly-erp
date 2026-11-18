-- Migration 175: Instalment plans for property developers.
-- Needs migration 174 (accounting.rental_units, the unit availability board).
-- A buyer's plan is a list of payment milestones (booking, foundation, structure, possession...).
-- Each milestone falls due on a date, or when the developer marks a construction stage as reached.
-- Due milestones become ordinary invoices (accounting.issue_invoice_from_lines), so collections,
-- reminders and payments work as they do everywhere else.
-- The unit follows the plan: reserved when the plan starts, sold once the buyer has paid
-- sold_at_percent of the price, available again if the plan is cancelled before anything is paid.
-- Additive only. Tables have RLS on with no policies: reach them through the functions.

CREATE TABLE IF NOT EXISTS accounting.sale_plan_templates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  milestones jsonb NOT NULL CHECK (jsonb_typeof(milestones) = 'array'),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

CREATE TABLE IF NOT EXISTS accounting.sale_plans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  unit_id uuid NOT NULL REFERENCES accounting.rental_units(id) ON DELETE RESTRICT,
  buyer_contact_id uuid NOT NULL REFERENCES crm.contacts(id) ON DELETE RESTRICT,
  price numeric NOT NULL CHECK (price > 0),
  booked_on date NOT NULL DEFAULT current_date,
  due_days int NOT NULL DEFAULT 14 CHECK (due_days BETWEEN 0 AND 365),
  sold_at_percent numeric NOT NULL DEFAULT 100 CHECK (sold_at_percent > 0 AND sold_at_percent <= 100),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'completed', 'cancelled')),
  note text CHECK (length(note) <= 1000),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS sale_plans_tenant_idx ON accounting.sale_plans (tenant_id, status);
-- One live plan per unit
CREATE UNIQUE INDEX IF NOT EXISTS sale_plans_one_live_per_unit ON accounting.sale_plans (unit_id) WHERE status <> 'cancelled';

CREATE TABLE IF NOT EXISTS accounting.sale_milestones (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id uuid NOT NULL REFERENCES accounting.sale_plans(id) ON DELETE CASCADE,
  position int NOT NULL,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  amount numeric NOT NULL CHECK (amount > 0),
  trigger text NOT NULL DEFAULT 'date' CHECK (trigger IN ('date', 'stage')),
  due_date date,
  reached_on date,
  invoice_id uuid REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (trigger = 'stage' OR due_date IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS sale_milestones_plan_idx ON accounting.sale_milestones (plan_id, position);
CREATE INDEX IF NOT EXISTS sale_milestones_due_idx ON accounting.sale_milestones (tenant_id, due_date) WHERE invoice_id IS NULL;

ALTER TABLE accounting.sale_plan_templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.sale_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.sale_milestones ENABLE ROW LEVEL SECURITY;

-- ---------------------------------------------------------------- helpers
-- Money received against a plan: what has been paid on its milestone invoices (credits count as settled too)
CREATE OR REPLACE FUNCTION accounting.sale_plan_paid(p_plan uuid)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(sum(least(m.amount, coalesce(i.amount_paid, 0) + coalesce(i.amount_credited, 0))), 0)
  FROM accounting.sale_milestones m JOIN accounting.invoices i ON i.id = m.invoice_id AND i.status <> 'void'
  WHERE m.plan_id = p_plan;
$$;

-- Keeps the unit and the plan in step with what has been paid
CREATE OR REPLACE FUNCTION accounting.sale_plan_sync(p_plan uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pl accounting.sale_plans; paid numeric;
BEGIN
  SELECT * INTO pl FROM accounting.sale_plans WHERE id = p_plan;
  IF pl.id IS NULL OR pl.status = 'cancelled' THEN RETURN; END IF;
  paid := accounting.sale_plan_paid(pl.id);
  UPDATE accounting.rental_units SET
      sale_status = CASE WHEN paid >= round(pl.price * pl.sold_at_percent / 100, 2) THEN 'sold' ELSE 'reserved' END,
      buyer_contact_id = pl.buyer_contact_id,
      status_changed_at = CASE WHEN sale_status IS DISTINCT FROM
        (CASE WHEN paid >= round(pl.price * pl.sold_at_percent / 100, 2) THEN 'sold' ELSE 'reserved' END) THEN now() ELSE status_changed_at END
    WHERE id = pl.unit_id;
  UPDATE accounting.sale_plans SET status = CASE WHEN paid >= pl.price THEN 'completed' ELSE 'active' END, updated_at = now()
    WHERE id = pl.id AND status IS DISTINCT FROM CASE WHEN paid >= pl.price THEN 'completed' ELSE 'active' END;
END $$;

-- Validates a milestone list against the price and writes it. Invoiced milestones are kept as they are.
CREATE OR REPLACE FUNCTION accounting.sale_milestones_write(p_tenant uuid, p_plan uuid, p_price numeric, p_booked date, p_list jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE m jsonb; n int := 0; v_amount numeric; v_total numeric := 0; v_trigger text; v_due date; v_name text; v_offset int;
BEGIN
  IF p_list IS NULL OR jsonb_typeof(p_list) <> 'array' OR jsonb_array_length(p_list) = 0 THEN
    RAISE EXCEPTION 'Add at least one payment milestone';
  END IF;
  IF jsonb_array_length(p_list) > 60 THEN RAISE EXCEPTION 'A plan can have up to 60 milestones'; END IF;
  SELECT coalesce(sum(amount), 0), coalesce(max(position), 0) INTO v_total, n
    FROM accounting.sale_milestones WHERE plan_id = p_plan AND invoice_id IS NOT NULL;
  DELETE FROM accounting.sale_milestones WHERE plan_id = p_plan AND invoice_id IS NULL;
  FOR m IN SELECT * FROM jsonb_array_elements(p_list) LOOP
    IF nullif(m ->> 'invoice_id', '') IS NOT NULL THEN CONTINUE; END IF; -- already invoiced, kept above
    v_name := left(btrim(coalesce(m ->> 'name', '')), 120);
    IF v_name = '' THEN RAISE EXCEPTION 'Give every milestone a name'; END IF;
    v_amount := CASE WHEN nullif(m ->> 'amount', '') IS NOT NULL THEN round((m ->> 'amount')::numeric, 2)
                     WHEN nullif(m ->> 'percent', '') IS NOT NULL THEN round(p_price * (m ->> 'percent')::numeric / 100, 2) END;
    IF v_amount IS NULL OR v_amount <= 0 THEN RAISE EXCEPTION 'Give "%" an amount or a percentage above zero', v_name; END IF;
    v_trigger := coalesce(nullif(m ->> 'trigger', ''), 'date');
    IF v_trigger NOT IN ('date', 'stage') THEN RAISE EXCEPTION 'A milestone falls due on a date or at a construction stage'; END IF;
    v_offset := nullif(m ->> 'months_after', '')::int;
    v_due := coalesce(nullif(m ->> 'due_date', '')::date,
      CASE WHEN v_trigger = 'date' AND v_offset IS NOT NULL THEN (p_booked + make_interval(months => v_offset))::date END);
    IF v_trigger = 'date' AND v_due IS NULL THEN RAISE EXCEPTION 'Give "%" a due date', v_name; END IF;
    n := n + 1;
    v_total := v_total + v_amount;
    INSERT INTO accounting.sale_milestones (tenant_id, plan_id, position, name, amount, trigger, due_date)
    VALUES (p_tenant, p_plan, n, v_name, v_amount, v_trigger, CASE WHEN v_trigger = 'date' THEN v_due END);
  END LOOP;
  -- Rounding from percentages lands on the last milestone that is not yet invoiced
  IF abs(v_total - p_price) > 0 AND abs(v_total - p_price) <= 1 THEN
    UPDATE accounting.sale_milestones SET amount = amount + (p_price - v_total)
      WHERE id = (SELECT id FROM accounting.sale_milestones WHERE plan_id = p_plan AND invoice_id IS NULL ORDER BY position DESC LIMIT 1);
    v_total := p_price;
  END IF;
  IF v_total <> p_price THEN
    RAISE EXCEPTION 'The milestones add up to % but the price is %. Make them match.', v_total, p_price;
  END IF;
END $$;

-- Raises the invoice for one milestone
CREATE OR REPLACE FUNCTION accounting.sale_milestone_issue(p_tenant uuid, p_milestone uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE m accounting.sale_milestones; pl accounting.sale_plans; u record; q crm.quotes; v_customer uuid; v_inv uuid; v_due date;
BEGIN
  SELECT * INTO m FROM accounting.sale_milestones WHERE id = p_milestone AND tenant_id = p_tenant FOR UPDATE;
  IF m.id IS NULL THEN RAISE EXCEPTION 'Milestone not found'; END IF;
  IF m.invoice_id IS NOT NULL AND EXISTS (SELECT 1 FROM accounting.invoices WHERE id = m.invoice_id AND status <> 'void') THEN
    RETURN m.invoice_id;
  END IF;
  SELECT * INTO pl FROM accounting.sale_plans WHERE id = m.plan_id;
  IF pl.status = 'cancelled' THEN RAISE EXCEPTION 'This plan is cancelled'; END IF;
  IF m.trigger = 'stage' AND m.reached_on IS NULL THEN RAISE EXCEPTION 'Mark "%" as reached first', m.name; END IF;
  SELECT un.name AS unit, p.name AS project INTO u
    FROM accounting.rental_units un JOIN accounting.rental_properties p ON p.id = un.property_id WHERE un.id = pl.unit_id;
  q.tenant_id := p_tenant;
  q.contact_id := pl.buyer_contact_id;
  v_customer := crm.customer_for_quote(q);
  v_due := greatest(coalesce(m.due_date, m.reached_on + pl.due_days), current_date);
  v_inv := accounting.issue_invoice_from_lines(p_tenant, v_customer, current_date, v_due, NULL, NULL, NULL,
    jsonb_build_array(jsonb_build_object('description', left(format('%s: %s, unit %s', m.name, u.project, u.unit), 500),
      'quantity', 1, 'unit_price', m.amount)),
    left(format('Instalment %s of %s, unit %s, %s', m.position, (SELECT count(*) FROM accounting.sale_milestones WHERE plan_id = pl.id), u.unit, u.project), 500),
    true);
  UPDATE accounting.sale_milestones SET invoice_id = v_inv WHERE id = m.id;
  RETURN v_inv;
END $$;

-- ---------------------------------------------------------------- reads
CREATE OR REPLACE FUNCTION accounting.sale_plans_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r record;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  -- Bring units and plan states up to date with payments received since the last look
  FOR r IN SELECT id FROM accounting.sale_plans WHERE tenant_id = p_tenant AND status = 'active' LOOP
    PERFORM accounting.sale_plan_sync(r.id);
  END LOOP;
  RETURN jsonb_build_object(
    'today', current_date,
    'plans', coalesce((SELECT jsonb_agg(x ORDER BY x->>'project', x->>'unit') FROM (
      SELECT jsonb_build_object('id', pl.id, 'unit_id', pl.unit_id, 'unit', un.name, 'project', pr.name, 'project_id', pr.id, 'unit_status', un.sale_status,
        'buyer_id', pl.buyer_contact_id, 'buyer', c.name, 'buyer_email', c.email, 'buyer_phone', c.phone,
        'price', pl.price, 'booked_on', pl.booked_on, 'due_days', pl.due_days, 'sold_at_percent', pl.sold_at_percent,
        'status', pl.status, 'note', pl.note, 'paid', accounting.sale_plan_paid(pl.id),
        'milestones', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.id, 'position', m.position, 'name', m.name, 'amount', m.amount,
            'trigger', m.trigger, 'due_date', coalesce(m.due_date, m.reached_on + pl.due_days), 'reached_on', m.reached_on,
            'invoice_id', i.id, 'invoice_number', i.invoice_number, 'invoice_due', i.due_date,
            'paid', least(m.amount, coalesce(i.amount_paid, 0) + coalesce(i.amount_credited, 0)),
            'state', CASE
              WHEN i.id IS NOT NULL AND coalesce(i.amount_paid, 0) + coalesce(i.amount_credited, 0) >= m.amount THEN 'paid'
              WHEN i.id IS NOT NULL AND i.due_date < current_date THEN 'overdue'
              WHEN i.id IS NOT NULL THEN 'invoiced'
              WHEN m.trigger = 'stage' AND m.reached_on IS NULL THEN 'waiting'
              WHEN coalesce(m.due_date, m.reached_on + pl.due_days) <= current_date THEN 'due'
              ELSE 'scheduled' END) ORDER BY m.position)
          FROM accounting.sale_milestones m LEFT JOIN accounting.invoices i ON i.id = m.invoice_id AND i.status <> 'void'
          WHERE m.plan_id = pl.id), '[]')) AS x
      FROM accounting.sale_plans pl
      JOIN accounting.rental_units un ON un.id = pl.unit_id
      JOIN accounting.rental_properties pr ON pr.id = un.property_id
      LEFT JOIN crm.contacts c ON c.id = pl.buyer_contact_id
      WHERE pl.tenant_id = p_tenant) s), '[]'),
    'projects', coalesce((SELECT jsonb_agg(jsonb_build_object('id', pr.id, 'name', pr.name) ORDER BY pr.name)
      FROM accounting.rental_properties pr WHERE pr.tenant_id = p_tenant AND pr.kind = 'project'), '[]'),
    'units', coalesce((SELECT jsonb_agg(jsonb_build_object('id', un.id, 'name', un.name, 'project', pr.name, 'sale_price', un.sale_price,
        'status', un.sale_status, 'buyer_id', un.buyer_contact_id) ORDER BY pr.name, un.name)
      FROM accounting.rental_units un JOIN accounting.rental_properties pr ON pr.id = un.property_id
      WHERE un.tenant_id = p_tenant AND pr.kind = 'project'
        AND NOT EXISTS (SELECT 1 FROM accounting.sale_plans sp WHERE sp.unit_id = un.id AND sp.status <> 'cancelled')), '[]'),
    'contacts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) ORDER BY c.name)
      FROM (SELECT * FROM crm.contacts WHERE tenant_id = p_tenant ORDER BY name LIMIT 1000) c), '[]'),
    'templates', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'milestones', t.milestones) ORDER BY t.name)
      FROM accounting.sale_plan_templates t WHERE t.tenant_id = p_tenant), '[]'));
END $$;

-- ---------------------------------------------------------------- writes
CREATE OR REPLACE FUNCTION accounting.save_sale_plan_template(p_tenant uuid, p_id uuid, p_name text, p_milestones jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid; v_sum numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_milestones IS NULL OR jsonb_typeof(p_milestones) <> 'array' OR jsonb_array_length(p_milestones) = 0 THEN
    RAISE EXCEPTION 'Add at least one milestone';
  END IF;
  SELECT sum((e ->> 'percent')::numeric) INTO v_sum FROM jsonb_array_elements(p_milestones) e;
  IF v_sum IS DISTINCT FROM 100 THEN RAISE EXCEPTION 'Template percentages must add up to 100 (now %)', coalesce(v_sum, 0); END IF;
  IF p_id IS NULL THEN
    INSERT INTO accounting.sale_plan_templates (tenant_id, name, milestones) VALUES (p_tenant, btrim(p_name), p_milestones) RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.sale_plan_templates SET name = btrim(p_name), milestones = p_milestones WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Template not found'; END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION accounting.delete_sale_plan_template(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM accounting.sale_plan_templates WHERE id = p_id AND tenant_id = p_tenant;
END $$;

-- Starts a buyer's plan on a unit. The unit is reserved for the buyer straight away.
-- p_data: unit_id, buyer_id, price, booked_on, due_days, sold_at_percent, note, milestones[], invoice_now (bool: raise invoices already due)
CREATE OR REPLACE FUNCTION accounting.create_sale_plan(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid; v_unit uuid := nullif(p_data ->> 'unit_id', '')::uuid; v_buyer uuid := nullif(p_data ->> 'buyer_id', '')::uuid;
  v_price numeric := round(nullif(p_data ->> 'price', '')::numeric, 2); v_booked date := coalesce(nullif(p_data ->> 'booked_on', '')::date, current_date);
  un accounting.rental_units; r record;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT u.* INTO un FROM accounting.rental_units u JOIN accounting.rental_properties p ON p.id = u.property_id
    WHERE u.id = v_unit AND u.tenant_id = p_tenant AND p.kind = 'project' FOR UPDATE OF u;
  IF un.id IS NULL THEN RAISE EXCEPTION 'Choose a unit from one of your projects'; END IF;
  IF EXISTS (SELECT 1 FROM accounting.sale_plans WHERE unit_id = un.id AND status <> 'cancelled') THEN
    RAISE EXCEPTION 'Unit % already has a buyer plan', un.name;
  END IF;
  IF un.sale_status <> 'available' AND un.buyer_contact_id IS DISTINCT FROM v_buyer THEN
    RAISE EXCEPTION 'Unit % is % for someone else', un.name, un.sale_status;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = v_buyer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the buyer from your contacts'; END IF;
  v_price := coalesce(v_price, un.sale_price);
  IF v_price IS NULL OR v_price <= 0 THEN RAISE EXCEPTION 'Enter the sale price'; END IF;
  INSERT INTO accounting.sale_plans (tenant_id, unit_id, buyer_contact_id, price, booked_on, due_days, sold_at_percent, note, created_by)
  VALUES (p_tenant, un.id, v_buyer, v_price, v_booked, coalesce(nullif(p_data ->> 'due_days', '')::int, 14),
    coalesce(nullif(p_data ->> 'sold_at_percent', '')::numeric, 100), nullif(left(btrim(coalesce(p_data ->> 'note', '')), 1000), ''), auth.uid())
  RETURNING id INTO v_id;
  PERFORM accounting.sale_milestones_write(p_tenant, v_id, v_price, v_booked, p_data -> 'milestones');
  UPDATE accounting.rental_units SET sale_status = 'reserved', buyer_contact_id = v_buyer, sale_price = coalesce(sale_price, v_price),
    status_changed_at = now() WHERE id = un.id;
  INSERT INTO crm.activities (tenant_id, kind, subject, contact_id, owner_id)
  VALUES (p_tenant, 'note', left(format('Instalment plan started for unit %s (%s)', un.name, v_price), 300), v_buyer, auth.uid());
  IF coalesce((p_data ->> 'invoice_now')::boolean, true) THEN
    FOR r IN SELECT id FROM accounting.sale_milestones WHERE plan_id = v_id AND trigger = 'date' AND due_date <= current_date ORDER BY position LOOP
      PERFORM accounting.sale_milestone_issue(p_tenant, r.id);
    END LOOP;
  END IF;
  RETURN v_id;
END $$;

-- Changes the price, terms or the milestones not yet invoiced
CREATE OR REPLACE FUNCTION accounting.update_sale_plan(p_tenant uuid, p_plan uuid, p_data jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pl accounting.sale_plans; v_price numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO pl FROM accounting.sale_plans WHERE id = p_plan AND tenant_id = p_tenant FOR UPDATE;
  IF pl.id IS NULL THEN RAISE EXCEPTION 'Plan not found'; END IF;
  IF pl.status = 'cancelled' THEN RAISE EXCEPTION 'This plan is cancelled'; END IF;
  v_price := coalesce(round(nullif(p_data ->> 'price', '')::numeric, 2), pl.price);
  UPDATE accounting.sale_plans SET price = v_price,
    due_days = coalesce(nullif(p_data ->> 'due_days', '')::int, due_days),
    sold_at_percent = coalesce(nullif(p_data ->> 'sold_at_percent', '')::numeric, sold_at_percent),
    note = CASE WHEN p_data ? 'note' THEN nullif(left(btrim(coalesce(p_data ->> 'note', '')), 1000), '') ELSE note END,
    updated_at = now()
  WHERE id = pl.id;
  IF p_data ? 'milestones' THEN
    PERFORM accounting.sale_milestones_write(p_tenant, pl.id, v_price, pl.booked_on, p_data -> 'milestones');
  ELSIF v_price <> pl.price THEN
    RAISE EXCEPTION 'Changing the price needs the milestones to be sent too, so they still add up';
  END IF;
  PERFORM accounting.sale_plan_sync(pl.id);
END $$;

-- The developer marks a construction stage as reached; its milestone falls due and is invoiced
CREATE OR REPLACE FUNCTION accounting.reach_sale_stage(p_tenant uuid, p_milestone uuid, p_on date DEFAULT NULL, p_invoice boolean DEFAULT true)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE m accounting.sale_milestones; v_inv uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO m FROM accounting.sale_milestones WHERE id = p_milestone AND tenant_id = p_tenant FOR UPDATE;
  IF m.id IS NULL THEN RAISE EXCEPTION 'Milestone not found'; END IF;
  IF m.trigger <> 'stage' THEN RAISE EXCEPTION '"%" falls due on a date, not a construction stage', m.name; END IF;
  IF m.invoice_id IS NOT NULL THEN RAISE EXCEPTION '"%" is already invoiced', m.name; END IF;
  UPDATE accounting.sale_milestones SET reached_on = coalesce(p_on, current_date) WHERE id = m.id;
  IF p_invoice THEN v_inv := accounting.sale_milestone_issue(p_tenant, m.id); END IF;
  RETURN jsonb_build_object('invoice_id', v_inv);
END $$;

-- Marks the same construction stage reached for every buyer in a project, e.g. "Foundation" for Tower B
CREATE OR REPLACE FUNCTION accounting.reach_project_stage(p_tenant uuid, p_project uuid, p_stage text, p_on date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r record; n int := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  FOR r IN SELECT m.id FROM accounting.sale_milestones m
      JOIN accounting.sale_plans pl ON pl.id = m.plan_id AND pl.status = 'active'
      JOIN accounting.rental_units un ON un.id = pl.unit_id
    WHERE m.tenant_id = p_tenant AND un.property_id = p_project AND m.trigger = 'stage' AND m.invoice_id IS NULL
      AND m.reached_on IS NULL AND lower(btrim(m.name)) = lower(btrim(p_stage)) LOOP
    PERFORM accounting.reach_sale_stage(p_tenant, r.id, p_on, true);
    n := n + 1;
  END LOOP;
  RETURN jsonb_build_object('invoiced', n);
END $$;

CREATE OR REPLACE FUNCTION accounting.invoice_sale_milestone(p_tenant uuid, p_milestone uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  RETURN accounting.sale_milestone_issue(p_tenant, p_milestone);
END $$;

-- Raises every milestone that is due today or earlier and not yet invoiced
CREATE OR REPLACE FUNCTION accounting.run_sale_invoices_for(p_tenant uuid)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r record; n int := 0;
BEGIN
  FOR r IN SELECT m.id, m.plan_id FROM accounting.sale_milestones m JOIN accounting.sale_plans pl ON pl.id = m.plan_id AND pl.status = 'active'
    WHERE m.tenant_id = p_tenant AND m.invoice_id IS NULL
      AND ((m.trigger = 'date' AND m.due_date <= current_date) OR (m.trigger = 'stage' AND m.reached_on IS NOT NULL))
    ORDER BY m.plan_id, m.position LOOP
    PERFORM accounting.sale_milestone_issue(p_tenant, r.id);
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;

CREATE OR REPLACE FUNCTION accounting.run_sale_invoices(p_tenant uuid)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  RETURN accounting.run_sale_invoices_for(p_tenant);
END $$;

-- Cancels a plan. The unit goes back to available if nothing has been paid; otherwise it stays reserved
-- for the buyer until the refund is sorted out, and the developer frees it on the board.
CREATE OR REPLACE FUNCTION accounting.cancel_sale_plan(p_tenant uuid, p_plan uuid, p_reason text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pl accounting.sale_plans; paid numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO pl FROM accounting.sale_plans WHERE id = p_plan AND tenant_id = p_tenant FOR UPDATE;
  IF pl.id IS NULL THEN RAISE EXCEPTION 'Plan not found'; END IF;
  IF pl.status = 'cancelled' THEN RETURN jsonb_build_object('paid', 0); END IF;
  paid := accounting.sale_plan_paid(pl.id);
  UPDATE accounting.sale_plans SET status = 'cancelled', updated_at = now(),
    note = left(concat_ws(E'\n', note, 'Cancelled ' || current_date || coalesce(': ' || nullif(btrim(p_reason), ''), '')), 1000)
  WHERE id = pl.id;
  IF paid = 0 THEN
    UPDATE accounting.rental_units SET sale_status = 'available', buyer_contact_id = NULL, status_changed_at = now() WHERE id = pl.unit_id;
  END IF;
  RETURN jsonb_build_object('paid', paid, 'unit_freed', paid = 0);
END $$;

-- ---------------------------------------------------------------- daily job
CREATE OR REPLACE FUNCTION accounting.run_all_sale_invoices()
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r record; p record; n int := 0;
BEGIN
  FOR r IN SELECT DISTINCT tenant_id FROM accounting.sale_plans WHERE status = 'active' LOOP
    BEGIN
      n := n + accounting.run_sale_invoices_for(r.tenant_id);
      FOR p IN SELECT id FROM accounting.sale_plans WHERE tenant_id = r.tenant_id AND status = 'active' LOOP
        PERFORM accounting.sale_plan_sync(p.id);
      END LOOP;
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'sale invoices failed for %: %', r.tenant_id, SQLERRM;
    END;
  END LOOP;
  RETURN n;
END $$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'cron') THEN
    PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'sale-plan-invoices';
    PERFORM cron.schedule('sale-plan-invoices', '15 5 * * *', 'SELECT accounting.run_all_sale_invoices()');
  END IF;
END $$;

-- ---------------------------------------------------------------- grants
REVOKE ALL ON FUNCTION accounting.sale_plan_paid(uuid), accounting.sale_plan_sync(uuid),
  accounting.sale_milestones_write(uuid, uuid, numeric, date, jsonb), accounting.sale_milestone_issue(uuid, uuid),
  accounting.run_sale_invoices_for(uuid), accounting.run_all_sale_invoices()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.sale_plans_overview(uuid), accounting.save_sale_plan_template(uuid, uuid, text, jsonb),
  accounting.delete_sale_plan_template(uuid, uuid), accounting.create_sale_plan(uuid, jsonb), accounting.update_sale_plan(uuid, uuid, jsonb),
  accounting.reach_sale_stage(uuid, uuid, date, boolean), accounting.reach_project_stage(uuid, uuid, text, date),
  accounting.invoice_sale_milestone(uuid, uuid), accounting.run_sale_invoices(uuid), accounting.cancel_sale_plan(uuid, uuid, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.sale_plans_overview(uuid), accounting.save_sale_plan_template(uuid, uuid, text, jsonb),
  accounting.delete_sale_plan_template(uuid, uuid), accounting.create_sale_plan(uuid, jsonb), accounting.update_sale_plan(uuid, uuid, jsonb),
  accounting.reach_sale_stage(uuid, uuid, date, boolean), accounting.reach_project_stage(uuid, uuid, text, date),
  accounting.invoice_sale_milestone(uuid, uuid), accounting.run_sale_invoices(uuid), accounting.cancel_sale_plan(uuid, uuid, text)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
