-- 7030: Field parts requests, van stock moves and field crews
--  1. Parts requests: a technician asks for parts for a job (from the warehouse or another van),
--     an owner/admin approves, and on "Hand over" the stock moves with inventory.transfer_stock
--     (the inventory module's own transfer, so it shows on the Transfers page). If it cannot move
--     (no van set, not enough stock) the request keeps its approval and is flagged with the reason.
--     Returns send unused parts from a van back to the warehouse the same way.
--     field.part_carriers / field.techs_with_parts say who already carries a part.
--  2. Crews: named teams of technicians with a lead and an optional vehicle/equipment.
--     Booking a job to a crew schedules the lead on the job and marks jobs.crew_id, which blocks every member's time;
--     everyone's busy time is checked first. (field.crew / crew_duty are aviation crew: not used.)
-- No AI. Nothing changes for a company until it uses these screens.

BEGIN;

-- ============================================================ 1. Parts requests
CREATE TABLE IF NOT EXISTS field.parts_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number integer NOT NULL,
  kind text NOT NULL DEFAULT 'request' CHECK (kind IN ('request', 'return')),
  job_id uuid REFERENCES field.jobs(id) ON DELETE SET NULL,
  technician_id uuid NOT NULL REFERENCES field.technicians(id) ON DELETE CASCADE,
  item_id uuid NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  quantity integer NOT NULL CHECK (quantity BETWEEN 1 AND 100000),
  from_location uuid REFERENCES inventory.locations(id) ON DELETE SET NULL,
  to_location uuid REFERENCES inventory.locations(id) ON DELETE SET NULL,
  status text NOT NULL DEFAULT 'requested' CHECK (status IN ('requested', 'approved', 'done', 'rejected', 'cancelled')),
  flag text CHECK (flag IS NULL OR length(flag) <= 300),
  note text CHECK (note IS NULL OR length(note) <= 500),
  decision_note text CHECK (decision_note IS NULL OR length(decision_note) <= 500),
  transfer_id uuid REFERENCES inventory.transfers(id) ON DELETE SET NULL,
  decided_by uuid,
  decided_at timestamptz,
  done_at timestamptz,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE INDEX IF NOT EXISTS parts_requests_open_idx ON field.parts_requests (tenant_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS parts_requests_job_idx ON field.parts_requests (job_id) WHERE job_id IS NOT NULL;
ALTER TABLE field.parts_requests ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON field.parts_requests;
CREATE POLICY tenant_rows ON field.parts_requests FOR SELECT USING (field.is_member(tenant_id));
REVOKE ALL ON field.parts_requests FROM anon;
GRANT SELECT ON field.parts_requests TO authenticated;

-- Tell owners and admins (p_user NULL) or one person about a request
CREATE OR REPLACE FUNCTION field.parts_notify(p_tenant uuid, p_user uuid, p_title text, p_body text, p_key text)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT p_tenant, m.user_id, left(p_title, 200), left(p_body, 1000), '/dashboard/field/parts-requests', p_key
  FROM public.tenant_members m
  WHERE m.tenant_id = p_tenant AND m.user_id IS DISTINCT FROM auth.uid()
    AND CASE WHEN p_user IS NULL THEN m.role IN ('owner', 'admin') ELSE m.user_id = p_user END
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
$function$;
REVOKE ALL ON FUNCTION field.parts_notify(uuid, uuid, text, text, text) FROM PUBLIC, anon, authenticated;

-- p_data: kind ('request'|'return'), job_id, technician_id (default: me), item_id, quantity,
--         from_location (request: default warehouse; return: default the van), to_location (return: default warehouse), note
CREATE OR REPLACE FUNCTION field.parts_request_save(p_tenant uuid, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_kind text := coalesce(nullif(p_data->>'kind', ''), 'request');
  t field.technicians;
  j field.jobs;
  item inventory.items;
  v_qty int;
  v_from uuid;
  v_to uuid;
  v_number int;
  v_id uuid;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF v_kind NOT IN ('request', 'return') THEN RAISE EXCEPTION 'Choose request or return'; END IF;
  SELECT * INTO t FROM field.technicians WHERE tenant_id = p_tenant AND active
    AND id = coalesce(nullif(p_data->>'technician_id', '')::uuid, (SELECT id FROM field.technicians WHERE tenant_id = p_tenant AND user_id = auth.uid() LIMIT 1));
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose a technician'; END IF;
  IF nullif(p_data->>'job_id', '') IS NOT NULL THEN
    SELECT * INTO j FROM field.jobs WHERE id = (p_data->>'job_id')::uuid AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;
    IF j.status IN ('completed', 'cancelled') AND v_kind = 'request' THEN RAISE EXCEPTION 'This job is closed'; END IF;
  END IF;
  SELECT * INTO item FROM inventory.items WHERE id = nullif(p_data->>'item_id', '')::uuid AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose a part'; END IF;
  IF coalesce(p_data->>'quantity', '') !~ '^\d{1,6}$' OR (p_data->>'quantity')::int < 1 OR (p_data->>'quantity')::int > 100000 THEN
    RAISE EXCEPTION 'Enter how many';
  END IF;
  v_qty := (p_data->>'quantity')::int;
  IF length(p_data->>'note') > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;

  IF v_kind = 'request' THEN
    v_from := coalesce(nullif(p_data->>'from_location', '')::uuid, inventory.main_location(p_tenant));
    v_to := t.van_location_id;
  ELSE
    v_from := coalesce(nullif(p_data->>'from_location', '')::uuid, t.van_location_id);
    v_to := coalesce(nullif(p_data->>'to_location', '')::uuid, inventory.main_location(p_tenant));
    IF v_from IS NULL THEN RAISE EXCEPTION '% has no van set. Set one in Field settings first', t.display_name; END IF;
  END IF;
  IF v_from IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = v_from AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose where the parts come from';
  END IF;
  IF v_to IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = v_to AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose where the parts go';
  END IF;
  IF v_from IS NOT NULL AND v_from = v_to THEN RAISE EXCEPTION 'Choose two different places'; END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 7030));
  SELECT coalesce(max(number), 0) + 1 INTO v_number FROM field.parts_requests WHERE tenant_id = p_tenant;
  INSERT INTO field.parts_requests (tenant_id, number, kind, job_id, technician_id, item_id, quantity, from_location, to_location, note)
  VALUES (p_tenant, v_number, v_kind, j.id, t.id, item.id, v_qty, v_from, v_to, nullif(btrim(p_data->>'note'), ''))
  RETURNING id INTO v_id;

  PERFORM field.parts_notify(p_tenant, NULL,
    CASE v_kind WHEN 'request' THEN 'Parts wanted: ' ELSE 'Parts coming back: ' END || v_qty || ' x ' || item.name,
    t.display_name || CASE v_kind WHEN 'request' THEN ' asked for ' ELSE ' wants to return ' END || v_qty || ' x ' || item.name
      || coalesce(' for job ' || field.label(j.number), '') || '. Approve it on the Parts requests page.',
    'field-parts:' || v_id || ':new');
  RETURN jsonb_build_object('id', v_id, 'number', v_number);
END $function$;

-- Move the stock for an approved request. Never raises for stock problems: it flags the request instead.
CREATE OR REPLACE FUNCTION field.parts_request_move(p_tenant uuid, p_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  r field.parts_requests;
  v_from uuid;
  v_to uuid;
  moved json;
  v_flag text;
BEGIN
  SELECT * INTO r FROM field.parts_requests WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  v_from := r.from_location;
  v_to := coalesce(r.to_location, CASE WHEN r.kind = 'request' THEN (SELECT van_location_id FROM field.technicians WHERE id = r.technician_id) END);
  IF v_to IS NULL THEN
    v_flag := 'No van is set for this technician, so nothing moved. Set a van in Field settings, then hand over again.';
  ELSIF v_from IS NULL THEN
    v_flag := 'No place to take the parts from. Edit the request and try again.';
  ELSE
    BEGIN
      moved := inventory.transfer_stock(p_tenant, v_from, v_to,
        jsonb_build_array(jsonb_build_object('item_id', r.item_id, 'quantity', r.quantity)),
        left(CASE r.kind WHEN 'request' THEN 'Field parts request ' ELSE 'Field parts return ' END || r.number
          || coalesce(' for job ' || (SELECT field.label(number) FROM field.jobs WHERE id = r.job_id), ''), 500));
    EXCEPTION WHEN OTHERS THEN
      v_flag := left('Not moved: ' || SQLERRM, 300);
    END;
  END IF;
  IF v_flag IS NULL THEN
    UPDATE field.parts_requests SET status = 'done', flag = NULL, to_location = v_to, transfer_id = (moved->>'id')::uuid, done_at = now()
    WHERE id = r.id;
  ELSE
    UPDATE field.parts_requests SET status = 'approved', flag = v_flag WHERE id = r.id;
  END IF;
  RETURN jsonb_build_object('id', r.id, 'moved', v_flag IS NULL, 'flag', v_flag, 'transfer', moved);
END $function$;
REVOKE ALL ON FUNCTION field.parts_request_move(uuid, uuid) FROM PUBLIC, anon, authenticated;

-- Owners/admins: p_action 'approve' | 'reject' | 'hand_over' (approve and move now). The requester may 'cancel'.
CREATE OR REPLACE FUNCTION field.parts_request_decide(p_tenant uuid, p_id uuid, p_action text, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  r field.parts_requests;
  v_role text := field.require_member(p_tenant);
  v_manager boolean;
  v_result jsonb := '{}';
  v_user uuid;
  v_item text;
BEGIN
  SELECT * INTO r FROM field.parts_requests WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request not found'; END IF;
  IF length(p_note) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  v_manager := v_role IN ('owner', 'admin');
  SELECT user_id INTO v_user FROM field.technicians WHERE id = r.technician_id;
  SELECT name INTO v_item FROM inventory.items WHERE id = r.item_id;

  IF p_action = 'cancel' THEN
    IF NOT v_manager AND r.created_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'Only the person who asked, or an owner or admin, can cancel this'; END IF;
    IF r.status NOT IN ('requested', 'approved') THEN RAISE EXCEPTION 'This request is already closed'; END IF;
    UPDATE field.parts_requests SET status = 'cancelled', decision_note = nullif(btrim(p_note), ''), decided_by = auth.uid(), decided_at = now() WHERE id = r.id;
    RETURN jsonb_build_object('id', r.id, 'status', 'cancelled');
  END IF;

  PERFORM field.require_manager(p_tenant);
  IF p_action = 'reject' THEN
    IF r.status NOT IN ('requested', 'approved') THEN RAISE EXCEPTION 'This request is already closed'; END IF;
    UPDATE field.parts_requests SET status = 'rejected', decision_note = nullif(btrim(p_note), ''), decided_by = auth.uid(), decided_at = now() WHERE id = r.id;
    PERFORM field.parts_notify(p_tenant, v_user, 'Parts request turned down: ' || v_item,
      'Request ' || r.number || ' was turned down' || coalesce(': ' || nullif(btrim(p_note), ''), '.'), 'field-parts:' || r.id || ':rejected');
    RETURN jsonb_build_object('id', r.id, 'status', 'rejected');
  ELSIF p_action IN ('approve', 'hand_over') THEN
    IF r.status = 'requested' THEN
      UPDATE field.parts_requests SET status = 'approved', decision_note = nullif(btrim(p_note), ''), decided_by = auth.uid(), decided_at = now() WHERE id = r.id;
    ELSIF r.status <> 'approved' THEN
      RAISE EXCEPTION 'This request is already closed';
    END IF;
    IF p_action = 'hand_over' THEN
      v_result := field.parts_request_move(p_tenant, r.id);
    END IF;
    PERFORM field.parts_notify(p_tenant, v_user,
      CASE WHEN (v_result->>'moved')::boolean THEN 'Parts ready: ' ELSE 'Parts request approved: ' END || r.quantity || ' x ' || v_item,
      'Request ' || r.number || CASE WHEN (v_result->>'moved')::boolean THEN ' was handed over and the stock moved.'
        WHEN v_result->>'flag' IS NOT NULL THEN ' was approved, but: ' || (v_result->>'flag') ELSE ' was approved.' END,
      'field-parts:' || r.id || ':' || CASE WHEN (v_result->>'moved')::boolean THEN 'done' ELSE 'approved' END);
    RETURN jsonb_build_object('id', r.id, 'status', (SELECT status FROM field.parts_requests WHERE id = r.id)) || v_result;
  END IF;
  RAISE EXCEPTION 'Unknown action';
END $function$;

-- Requests list plus what the form needs. p_status: 'open' (default), 'done', 'all'
CREATE OR REPLACE FUNCTION field.parts_requests_list(p_tenant uuid, p_status text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_status text := coalesce(nullif(p_status, ''), 'open');
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN jsonb_build_object(
    'requests', coalesce((SELECT jsonb_agg(x ORDER BY x->>'created_at' DESC) FROM (
      SELECT jsonb_build_object('id', r.id, 'number', r.number, 'kind', r.kind, 'status', r.status, 'flag', r.flag,
        'quantity', r.quantity, 'note', r.note, 'decision_note', r.decision_note, 'created_at', r.created_at, 'done_at', r.done_at,
        'mine', r.created_by = auth.uid(),
        'item', jsonb_build_object('id', i.id, 'name', i.name, 'sku', i.sku, 'unit', i.unit),
        'technician', jsonb_build_object('id', t.id, 'name', t.display_name),
        'job', CASE WHEN j.id IS NOT NULL THEN jsonb_build_object('id', j.id, 'label', field.label(j.number), 'title', j.title) END,
        'from', lf.name, 'to', coalesce(lt.name, CASE WHEN r.kind = 'request' THEN (SELECT name FROM inventory.locations WHERE id = t.van_location_id) END),
        'from_stock', (SELECT quantity FROM inventory.stock_levels WHERE item_id = r.item_id AND location_id = r.from_location)) AS x
      FROM field.parts_requests r
      JOIN inventory.items i ON i.id = r.item_id
      JOIN field.technicians t ON t.id = r.technician_id
      LEFT JOIN field.jobs j ON j.id = r.job_id
      LEFT JOIN inventory.locations lf ON lf.id = r.from_location
      LEFT JOIN inventory.locations lt ON lt.id = r.to_location
      WHERE r.tenant_id = p_tenant
        AND (v_status = 'all' OR (v_status = 'open' AND r.status IN ('requested', 'approved'))
          OR (v_status = 'done' AND r.status IN ('done', 'rejected', 'cancelled')))
      ORDER BY r.created_at DESC LIMIT 200) q), '[]'),
    'technicians', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.display_name, 'van_location_id', t.van_location_id,
        'me', t.user_id = auth.uid()) ORDER BY lower(t.display_name))
      FROM field.technicians t WHERE t.tenant_id = p_tenant AND t.active), '[]'),
    'locations', coalesce((SELECT jsonb_agg(jsonb_build_object('id', l.id, 'name', l.name, 'is_main', l.is_main) ORDER BY NOT l.is_main, lower(l.name))
      FROM inventory.locations l WHERE l.tenant_id = p_tenant AND l.active AND l.kind = 'site'), '[]'),
    'jobs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', j.id, 'label', field.label(j.number), 'title', j.title, 'technician_id', j.technician_id)
        ORDER BY j.scheduled_start NULLS LAST, j.number DESC)
      FROM (SELECT * FROM field.jobs WHERE tenant_id = p_tenant AND status IN ('new', 'scheduled', 'travelling', 'on_site')
        ORDER BY scheduled_start NULLS LAST, number DESC LIMIT 200) j), '[]'));
