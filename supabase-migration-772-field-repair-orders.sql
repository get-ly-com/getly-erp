-- 772: Automotive repair orders (job cards) for the workshop.
-- A repair order IS a field job (field.jobs) linked to a workshop vehicle; this adds the
-- check-in record, labour operations, technician clocks and customer estimate approval.
-- Parts come from stock through field.add_part; odometer goes through field.workshop_link_job.

CREATE TABLE IF NOT EXISTS field.ro_details (
  job_id uuid PRIMARY KEY REFERENCES field.jobs(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL,
  complaint text,
  fuel_level text,
  checked_in_at timestamptz NOT NULL DEFAULT now(),
  checked_in_by uuid,
  promised_at timestamptz,
  estimate_status text NOT NULL DEFAULT 'draft' CHECK (estimate_status IN ('draft', 'pending', 'approved', 'declined')),
  estimate_total numeric,
  approved_name text,
  approved_via text,
  decided_at timestamptz,
  decline_reason text
);
CREATE INDEX IF NOT EXISTS ro_details_tenant_idx ON field.ro_details (tenant_id);

CREATE TABLE IF NOT EXISTS field.ro_operations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  job_id uuid NOT NULL REFERENCES field.jobs(id) ON DELETE CASCADE,
  op_code text,
  description text NOT NULL,
  hours numeric NOT NULL DEFAULT 0 CHECK (hours >= 0 AND hours <= 200),
  rate numeric NOT NULL DEFAULT 0 CHECK (rate >= 0),
  technician_id uuid REFERENCES field.technicians(id) ON DELETE SET NULL,
  done boolean NOT NULL DEFAULT false,
  position int NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ro_operations_job_idx ON field.ro_operations (job_id);

CREATE TABLE IF NOT EXISTS field.ro_clocks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  job_id uuid NOT NULL REFERENCES field.jobs(id) ON DELETE CASCADE,
  operation_id uuid REFERENCES field.ro_operations(id) ON DELETE SET NULL,
  technician_id uuid NOT NULL REFERENCES field.technicians(id) ON DELETE CASCADE,
  started_at timestamptz NOT NULL DEFAULT now(),
  ended_at timestamptz,
  created_by uuid
);
CREATE INDEX IF NOT EXISTS ro_clocks_job_idx ON field.ro_clocks (job_id);
CREATE UNIQUE INDEX IF NOT EXISTS ro_clocks_one_open ON field.ro_clocks (technician_id) WHERE ended_at IS NULL;

ALTER TABLE field.ro_details ENABLE ROW LEVEL SECURITY;
ALTER TABLE field.ro_operations ENABLE ROW LEVEL SECURITY;
ALTER TABLE field.ro_clocks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON field.ro_details, field.ro_operations, field.ro_clocks FROM anon;

-- VIN check: 17 characters, no I/O/Q, ISO 3779 check digit (position 9, mandatory in North America)
CREATE OR REPLACE FUNCTION field.ro_vin_info(p_vin text)
RETURNS jsonb
LANGUAGE plpgsql
IMMUTABLE
SET search_path = ''
AS $$
DECLARE
  v text := upper(regexp_replace(coalesce(p_vin, ''), '\s', '', 'g'));
  chars text := '0123456789ABCDEFGHJKLMNPRSTUVWXYZ';
  vals int[] := ARRAY[0,1,2,3,4,5,6,7,8,9, 1,2,3,4,5,6,7,8, 1,2,3,4,5,7,9, 2,3,4,5,6,7,8,9];
  weights int[] := ARRAY[8,7,6,5,4,3,2,10,0,9,8,7,6,5,4,3,2];
  total int := 0;
  i int;
  expected text;
  years text := 'ABCDEFGHJKLMNPRSTVWXY123456789';
  yr int;