END $function$;

-- Who carries a part: stock per van (with its technician) and per other place. Search by name, SKU or barcode.
CREATE OR REPLACE FUNCTION field.part_carriers(p_tenant uuid, p_search text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_search text := nullif(btrim(coalesce(p_search, '')), '');
BEGIN
  PERFORM field.require_member(p_tenant);
  IF v_search IS NULL THEN RETURN '[]'; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'sku', i.sku, 'unit', i.unit,
      'places', coalesce((SELECT jsonb_agg(jsonb_build_object('location_id', l.id, 'location', l.name, 'is_main', l.is_main,
          'quantity', sl.quantity, 'technician_id', t.id, 'technician', t.display_name) ORDER BY t.id IS NULL, sl.quantity DESC)
        FROM inventory.stock_levels sl JOIN inventory.locations l ON l.id = sl.location_id
        LEFT JOIN field.technicians t ON t.van_location_id = l.id AND t.tenant_id = p_tenant AND t.active
        WHERE sl.item_id = i.id AND sl.quantity > 0 AND l.kind = 'site'), '[]')) ORDER BY lower(i.name))
    FROM (SELECT * FROM inventory.items WHERE tenant_id = p_tenant
      AND (name ILIKE '%' || v_search || '%' OR coalesce(sku, '') ILIKE '%' || v_search || '%' OR coalesce(barcode, '') = v_search)
      ORDER BY lower(name) LIMIT 20) i), '[]');