BEGIN
  IF v = '' THEN RETURN jsonb_build_object('vin', NULL, 'valid', false, 'reason', 'No VIN entered'); END IF;
  IF length(v) <> 17 THEN RETURN jsonb_build_object('vin', v, 'valid', false, 'reason', 'A VIN has 17 characters; this has ' || length(v)); END IF;
  IF v ~ '[IOQ]' THEN RETURN jsonb_build_object('vin', v, 'valid', false, 'reason', 'A VIN never uses the letters I, O or Q'); END IF;
  IF v !~ '^[A-HJ-NPR-Z0-9]{17}$' THEN RETURN jsonb_build_object('vin', v, 'valid', false, 'reason', 'Only letters and digits are allowed'); END IF;
  FOR i IN 1..17 LOOP
    total := total + vals[strpos(chars, substr(v, i, 1))] * weights[i];
  END LOOP;
  expected := CASE WHEN total % 11 = 10 THEN 'X' ELSE (total % 11)::text END;
  yr := strpos(years, substr(v, 10, 1));
  RETURN jsonb_build_object('vin', v, 'valid', true,
    'check_digit_ok', substr(v, 9, 1) = expected, 'expected_check_digit', expected,
    'wmi', substr(v, 1, 3), 'model_year_code', substr(v, 10, 1),
    'model_year', CASE WHEN yr > 0 THEN CASE WHEN yr + 2009 <= extract(year FROM current_date)::int + 1 THEN yr + 2009 ELSE yr + 1979 END END,
    'serial', substr(v, 12, 6),
    'reason', CASE WHEN substr(v, 9, 1) = expected THEN NULL ELSE 'Check digit does not match (expected ' || expected || '). Fine for many non-US vehicles; re-read the plate if US-built.' END);
END;
$$;

CREATE OR REPLACE FUNCTION field.ro_vin_check(p_tenant uuid, p_vin text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE info jsonb := field.ro_vin_info(p_vin); v field.workshop_vehicles;
BEGIN
  PERFORM field.require_member(p_tenant);
  IF (info->>'valid')::boolean THEN
    SELECT * INTO v FROM field.workshop_vehicles WHERE tenant_id = p_tenant AND upper(vin) = info->>'vin' LIMIT 1;
    IF FOUND THEN info := info || jsonb_build_object('vehicle', field.workshop_vehicle_json(v)); END IF;
  END IF;
  RETURN info;
END;
$$;

CREATE OR REPLACE FUNCTION field.ro_totals(p_job uuid)
RETURNS jsonb
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT jsonb_build_object('labour', l.amt, 'parts', p.amt, 'total', l.amt + p.amt, 'hours', l.hrs)
  FROM (SELECT coalesce(sum(round(hours * rate, 2)), 0) amt, coalesce(sum(hours), 0) hrs FROM field.ro_operations WHERE job_id = p_job) l,
       (SELECT coalesce(sum(round(quantity * unit_price, 2)), 0) amt FROM field.job_parts WHERE job_id = p_job) p;
$$;

CREATE OR REPLACE FUNCTION field.ro_check_in(p_tenant uuid, p_data jsonb)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  info jsonb := field.ro_vin_info(p_data->>'vin');
  veh uuid;
  job uuid;
  v_plate text := upper(nullif(btrim(coalesce(p_data->>'plate', '')), ''));
  odo int := nullif(p_data->>'odometer_km', '')::int;
  tech uuid := nullif(p_data->>'technician_id', '')::uuid;
  label text;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF NOT (info->>'valid')::boolean THEN RAISE EXCEPTION 'VIN: %', info->>'reason'; END IF;
  IF odo IS NULL OR odo < 0 THEN RAISE EXCEPTION 'Enter the odometer reading at check-in'; END IF;
  IF nullif(btrim(coalesce(p_data->>'complaint', '')), '') IS NULL THEN RAISE EXCEPTION 'Write down what the customer says is wrong'; END IF;
  IF tech IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.technicians WHERE id = tech AND tenant_id = p_tenant AND active) THEN
    RAISE EXCEPTION 'Technician not found';
  END IF;

  SELECT id INTO veh FROM field.workshop_vehicles WHERE tenant_id = p_tenant AND upper(vin) = info->>'vin' LIMIT 1;
  IF veh IS NULL THEN
    veh := (field.workshop_save_vehicle(p_tenant, NULL, jsonb_strip_nulls(jsonb_build_object(
      'plate', coalesce(v_plate, info->>'vin'), 'vin', info->>'vin', 'make', p_data->>'make', 'model', p_data->>'model',
      'year', coalesce(nullif(p_data->>'year', ''), info->>'model_year'), 'colour', p_data->>'colour',
      'customer_id', nullif(p_data->>'customer_id', ''), 'owner_name', p_data->>'customer_name', 'owner_phone', p_data->>'customer_phone'))) ->> 'id')::uuid;
  END IF;
  SELECT trim(coalesce(w.make, '') || ' ' || coalesce(w.model, '')) || ' ' || coalesce(w.plate, '') INTO label FROM field.workshop_vehicles w WHERE w.id = veh;

  job := field.save_job_core(p_tenant, NULL, jsonb_strip_nulls(jsonb_build_object(
    'title', left('Repair order: ' || btrim(label), 200),
    'customer_id', nullif(p_data->>'customer_id', ''),
    'customer_name', p_data->>'customer_name', 'customer_phone', p_data->>'customer_phone', 'customer_email', p_data->>'customer_email',
    'description', p_data->>'complaint', 'priority', coalesce(nullif(p_data->>'priority', ''), 'normal'))), 'manual');
  PERFORM field.workshop_link_job(p_tenant, job, veh, odo);
  IF tech IS NOT NULL THEN UPDATE field.jobs SET technician_id = tech WHERE id = job; END IF;

  INSERT INTO field.ro_details (job_id, tenant_id, complaint, fuel_level, checked_in_by, promised_at)
  VALUES (job, p_tenant, left(btrim(p_data->>'complaint'), 2000), left(nullif(p_data->>'fuel_level', ''), 20), auth.uid(),
    nullif(p_data->>'promised_at', '')::timestamptz);
  INSERT INTO field.job_events (tenant_id, job_id, status, note) VALUES (p_tenant, job, 'created', 'Checked in at ' || odo || ' km');
  RETURN job;
END;
$$;

CREATE OR REPLACE FUNCTION field.ro_list(p_tenant uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN jsonb_build_object(
    'orders', (SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', j.id, 'number', j.number, 'label', field.label(j.number), 'status', j.status, 'title', j.title,
      'customer_name', j.customer_name, 'odometer_km', j.odometer_km, 'invoice_id', j.invoice_id,
      'plate', v.plate, 'vin', v.vin, 'vehicle', trim(coalesce(v.make, '') || ' ' || coalesce(v.model, '')),
      'technician', t.display_name, 'checked_in_at', d.checked_in_at, 'estimate_status', d.estimate_status,
      'totals', field.ro_totals(j.id),
      'clocked_on', EXISTS (SELECT 1 FROM field.ro_clocks c WHERE c.job_id = j.id AND c.ended_at IS NULL)
    ) ORDER BY (j.status IN ('completed', 'cancelled')), d.checked_in_at DESC), '[]'::jsonb)
    FROM field.ro_details d JOIN field.jobs j ON j.id = d.job_id
    LEFT JOIN field.workshop_vehicles v ON v.id = j.workshop_vehicle_id
    LEFT JOIN field.technicians t ON t.id = j.technician_id
    WHERE d.tenant_id = p_tenant),
    'technicians', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', display_name) ORDER BY display_name), '[]'::jsonb)
      FROM field.technicians WHERE tenant_id = p_tenant AND active),
    'labour_rate', (SELECT labour_rate FROM field.settings WHERE tenant_id = p_tenant)
  );
END;
$$;