END $function$;

-- Technicians who already carry the parts a job needs (from its price-book services and open parts requests),
-- best covered first. For booking screens and, later, field.suggest_best.
CREATE OR REPLACE FUNCTION field.techs_with_parts(p_tenant uuid, p_job uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  j field.jobs;
  needs jsonb;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object('item_id', n.item_id, 'name', i.name, 'quantity', n.qty) ORDER BY lower(i.name)), '[]') INTO needs
  FROM (SELECT item_id, max(qty) AS qty FROM (
      SELECT m.item_id, sum(m.quantity * coalesce(l.quantity, 1)) AS qty
      FROM field.job_lines l JOIN field.pb_service_materials m ON m.service_id = l.service_id AND m.tenant_id = p_tenant
      WHERE l.job_id = j.id GROUP BY m.item_id
      UNION ALL
      SELECT r.item_id, sum(r.quantity) FROM field.parts_requests r
      WHERE r.job_id = j.id AND r.kind = 'request' AND r.status IN ('requested', 'approved') GROUP BY r.item_id) u
    GROUP BY item_id) n JOIN inventory.items i ON i.id = n.item_id;

  RETURN jsonb_build_object('needs', needs, 'technicians', coalesce((
    SELECT jsonb_agg(x ORDER BY (x->>'missing')::int, (x->>'has')::int DESC, x->>'name') FROM (
      SELECT jsonb_build_object('technician_id', t.id, 'name', t.display_name, 'van', t.van_location_id IS NOT NULL,
        'has', count(*) FILTER (WHERE coalesce(sl.quantity, 0) >= (nd->>'quantity')::numeric),
        'missing', count(*) FILTER (WHERE coalesce(sl.quantity, 0) < (nd->>'quantity')::numeric),
        'items', coalesce(jsonb_agg(jsonb_build_object('item_id', nd->>'item_id', 'name', nd->>'name', 'needed', (nd->>'quantity')::numeric,
          'in_van', coalesce(sl.quantity, 0)) ORDER BY lower(nd->>'name')) FILTER (WHERE nd IS NOT NULL), '[]')) AS x
      FROM field.technicians t
      CROSS JOIN LATERAL jsonb_array_elements(needs) nd
      LEFT JOIN inventory.stock_levels sl ON sl.location_id = t.van_location_id AND sl.item_id = (nd->>'item_id')::uuid
      WHERE t.tenant_id = p_tenant AND t.active
      GROUP BY t.id) q), '[]'));