CREATE OR REPLACE FUNCTION field.ro_detail(p_tenant uuid, p_job uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE j field.jobs; d field.ro_details; tot jsonb;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant;
  SELECT * INTO d FROM field.ro_details WHERE job_id = p_job;
  IF j.id IS NULL OR d.job_id IS NULL THEN RAISE EXCEPTION 'Repair order not found'; END IF;
  tot := field.ro_totals(j.id);
  RETURN jsonb_build_object(
    'id', j.id, 'label', field.label(j.number), 'status', j.status, 'title', j.title,
    'customer_id', j.customer_id, 'customer_name', j.customer_name, 'customer_phone', j.customer_phone, 'customer_email', j.customer_email,
    'odometer_km', j.odometer_km, 'technician_id', j.technician_id, 'invoice_id', j.invoice_id,
    'invoice_number', (SELECT invoice_number FROM accounting.invoices WHERE id = j.invoice_id),
    'vehicle', (SELECT field.workshop_vehicle_json(w) FROM field.workshop_vehicles w WHERE w.id = j.workshop_vehicle_id),
    'vin_info', field.ro_vin_info((SELECT vin FROM field.workshop_vehicles WHERE id = j.workshop_vehicle_id)),
    'details', to_jsonb(d),
    'totals', tot,
    'needs_reapproval', d.estimate_status = 'approved' AND (tot->>'total')::numeric > coalesce(d.estimate_total, 0) + 0.005,
    'operations', (SELECT coalesce(jsonb_agg(jsonb_build_object(
        'id', o.id, 'op_code', o.op_code, 'description', o.description, 'hours', o.hours, 'rate', o.rate,
        'amount', round(o.hours * o.rate, 2), 'technician_id', o.technician_id, 'technician', t.display_name, 'done', o.done,
        'clocked_minutes', round(coalesce((SELECT sum(extract(epoch FROM coalesce(c.ended_at, now()) - c.started_at)) / 60 FROM field.ro_clocks c WHERE c.operation_id = o.id), 0), 1)
      ) ORDER BY o.position, o.created_at), '[]'::jsonb)
      FROM field.ro_operations o LEFT JOIN field.technicians t ON t.id = o.technician_id WHERE o.job_id = j.id),
    'parts', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'item_id', p.item_id, 'name', i.name, 'sku', i.sku,
        'quantity', p.quantity, 'unit_price', p.unit_price, 'amount', round(p.quantity * p.unit_price, 2)) ORDER BY p.created_at), '[]'::jsonb)
      FROM field.job_parts p JOIN inventory.items i ON i.id = p.item_id WHERE p.job_id = j.id),
    'clocks', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'technician_id', c.technician_id, 'technician', t.display_name,
        'operation_id', c.operation_id, 'started_at', c.started_at, 'ended_at', c.ended_at,
        'minutes', round(extract(epoch FROM coalesce(c.ended_at, now()) - c.started_at) / 60, 1)) ORDER BY c.started_at DESC), '[]'::jsonb)
      FROM field.ro_clocks c JOIN field.technicians t ON t.id = c.technician_id WHERE c.job_id = j.id),
    'technicians', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', display_name) ORDER BY display_name), '[]'::jsonb)
      FROM field.technicians WHERE tenant_id = p_tenant AND active),
    'labour_rate', (SELECT labour_rate FROM field.settings WHERE tenant_id = p_tenant)
  );
END;
$$;

CREATE OR REPLACE FUNCTION field.ro_open_job(p_tenant uuid, p_job uuid)
RETURNS field.jobs
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE j field.jobs;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM field.ro_details WHERE job_id = p_job) THEN RAISE EXCEPTION 'Repair order not found'; END IF;
  IF j.status IN ('completed', 'cancelled') OR j.invoice_id IS NOT NULL THEN RAISE EXCEPTION 'This repair order is closed'; END IF;
  RETURN j;
END;
$$;