END $function$;

-- ============================================================ 2. Field crews
CREATE TABLE IF NOT EXISTS field.field_crews (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  lead_id uuid REFERENCES field.technicians(id) ON DELETE SET NULL,
  vehicle text CHECK (vehicle IS NULL OR length(vehicle) <= 120),
  equipment text CHECK (equipment IS NULL OR length(equipment) <= 500),
  notes text CHECK (notes IS NULL OR length(notes) <= 1000),
  active boolean NOT NULL DEFAULT true,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS field_crews_name_idx ON field.field_crews (tenant_id, lower(btrim(name)));
CREATE TABLE IF NOT EXISTS field.field_crew_members (
  crew_id uuid NOT NULL REFERENCES field.field_crews(id) ON DELETE CASCADE,
  technician_id uuid NOT NULL REFERENCES field.technicians(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  PRIMARY KEY (crew_id, technician_id)
);
CREATE INDEX IF NOT EXISTS field_crew_members_tech_idx ON field.field_crew_members (technician_id);
-- The crew a job is booked to. Members other than the job's technician (the lead) are blocked for the job's time.
ALTER TABLE field.jobs ADD COLUMN IF NOT EXISTS crew_id uuid REFERENCES field.field_crews(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS jobs_crew_idx ON field.jobs (crew_id) WHERE crew_id IS NOT NULL;

ALTER TABLE field.field_crews ENABLE ROW LEVEL SECURITY;
ALTER TABLE field.field_crew_members ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON field.field_crews;
CREATE POLICY tenant_rows ON field.field_crews FOR SELECT USING (field.is_member(tenant_id));
DROP POLICY IF EXISTS tenant_rows ON field.field_crew_members;
CREATE POLICY tenant_rows ON field.field_crew_members FOR SELECT USING (field.is_member(tenant_id));
REVOKE ALL ON field.field_crews, field.field_crew_members FROM anon;
GRANT SELECT ON field.field_crews, field.field_crew_members TO authenticated;

-- A job handed to one technician outside crew booking is no longer a crew job
CREATE OR REPLACE FUNCTION field.crew_job_sync()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
BEGIN
  IF NEW.crew_id IS NOT NULL AND NEW.technician_id IS DISTINCT FROM OLD.technician_id AND NEW.crew_id IS NOT DISTINCT FROM OLD.crew_id THEN
    NEW.crew_id := NULL;
  END IF;
  RETURN NEW;
END $function$;
DROP TRIGGER IF EXISTS crew_job_sync ON field.jobs;
CREATE TRIGGER crew_job_sync BEFORE UPDATE OF technician_id ON field.jobs
  FOR EACH ROW EXECUTE FUNCTION field.crew_job_sync();

-- Busy time now also counts crew jobs a technician is booked on as a member (same as before otherwise)
-- Keeps 7020's shift/time-off blocks and adds crew jobs.
CREATE OR REPLACE FUNCTION field.busy_of(p_tenant uuid, p_tech uuid, p_from timestamp with time zone, p_to timestamp with time zone, p_job uuid)
 RETURNS TABLE(starts_at timestamp with time zone, ends_at timestamp with time zone, kind text, label text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  WITH t AS (SELECT user_id FROM field.technicians WHERE id = p_tech AND tenant_id = p_tenant),
  z AS (SELECT field.zone(p_tenant) AS zone),
  days AS (
    SELECT d::date AS day, z.zone FROM z, generate_series((p_from AT TIME ZONE z.zone)::date, (p_to AT TIME ZONE z.zone)::date, interval '1 day') d
    WHERE p_from IS NOT NULL AND p_to IS NOT NULL AND p_to - p_from <= interval '62 days'
      AND EXISTS (SELECT 1 FROM field.tech_hours h WHERE h.technician_id = p_tech AND h.tenant_id = p_tenant)),
  off AS (
    SELECT (days.day::timestamp AT TIME ZONE days.zone) AS s,
      ((days.day + coalesce(h.starts, time '24:00'))::timestamp AT TIME ZONE days.zone) AS e
    FROM days LEFT JOIN field.tech_hours h ON h.technician_id = p_tech AND h.weekday = extract(isodow FROM days.day)::smallint
    UNION ALL
    SELECT ((days.day + h.ends)::timestamp AT TIME ZONE days.zone), ((days.day + 1)::timestamp AT TIME ZONE days.zone)
    FROM days JOIN field.tech_hours h ON h.technician_id = p_tech AND h.weekday = extract(isodow FROM days.day)::smallint)
  SELECT j.scheduled_start, j.scheduled_end, 'job', field.label(j.number) || ' ' || j.title
    FROM field.jobs j
    WHERE j.tenant_id = p_tenant AND j.technician_id = p_tech AND j.id IS DISTINCT FROM p_job
      AND j.status IN ('scheduled', 'travelling', 'on_site')
      AND j.scheduled_start < p_to AND j.scheduled_end > p_from
  UNION ALL
  SELECT j.scheduled_start, j.scheduled_end, 'job', field.label(j.number) || ' ' || j.title || ' (crew)'
    FROM field.jobs j JOIN field.field_crew_members cm ON cm.crew_id = j.crew_id AND cm.technician_id = p_tech
    WHERE j.tenant_id = p_tenant AND j.technician_id IS DISTINCT FROM p_tech AND j.id IS DISTINCT FROM p_job
      AND j.status IN ('scheduled', 'travelling', 'on_site')
      AND j.scheduled_start < p_to AND j.scheduled_end > p_from
  UNION ALL
  SELECT b.starts_at, b.blocked_until, 'booking', 'Booking: ' || b.customer_name
    FROM scheduler.bookings b JOIN t ON t.user_id = b.staff_id
    WHERE b.tenant_id = p_tenant AND b.status = 'booked' AND b.starts_at < p_to AND b.blocked_until > p_from
  UNION ALL
  SELECT m.starts_at, m.starts_at + m.duration_minutes * interval '1 minute', 'meeting', 'Meeting: ' || m.title
    FROM scheduler.meetings m JOIN t ON t.user_id = m.host_id
    WHERE m.tenant_id = p_tenant AND m.status <> 'cancelled' AND m.starts_at < p_to
      AND m.starts_at + m.duration_minutes * interval '1 minute' > p_from
  UNION ALL
  SELECT bb.starts_at, bb.ends_at, 'busy', 'Busy in their calendar'
    FROM scheduler.busy_blocks bb JOIN t ON t.user_id = bb.user_id
    WHERE bb.tenant_id = p_tenant AND bb.starts_at < p_to AND bb.ends_at > p_from
  UNION ALL
  SELECT off.s, off.e, 'off_shift', 'Outside working hours' FROM off WHERE off.e > off.s AND off.s < p_to AND off.e > p_from
  UNION ALL
  SELECT (o.starts_on::timestamp AT TIME ZONE z.zone), ((o.ends_on + 1)::timestamp AT TIME ZONE z.zone), 'time_off',
      'Time off' || coalesce(': ' || nullif(btrim(o.reason), ''), '')
    FROM field.tech_time_off o, z
    WHERE o.tenant_id = p_tenant AND o.technician_id = p_tech
      AND (o.starts_on::timestamp AT TIME ZONE z.zone) < p_to AND ((o.ends_on + 1)::timestamp AT TIME ZONE z.zone) > p_from;
$function$;

-- p_data: name, lead_id, vehicle, equipment, notes, active, members (array of technician ids; the lead is always a member)
CREATE OR REPLACE FUNCTION field.crew_save(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_id uuid;
  v_lead uuid := nullif(p_data->>'lead_id', '')::uuid;
  v_members uuid[];
  v_name text := btrim(coalesce(p_data->>'name', ''));
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF v_name = '' OR length(v_name) > 80 THEN RAISE EXCEPTION 'Give the crew a name (up to 80 characters)'; END IF;
  IF jsonb_typeof(coalesce(p_data->'members', '[]')) <> 'array' THEN RAISE EXCEPTION 'Choose the crew members'; END IF;
  SELECT coalesce(array_agg(DISTINCT x::uuid), '{}') INTO v_members
    FROM jsonb_array_elements_text(coalesce(p_data->'members', '[]')) x WHERE x ~* '^[0-9a-f-]{36}$';
  IF v_lead IS NULL THEN RAISE EXCEPTION 'Choose a crew lead'; END IF;
  IF NOT v_lead = ANY (v_members) THEN v_members := v_members || v_lead; END IF;
  IF cardinality(v_members) < 2 THEN RAISE EXCEPTION 'A crew needs at least two people'; END IF;
  IF cardinality(v_members) > 20 THEN RAISE EXCEPTION 'A crew can have at most 20 people'; END IF;
  IF (SELECT count(*) FROM field.technicians WHERE tenant_id = p_tenant AND active AND id = ANY (v_members)) <> cardinality(v_members) THEN
    RAISE EXCEPTION 'Technician not found';
  END IF;
  IF EXISTS (SELECT 1 FROM field.field_crews WHERE tenant_id = p_tenant AND lower(btrim(name)) = lower(v_name) AND id IS DISTINCT FROM p_id) THEN
    RAISE EXCEPTION 'There is already a crew called %', v_name;
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO field.field_crews (tenant_id, name, lead_id, vehicle, equipment, notes, active)
    VALUES (p_tenant, v_name, v_lead, nullif(btrim(p_data->>'vehicle'), ''), nullif(btrim(p_data->>'equipment'), ''),
      nullif(btrim(p_data->>'notes'), ''), coalesce((p_data->>'active')::boolean, true))
    RETURNING id INTO v_id;
  ELSE
    UPDATE field.field_crews SET name = v_name, lead_id = v_lead, vehicle = nullif(btrim(p_data->>'vehicle'), ''),
      equipment = nullif(btrim(p_data->>'equipment'), ''), notes = nullif(btrim(p_data->>'notes'), ''),
      active = coalesce((p_data->>'active')::boolean, active), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Crew not found'; END IF;
    DELETE FROM field.field_crew_members WHERE crew_id = v_id AND NOT (technician_id = ANY (v_members));
  END IF;
  INSERT INTO field.field_crew_members (crew_id, technician_id, tenant_id)
  SELECT v_id, m, p_tenant FROM unnest(v_members) m ON CONFLICT DO NOTHING;
  RETURN jsonb_build_object('id', v_id);
END $function$;

CREATE OR REPLACE FUNCTION field.crew_delete(p_tenant uuid, p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_manager(p_tenant);
  -- Upcoming crew jobs stay with their lead; members' blocked time is freed (jobs.crew_id is set to null)
  DELETE FROM field.field_crews WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Crew not found'; END IF;
END $function$;

CREATE OR REPLACE FUNCTION field.crews_list(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN jsonb_build_object(
    'crews', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'lead_id', c.lead_id,
        'lead', (SELECT display_name FROM field.technicians WHERE id = c.lead_id),
        'vehicle', c.vehicle, 'equipment', c.equipment, 'notes', c.notes, 'active', c.active,
        'members', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.display_name) ORDER BY t.id <> c.lead_id, lower(t.display_name))
          FROM field.field_crew_members m JOIN field.technicians t ON t.id = m.technician_id WHERE m.crew_id = c.id), '[]'),
        'upcoming', coalesce((SELECT jsonb_agg(jsonb_build_object('id', j.id, 'label', field.label(j.number), 'title', j.title,
            'starts_at', j.scheduled_start, 'ends_at', j.scheduled_end) ORDER BY j.scheduled_start)
          FROM (SELECT * FROM field.jobs WHERE crew_id = c.id AND status IN ('scheduled', 'travelling', 'on_site')
            AND scheduled_end > now() ORDER BY scheduled_start LIMIT 10) j), '[]'))
      ORDER BY NOT c.active, lower(c.name))
      FROM field.field_crews c WHERE c.tenant_id = p_tenant), '[]'),
    'technicians', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.display_name) ORDER BY lower(t.display_name))
      FROM field.technicians t WHERE t.tenant_id = p_tenant AND t.active), '[]'),
    'jobs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', j.id, 'label', field.label(j.number), 'title', j.title,
        'estimated_minutes', j.estimated_minutes, 'crew_id', j.crew_id, 'scheduled_start', j.scheduled_start))
      FROM (SELECT * FROM field.jobs WHERE tenant_id = p_tenant AND status IN ('new', 'scheduled')
        ORDER BY scheduled_start NULLS FIRST, number DESC LIMIT 200) j), '[]'));