CREATE OR REPLACE FUNCTION field.ro_save_operation(p_tenant uuid, p_job uuid, p_id uuid, p_data jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  j field.jobs := field.ro_open_job(p_tenant, p_job);
  descr text := nullif(btrim(coalesce(p_data->>'description', '')), '');
  hrs numeric := coalesce(nullif(p_data->>'hours', '')::numeric, 0);
  rt numeric := coalesce(nullif(p_data->>'rate', '')::numeric, (SELECT labour_rate FROM field.settings WHERE tenant_id = p_tenant), 0);
  tech uuid := nullif(p_data->>'technician_id', '')::uuid;
BEGIN
  IF descr IS NULL THEN RAISE EXCEPTION 'Describe the labour operation'; END IF;
  IF hrs < 0 OR hrs > 200 THEN RAISE EXCEPTION 'Book between 0 and 200 hours'; END IF;
  IF rt < 0 THEN RAISE EXCEPTION 'The labour rate cannot be negative'; END IF;
  IF tech IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.technicians WHERE id = tech AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Technician not found'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO field.ro_operations (tenant_id, job_id, op_code, description, hours, rate, technician_id, position)
    VALUES (p_tenant, j.id, left(nullif(btrim(coalesce(p_data->>'op_code', '')), ''), 30), left(descr, 500), hrs, rt, tech,
      (SELECT coalesce(max(position), 0) + 1 FROM field.ro_operations WHERE job_id = j.id));
  ELSE
    UPDATE field.ro_operations SET op_code = left(nullif(btrim(coalesce(p_data->>'op_code', '')), ''), 30), description = left(descr, 500),
      hours = hrs, rate = rt, technician_id = tech, done = coalesce((p_data->>'done')::boolean, done)
    WHERE id = p_id AND job_id = j.id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Operation not found'; END IF;
  END IF;
  RETURN field.ro_detail(p_tenant, j.id);
END;
$$;

CREATE OR REPLACE FUNCTION field.ro_remove_operation(p_tenant uuid, p_job uuid, p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE j field.jobs := field.ro_open_job(p_tenant, p_job);
BEGIN
  IF EXISTS (SELECT 1 FROM field.ro_clocks WHERE operation_id = p_id AND ended_at IS NULL) THEN RAISE EXCEPTION 'Clock off this operation first'; END IF;
  DELETE FROM field.ro_operations WHERE id = p_id AND job_id = j.id;
  RETURN field.ro_detail(p_tenant, j.id);
END;
$$;

-- Technician clock on/off. Clocked minutes roll into the job's labour minutes (job costing).
CREATE OR REPLACE FUNCTION field.ro_clock(p_tenant uuid, p_job uuid, p_technician uuid, p_operation uuid, p_action text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE j field.jobs := field.ro_open_job(p_tenant, p_job); c field.ro_clocks; mins int;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM field.technicians WHERE id = p_technician AND tenant_id = p_tenant AND active) THEN RAISE EXCEPTION 'Technician not found'; END IF;
  IF p_operation IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.ro_operations WHERE id = p_operation AND job_id = j.id) THEN RAISE EXCEPTION 'Operation not found'; END IF;
  SELECT * INTO c FROM field.ro_clocks WHERE technician_id = p_technician AND ended_at IS NULL FOR UPDATE;
  IF p_action = 'on' THEN
    IF c.id IS NOT NULL THEN
      RAISE EXCEPTION '% is already clocked on to %', (SELECT display_name FROM field.technicians WHERE id = p_technician),
        (SELECT field.label(number) FROM field.jobs WHERE id = c.job_id);
    END IF;
    INSERT INTO field.ro_clocks (tenant_id, job_id, operation_id, technician_id, created_by) VALUES (p_tenant, j.id, p_operation, p_technician, auth.uid());
    IF j.status IN ('new', 'scheduled', 'travelling') THEN
      UPDATE field.jobs SET status = 'on_site', arrived_at = coalesce(arrived_at, now()), technician_id = coalesce(technician_id, p_technician) WHERE id = j.id;
    END IF;
  ELSIF p_action = 'off' THEN
    IF c.id IS NULL OR c.job_id <> j.id THEN RAISE EXCEPTION 'This technician is not clocked on to this repair order'; END IF;
    UPDATE field.ro_clocks SET ended_at = now() WHERE id = c.id;
    mins := greatest(1, round(extract(epoch FROM now() - c.started_at) / 60));
    UPDATE field.jobs SET labour_minutes = coalesce(labour_minutes, 0) + mins, updated_at = now() WHERE id = j.id;
  ELSE
    RAISE EXCEPTION 'Unknown action';
  END IF;
  RETURN field.ro_detail(p_tenant, j.id);
END;
$$;

-- Customer estimate: send for approval (pending), record approval or decline taken at the counter / by phone.
CREATE OR REPLACE FUNCTION field.ro_estimate(p_tenant uuid, p_job uuid, p_action text, p_data jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE j field.jobs := field.ro_open_job(p_tenant, p_job); tot numeric := (field.ro_totals(p_job)->>'total')::numeric;
BEGIN
  IF p_action = 'request' THEN
    IF tot <= 0 THEN RAISE EXCEPTION 'Add labour or parts before asking the customer to approve'; END IF;
    UPDATE field.ro_details SET estimate_status = 'pending', estimate_total = tot, decided_at = NULL, approved_name = NULL, approved_via = NULL, decline_reason = NULL WHERE job_id = j.id;
  ELSIF p_action = 'approve' THEN
    IF tot <= 0 THEN RAISE EXCEPTION 'There is nothing to approve yet'; END IF;
    IF nullif(btrim(coalesce(p_data->>'name', '')), '') IS NULL THEN RAISE EXCEPTION 'Enter who approved the estimate'; END IF;
    UPDATE field.ro_details SET estimate_status = 'approved', estimate_total = tot, decided_at = now(),
      approved_name = left(btrim(p_data->>'name'), 200), approved_via = coalesce(nullif(p_data->>'via', ''), 'in person'), decline_reason = NULL
    WHERE job_id = j.id;
    INSERT INTO field.job_events (tenant_id, job_id, status, note) VALUES (p_tenant, j.id, 'note', 'Estimate ' || tot || ' approved by ' || btrim(p_data->>'name'));
  ELSIF p_action = 'decline' THEN
    UPDATE field.ro_details SET estimate_status = 'declined', decided_at = now(), approved_name = nullif(btrim(coalesce(p_data->>'name', '')), ''),
      approved_via = nullif(p_data->>'via', ''), decline_reason = left(nullif(btrim(coalesce(p_data->>'reason', '')), ''), 500)
    WHERE job_id = j.id;
  ELSE
    RAISE EXCEPTION 'Unknown action';
  END IF;
  RETURN field.ro_detail(p_tenant, j.id);
END;
$$;

-- Close the repair order and draft the invoice from labour operations (book hours x rate) and parts used.
CREATE OR REPLACE FUNCTION field.ro_invoice(p_tenant uuid, p_job uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  j field.jobs := field.ro_open_job(p_tenant, p_job);
  d field.ro_details;
  v field.workshop_vehicles;
  tot numeric := (field.ro_totals(p_job)->>'total')::numeric;
  lines jsonb;
  cust uuid;
  inv accounting.invoices;
BEGIN
  SELECT * INTO d FROM field.ro_details WHERE job_id = j.id;
  SELECT * INTO v FROM field.workshop_vehicles WHERE id = j.workshop_vehicle_id;
  IF d.estimate_status <> 'approved' THEN RAISE EXCEPTION 'The customer has not approved the estimate yet'; END IF;
  IF tot > coalesce(d.estimate_total, 0) + 0.005 THEN
    RAISE EXCEPTION 'Work has grown to % since the customer approved %. Get the extra approved first.', tot, d.estimate_total;
  END IF;
  IF tot <= 0 THEN RAISE EXCEPTION 'Nothing to bill yet'; END IF;
  IF EXISTS (SELECT 1 FROM field.ro_clocks WHERE job_id = j.id AND ended_at IS NULL) THEN RAISE EXCEPTION 'Clock every technician off first'; END IF;

  SELECT coalesce(jsonb_agg(x.l ORDER BY x.k, x.p), '[]'::jsonb) INTO lines FROM (
    SELECT 1 k, o.position p, jsonb_build_object('description', left('Labour ' || coalesce(o.op_code || ' ', '') || o.description, 500),
      'quantity', o.hours, 'unit_price', o.rate) l
    FROM field.ro_operations o WHERE o.job_id = j.id AND o.hours > 0
    UNION ALL
    SELECT 2, 0, jsonb_build_object('description', left(i.name, 500), 'quantity', p.qty, 'unit_price', p.unit_price, 'item_id', i.id)
    FROM (SELECT item_id, unit_price, sum(quantity) qty FROM field.job_parts WHERE job_id = j.id GROUP BY 1, 2) p JOIN inventory.items i ON i.id = p.item_id
  ) x;

  IF j.customer_id IS NOT NULL AND EXISTS (SELECT 1 FROM accounting.customers WHERE id = j.customer_id AND is_active) THEN
    cust := j.customer_id;
  ELSE
    SELECT c.id INTO cust FROM accounting.customers c
      WHERE c.tenant_id = p_tenant AND c.is_active
        AND (lower(c.name) = lower(j.customer_name) OR (j.customer_email IS NOT NULL AND lower(c.email) = lower(j.customer_email)))
      ORDER BY (lower(c.name) = lower(j.customer_name)) DESC LIMIT 1;
    IF cust IS NULL THEN
      INSERT INTO accounting.customers (tenant_id, name, email, phone) VALUES (p_tenant, j.customer_name, j.customer_email, j.customer_phone) RETURNING id INTO cust;
    END IF;
  END IF;

  INSERT INTO accounting.invoices (tenant_id, customer_id, due_date, amount, currency, line_items, description)
  VALUES (p_tenant, cust, current_date + 14, 0, accounting.base_currency(p_tenant), lines,
    left('Repair order ' || field.label(j.number) || ': ' || coalesce(v.make || ' ', '') || coalesce(v.model || ' ', '') || coalesce(v.plate, '')
      || coalesce(' VIN ' || v.vin, '') || coalesce(' at ' || j.odometer_km || ' km', ''), 500))
  RETURNING * INTO inv;

  UPDATE field.ro_operations SET done = true WHERE job_id = j.id;
  UPDATE field.jobs SET status = 'completed', completed_at = now(), invoice_id = inv.id, customer_id = cust, invoice_note = NULL, updated_at = now() WHERE id = j.id;
  INSERT INTO field.job_events (tenant_id, job_id, status, note) VALUES (p_tenant, j.id, 'invoiced', 'Invoice ' || inv.invoice_number || ' drafted from repair order');
  IF v.id IS NOT NULL THEN
    UPDATE field.workshop_vehicles SET last_service_on = current_date, last_service_km = coalesce(j.odometer_km, last_service_km) WHERE id = v.id;
    PERFORM field.workshop_plan_next(v.id);
  END IF;
  RETURN field.ro_detail(p_tenant, j.id) || jsonb_build_object('new_invoice_id', inv.id, 'new_invoice_number', inv.invoice_number);
END;
$$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['field.ro_vin_info(text)', 'field.ro_vin_check(uuid, text)', 'field.ro_totals(uuid)', 'field.ro_check_in(uuid, jsonb)',
    'field.ro_list(uuid)', 'field.ro_detail(uuid, uuid)', 'field.ro_open_job(uuid, uuid)', 'field.ro_save_operation(uuid, uuid, uuid, jsonb)',
    'field.ro_remove_operation(uuid, uuid, uuid)', 'field.ro_clock(uuid, uuid, uuid, uuid, text)', 'field.ro_estimate(uuid, uuid, text, jsonb)',
    'field.ro_invoice(uuid, uuid)'] LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION ' || f || ' FROM PUBLIC, anon';
    EXECUTE 'GRANT EXECUTE ON FUNCTION ' || f || ' TO authenticated';
  END LOOP;
END $$;
-- internal helpers are not called by the page
REVOKE EXECUTE ON FUNCTION field.ro_totals(uuid) FROM authenticated;
REVOKE EXECUTE ON FUNCTION field.ro_open_job(uuid, uuid) FROM authenticated;