END $function$;

-- Book a job to a crew: the lead becomes the job's technician and every other member's time is blocked.
-- Checks everyone's busy time, leave, hours and certificates first; returns saved=false with warnings unless p_force.
CREATE OR REPLACE FUNCTION field.schedule_job_crew(p_tenant uuid, p_job uuid, p_crew uuid, p_date date, p_time time, p_minutes integer, p_force boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  c field.field_crews;
  j field.jobs;
  zone text := field.zone(p_tenant);
  v_minutes int;
  v_start timestamptz;
  v_end timestamptz;
  warnings jsonb := '[]';
  m record;
  w jsonb;
  missing text[];
  res jsonb;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO c FROM field.field_crews WHERE id = p_crew AND tenant_id = p_tenant;
  IF NOT FOUND OR NOT c.active THEN RAISE EXCEPTION 'Crew not found'; END IF;
  IF c.lead_id IS NULL OR NOT EXISTS (SELECT 1 FROM field.technicians WHERE id = c.lead_id AND active) THEN
    RAISE EXCEPTION 'Give % a lead first', c.name;
  END IF;
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;
  IF p_date IS NULL OR p_time IS NULL THEN RAISE EXCEPTION 'Choose a day and a time'; END IF;
  v_minutes := coalesce(p_minutes, j.estimated_minutes);
  IF v_minutes IS NULL OR v_minutes < 15 OR v_minutes > 1440 THEN RAISE EXCEPTION 'A job takes between 15 minutes and 24 hours'; END IF;
  v_start := (p_date + p_time) AT TIME ZONE zone;
  v_end := v_start + v_minutes * interval '1 minute';

  FOR m IN SELECT t.id, t.display_name FROM field.field_crew_members cm JOIN field.technicians t ON t.id = cm.technician_id
    WHERE cm.crew_id = c.id AND t.active ORDER BY t.id <> c.lead_id, lower(t.display_name) LOOP
    FOR w IN SELECT * FROM jsonb_array_elements(field.conflicts(p_tenant, m.id, v_start, v_end, p_job)) LOOP
      -- Skills are a crew-wide matter; only report them for the lead to avoid noise
      CONTINUE WHEN w->>'kind' = 'skill' AND m.id <> c.lead_id;
      warnings := warnings || jsonb_build_object('kind', w->>'kind', 'technician', m.display_name,
        'message', CASE WHEN position(m.display_name IN w->>'message') > 0 THEN w->>'message' ELSE m.display_name || ': ' || (w->>'message') END);
    END LOOP;
    IF m.id = c.lead_id THEN
      missing := field.cert_gaps(m.id, j.required_certs, p_date);
      IF cardinality(missing) > 0 THEN
        warnings := warnings || jsonb_build_object('kind', 'cert', 'technician', m.display_name,
          'message', m.display_name || ' has no valid ' || array_to_string(missing, ', '));
      END IF;
    END IF;
  END LOOP;
  IF jsonb_array_length(warnings) > 0 AND NOT coalesce(p_force, false) THEN
    RETURN jsonb_build_object('saved', false, 'warnings', warnings);
  END IF;

  -- Schedule the lead first (a technician change clears any old crew), then mark the crew
  res := field.schedule_job(p_tenant, j.id, c.lead_id, p_date, p_time, v_minutes, true);
  UPDATE field.jobs SET crew_id = c.id WHERE id = j.id;
  INSERT INTO field.job_events (tenant_id, job_id, status, note)
  VALUES (p_tenant, j.id, 'scheduled', left('Booked to crew ' || c.name || ' ('
    || (SELECT string_agg(t.display_name, ', ' ORDER BY t.id <> c.lead_id, lower(t.display_name)) FROM field.field_crew_members cm
        JOIN field.technicians t ON t.id = cm.technician_id WHERE cm.crew_id = c.id AND t.active) || ')', 300));
  RETURN jsonb_build_object('saved', true, 'warnings', warnings, 'crew', c.name, 'job', res->'job');
END $function$;

-- ============================================================ grants
DO $grants$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'field.parts_request_save(uuid, jsonb)', 'field.parts_request_decide(uuid, uuid, text, text)', 'field.parts_requests_list(uuid, text)',
    'field.part_carriers(uuid, text)', 'field.techs_with_parts(uuid, uuid)',
    'field.crew_save(uuid, uuid, jsonb)', 'field.crew_delete(uuid, uuid)', 'field.crews_list(uuid)',
    'field.schedule_job_crew(uuid, uuid, uuid, date, time, integer, boolean)']
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $grants$;
REVOKE ALL ON FUNCTION field.crew_job_sync() FROM PUBLIC, anon, authenticated;

COMMIT;
