-- 815: Visitor sign-in in HR (/saas/hr/visitors). A reception desk log: who is visiting, from which company, how to reach
-- them, who they are seeing (a host from hr.employees, or the member who invited them), why (meeting, interview,
-- contractor, delivery or other), when they are expected, when they actually arrived and left, badge number, vehicle
-- registration, the safety briefing and NDA (each switched on in the visitor settings), notes and a status of expected,
-- on site, left or cancelled.
-- Who: every member pre-registers their own visitors and sees only the visitors they host or added. Reception (people
-- named in the visitor settings, or anyone Access gives hr.edit) and managers (owners, admins, hr.manage) sign people
-- in and out, sign in walk-ins, and see everything, including the fire roll call of everyone on site now.
-- Times are stored as timestamptz; today, the expected time and closing time are read in the workspace time zone
-- (visitor settings, else the rooms and desks time zone, else UTC).

CREATE TABLE IF NOT EXISTS hr.visitor_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  require_safety boolean NOT NULL DEFAULT false,
  safety_text text,
  require_nda boolean NOT NULL DEFAULT false,
  nda_text text,
  closing_time time NOT NULL DEFAULT '18:00',
  time_zone text,
  reception_user_ids uuid[] NOT NULL DEFAULT '{}',
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS hr.visitors (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  visitor_name text NOT NULL CHECK (btrim(visitor_name) <> ''),
  company text,
  phone text,
  email text,
  host_employee_id uuid REFERENCES hr.employees(id) ON DELETE SET NULL,
  host_user_id uuid,                                   -- the member who hosts (from the employee record, or the inviter)
  purpose text NOT NULL DEFAULT 'meeting' CHECK (purpose IN ('meeting', 'interview', 'contractor', 'delivery', 'other')),
  expected_date date,
  expected_time time,
  arrived_at timestamptz,
  left_at timestamptz,
  badge_number text,
  vehicle_reg text,
  safety_confirmed_at timestamptz,
  nda_signed_at timestamptz,
  notes text,
  status text NOT NULL DEFAULT 'expected' CHECK (status IN ('expected', 'on_site', 'left', 'cancelled')),
  walk_in boolean NOT NULL DEFAULT false,
  signed_in_by uuid,
  signed_out_by uuid,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (status <> 'on_site' OR arrived_at IS NOT NULL),
  CHECK (status <> 'left' OR (arrived_at IS NOT NULL AND left_at IS NOT NULL)),
  CHECK (left_at IS NULL OR arrived_at IS NULL OR left_at >= arrived_at),
  CHECK (expected_date IS NOT NULL OR arrived_at IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS visitors_day_idx ON hr.visitors (tenant_id, expected_date);
CREATE INDEX IF NOT EXISTS visitors_status_idx ON hr.visitors (tenant_id, status);
CREATE INDEX IF NOT EXISTS visitors_arrived_idx ON hr.visitors (tenant_id, arrived_at);
CREATE INDEX IF NOT EXISTS visitors_host_idx ON hr.visitors (host_user_id);
-- One badge per person on site at a time
CREATE UNIQUE INDEX IF NOT EXISTS visitors_badge_on_site_idx ON hr.visitors (tenant_id, lower(badge_number))
  WHERE status = 'on_site' AND badge_number IS NOT NULL;

ALTER TABLE hr.visitor_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.visitors ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.visitor_settings, hr.visitors FROM anon, authenticated;

-- 'manager' sets up visitor rules and sees everything; 'reception' signs people in and out and sees everything;
-- 'member' pre-registers and sees their own visitors
CREATE OR REPLACE FUNCTION hr.visitors_role(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  IF hr.is_manager(p_tenant) THEN RETURN 'manager'; END IF;
  IF access.base_role(p_tenant, auth.uid()) IS NOT NULL AND access.gate(p_tenant, 'hr.manage') = 'allow' THEN RETURN 'manager'; END IF;
  IF auth.uid() = ANY (coalesce((SELECT reception_user_ids FROM hr.visitor_settings WHERE tenant_id = p_tenant), '{}')) THEN RETURN 'reception'; END IF;
  IF access.base_role(p_tenant, auth.uid()) IS NOT NULL AND access.gate(p_tenant, 'hr.edit') = 'allow' THEN RETURN 'reception'; END IF;
  RETURN 'member';
END $$;

CREATE OR REPLACE FUNCTION hr.require_visitors_manager(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, true, hr.visitors_role(p_tenant) = 'manager', 'Only owners and admins can change the visitor settings');
END $$;

CREATE OR REPLACE FUNCTION hr.require_visitors_desk(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.visitors_role(p_tenant);
BEGIN
  PERFORM access.check(p_tenant, true, v_role IN ('manager', 'reception'), 'Only reception and managers sign visitors in and out');
  RETURN v_role;
END $$;

CREATE OR REPLACE FUNCTION hr.require_visitors_member(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.visitors_role(p_tenant);
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot register visitors');
  RETURN v_role;
END $$;

CREATE OR REPLACE FUNCTION hr.visitor_tz(p_tenant uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce((SELECT nullif(time_zone, '') FROM hr.visitor_settings WHERE tenant_id = p_tenant),
    (SELECT time_zone FROM hr.space_settings WHERE tenant_id = p_tenant), 'UTC');
$$;

-- Can the caller see this visit? Desk roles see all; members see visitors they host or added.
CREATE OR REPLACE FUNCTION hr.visitor_is_mine(v hr.visitors)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(v.host_user_id = auth.uid(), false) OR coalesce(v.created_by = auth.uid(), false)
    OR EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = v.host_employee_id AND e.user_id = auth.uid());
$$;

CREATE OR REPLACE FUNCTION hr.visitor_json(v hr.visitors, p_role text, p_tz text)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', v.id, 'visitor_name', v.visitor_name, 'company', v.company, 'phone', v.phone, 'email', v.email,
    'host_employee_id', v.host_employee_id, 'host_user_id', v.host_user_id,
    'host', coalesce((SELECT nullif(btrim(concat_ws(' ', e.first_name, e.last_name)), '') FROM hr.employees e WHERE e.id = v.host_employee_id),
      hr.member_name(v.host_user_id)),
    'host_phone', (SELECT e.phone FROM hr.employees e WHERE e.id = v.host_employee_id),
    'purpose', v.purpose, 'expected_date', v.expected_date, 'expected_time', to_char(v.expected_time, 'HH24:MI'),
    'arrived_at', v.arrived_at, 'left_at', v.left_at,
    'arrived_local', to_char(v.arrived_at AT TIME ZONE p_tz, 'YYYY-MM-DD"T"HH24:MI'),
    'left_local', to_char(v.left_at AT TIME ZONE p_tz, 'YYYY-MM-DD"T"HH24:MI'),
    'badge_number', v.badge_number, 'vehicle_reg', v.vehicle_reg,
    'safety_confirmed', v.safety_confirmed_at IS NOT NULL, 'nda_signed', v.nda_signed_at IS NOT NULL,
    'notes', v.notes, 'status', v.status, 'walk_in', v.walk_in,
    'signed_in_by', hr.member_name(v.signed_in_by), 'signed_out_by', hr.member_name(v.signed_out_by),
    'added_by', hr.member_name(v.created_by), 'is_mine', hr.visitor_is_mine(v),
    'can_edit', v.status IN ('expected', 'on_site') AND (p_role IN ('manager', 'reception') OR (v.status = 'expected' AND hr.visitor_is_mine(v))),
    'can_sign_in', v.status = 'expected' AND p_role IN ('manager', 'reception'),
    'can_sign_out', v.status = 'on_site' AND p_role IN ('manager', 'reception'),
    'can_cancel', v.status = 'expected' AND (p_role IN ('manager', 'reception') OR hr.visitor_is_mine(v)),
    'can_delete', p_role = 'manager' OR (v.status IN ('expected', 'cancelled') AND v.arrived_at IS NULL AND v.created_by = auth.uid()));
$$;

-- The Today view: settings, stats, today's expected visitors, everyone on site, and the host list
CREATE OR REPLACE FUNCTION hr.visitors_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.visitors_role(p_tenant); v_tz text := hr.visitor_tz(p_tenant); v_now timestamp; v_today date;
  st hr.visitor_settings; v_close time; v_all boolean; v_my_emp uuid;
BEGIN
  v_now := (now() AT TIME ZONE v_tz)::timestamp(0);
  v_today := v_now::date;
  v_all := v_role IN ('manager', 'reception');
  SELECT * INTO st FROM hr.visitor_settings WHERE tenant_id = p_tenant;
  v_close := coalesce(st.closing_time, '18:00');
  SELECT id INTO v_my_emp FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid() ORDER BY end_date NULLS FIRST LIMIT 1;
  RETURN jsonb_build_object(
    'role', v_role, 'me', auth.uid(), 'my_employee_id', v_my_emp, 'today', v_today, 'now', to_char(v_now, 'YYYY-MM-DD"T"HH24:MI'),
    'settings', jsonb_build_object('require_safety', coalesce(st.require_safety, false), 'safety_text', st.safety_text,
      'require_nda', coalesce(st.require_nda, false), 'nda_text', st.nda_text, 'closing_time', to_char(v_close, 'HH24:MI'),
      'time_zone', v_tz, 'time_zone_set', st.time_zone IS NOT NULL,
      'reception_user_ids', CASE WHEN v_role = 'manager' THEN to_jsonb(coalesce(st.reception_user_ids, '{}')) ELSE '[]'::jsonb END),
    'after_closing', v_now::time >= v_close,
    'expected', coalesce((SELECT jsonb_agg(hr.visitor_json(v, v_role, v_tz) ORDER BY v.expected_time NULLS LAST, v.visitor_name)
      FROM hr.visitors v WHERE v.tenant_id = p_tenant AND v.status = 'expected' AND v.expected_date = v_today
        AND (v_all OR hr.visitor_is_mine(v))), '[]'::jsonb),
    'overdue', coalesce((SELECT jsonb_agg(hr.visitor_json(v, v_role, v_tz) ORDER BY v.expected_date, v.expected_time NULLS LAST)
      FROM hr.visitors v WHERE v.tenant_id = p_tenant AND v.status = 'expected' AND v.expected_date < v_today
        AND v.expected_date >= v_today - 7 AND (v_all OR hr.visitor_is_mine(v))), '[]'::jsonb),
    'upcoming', coalesce((SELECT jsonb_agg(x.j ORDER BY x.d, x.t NULLS LAST) FROM (
        SELECT hr.visitor_json(v, v_role, v_tz) j, v.expected_date d, v.expected_time t FROM hr.visitors v
        WHERE v.tenant_id = p_tenant AND v.status = 'expected' AND v.expected_date > v_today AND (v_all OR hr.visitor_is_mine(v))
        ORDER BY v.expected_date, v.expected_time NULLS LAST LIMIT 100) x), '[]'::jsonb),
    'on_site', coalesce((SELECT jsonb_agg(hr.visitor_json(v, v_role, v_tz) ORDER BY v.arrived_at)
      FROM hr.visitors v WHERE v.tenant_id = p_tenant AND v.status = 'on_site' AND (v_all OR hr.visitor_is_mine(v))), '[]'::jsonb),
    'stats', jsonb_build_object(
      'expected_today', (SELECT count(*) FROM hr.visitors v WHERE v.tenant_id = p_tenant AND v.status = 'expected' AND v.expected_date = v_today
        AND (v_all OR hr.visitor_is_mine(v))),
      'on_site_now', (SELECT count(*) FROM hr.visitors v WHERE v.tenant_id = p_tenant AND v.status = 'on_site' AND (v_all OR hr.visitor_is_mine(v))),
      'signed_in_today', (SELECT count(*) FROM hr.visitors v WHERE v.tenant_id = p_tenant AND v.arrived_at IS NOT NULL
        AND (v.arrived_at AT TIME ZONE v_tz)::date = v_today AND (v_all OR hr.visitor_is_mine(v))),
      'after_closing', (SELECT count(*) FROM hr.visitors v WHERE v.tenant_id = p_tenant AND v.status = 'on_site' AND (v_all OR hr.visitor_is_mine(v))
        AND ((v.arrived_at AT TIME ZONE v_tz)::date < v_today OR v_now::time >= v_close))),
    'hosts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'user_id', e.user_id,
        'name', btrim(concat_ws(' ', e.first_name, e.last_name)), 'job_title', e.job_title, 'is_me', e.user_id = auth.uid())
        ORDER BY e.first_name, e.last_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= v_today)), '[]'::jsonb),
    'people', CASE WHEN v_role = 'manager' THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.user_id, 'name', hr.member_name(m.user_id),
        'email', u.email, 'role', m.role, 'is_me', m.user_id = auth.uid()) ORDER BY hr.member_name(m.user_id))
      FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant), '[]'::jsonb) ELSE '[]'::jsonb END
  );
END $$;

-- History: search by visitor, company, host, badge or vehicle, between two days (by expected or arrival day), by status
CREATE OR REPLACE FUNCTION hr.visitors_history(p_tenant uuid, p_search text DEFAULT NULL, p_from date DEFAULT NULL, p_to date DEFAULT NULL, p_status text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.visitors_role(p_tenant); v_tz text := hr.visitor_tz(p_tenant); v_all boolean;
  v_q text := nullif(btrim(coalesce(p_search, '')), ''); v_rows jsonb; v_total int;
BEGIN
  v_all := v_role IN ('manager', 'reception');
  IF p_from IS NOT NULL AND p_to IS NOT NULL AND p_to < p_from THEN RAISE EXCEPTION 'The end day must be on or after the start day'; END IF;
  IF p_status IS NOT NULL AND p_status <> '' AND p_status NOT IN ('expected', 'on_site', 'left', 'cancelled') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  WITH f AS (
    SELECT v AS rec, v.created_at, coalesce((v.arrived_at AT TIME ZONE v_tz)::date, v.expected_date) AS day FROM hr.visitors v
    LEFT JOIN hr.employees e ON e.id = v.host_employee_id
    WHERE v.tenant_id = p_tenant AND (v_all OR hr.visitor_is_mine(v))
      AND (nullif(p_status, '') IS NULL OR v.status = p_status)
      AND (p_from IS NULL OR coalesce((v.arrived_at AT TIME ZONE v_tz)::date, v.expected_date) >= p_from)
      AND (p_to IS NULL OR coalesce((v.arrived_at AT TIME ZONE v_tz)::date, v.expected_date) <= p_to)
      AND (v_q IS NULL OR concat_ws(' ', v.visitor_name, v.company, v.email, v.phone, v.badge_number, v.vehicle_reg,
            e.first_name, e.last_name, hr.member_name(v.host_user_id)) ILIKE '%' || v_q || '%')
  )
  SELECT (SELECT count(*) FROM f),
    coalesce((SELECT jsonb_agg(x.j ORDER BY x.day DESC, x.created_at DESC) FROM (
      SELECT hr.visitor_json(f.rec, v_role, v_tz) AS j, f.day, f.created_at FROM f ORDER BY f.day DESC, f.created_at DESC LIMIT 500) x), '[]'::jsonb)
  INTO v_total, v_rows;
  RETURN jsonb_build_object('rows', v_rows, 'total', coalesce(v_total, 0), 'limited', coalesce(v_total, 0) > 500);
END $$;

-- Pre-register a visitor, change one, or sign in a walk-in (p_data.sign_in = true, reception and managers only)
CREATE OR REPLACE FUNCTION hr.visitor_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.require_visitors_member(p_tenant); v_tz text := hr.visitor_tz(p_tenant);
  v_id uuid := nullif(p_data->>'id', '')::uuid; old hr.visitors; st hr.visitor_settings;
  v_name text := btrim(left(coalesce(p_data->>'visitor_name', ''), 120));
  v_purpose text := coalesce(nullif(p_data->>'purpose', ''), 'meeting');
  v_emp uuid := nullif(p_data->>'host_employee_id', '')::uuid; v_host uuid := nullif(p_data->>'host_user_id', '')::uuid;
  v_date date := nullif(p_data->>'expected_date', '')::date; v_time time := nullif(p_data->>'expected_time', '')::time;
  v_email text := nullif(lower(btrim(left(p_data->>'email', 200))), ''); v_phone text := nullif(btrim(left(p_data->>'phone', 40)), '');
  v_badge text := nullif(btrim(left(p_data->>'badge_number', 40)), ''); v_reg text := nullif(upper(btrim(left(p_data->>'vehicle_reg', 20))), '');
  v_sign_in boolean := coalesce((p_data->>'sign_in')::boolean, false); v_desk boolean; v_today date; v_emp_user uuid;
BEGIN
  v_desk := v_role IN ('manager', 'reception');
  v_today := (now() AT TIME ZONE v_tz)::date;
  SELECT * INTO st FROM hr.visitor_settings WHERE tenant_id = p_tenant;
  IF v_id IS NOT NULL THEN
    SELECT * INTO old FROM hr.visitors WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'That visitor was not found'; END IF;
    IF old.status IN ('left', 'cancelled') THEN RAISE EXCEPTION 'This visit is closed, so it cannot be changed'; END IF;
    IF NOT v_desk AND NOT (old.status = 'expected' AND hr.visitor_is_mine(old)) THEN
      RAISE EXCEPTION 'You can only change visitors you are expecting' USING ERRCODE = '42501';
    END IF;
    v_sign_in := false;
  END IF;
  IF v_sign_in AND NOT v_desk THEN
    PERFORM access.check(p_tenant, true, false, 'Only reception and managers sign visitors in and out');
  END IF;

  IF v_name = '' THEN RAISE EXCEPTION 'Enter the visitor''s name'; END IF;
  IF v_purpose NOT IN ('meeting', 'interview', 'contractor', 'delivery', 'other') THEN RAISE EXCEPTION 'Choose a meeting, interview, contractor, delivery or other'; END IF;
  IF v_email IS NOT NULL AND v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'That email address does not look right'; END IF;

  -- Host: an employee, else a member. Members can only host their own visitors.
  IF v_emp IS NOT NULL THEN
    SELECT user_id INTO v_emp_user FROM hr.employees WHERE id = v_emp AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'That host was not found in the employee list'; END IF;
    v_host := coalesce(v_emp_user, v_host);
  END IF;
  IF NOT v_desk THEN
    IF v_emp IS NOT NULL AND v_emp_user IS DISTINCT FROM auth.uid() THEN
      RAISE EXCEPTION 'You can only pre-register your own visitors. Reception can register visitors for other people' USING ERRCODE = '42501';
    END IF;
    v_host := auth.uid();
    IF v_emp IS NULL THEN
      SELECT id INTO v_emp FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid() ORDER BY end_date NULLS FIRST LIMIT 1;
    END IF;
  END IF;
  IF v_host IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_host) THEN
    RAISE EXCEPTION 'That host is not in this workspace';
  END IF;
  IF v_emp IS NULL AND v_host IS NULL AND v_purpose <> 'delivery' THEN RAISE EXCEPTION 'Choose who the visitor is here to see'; END IF;

  IF v_sign_in THEN
    v_date := coalesce(v_date, v_today);
    IF coalesce(st.require_safety, false) AND NOT coalesce((p_data->>'safety_confirmed')::boolean, false) THEN
      RAISE EXCEPTION 'Confirm the visitor has had the safety briefing';
    END IF;
    IF coalesce(st.require_nda, false) AND NOT coalesce((p_data->>'nda_signed')::boolean, false) THEN
      RAISE EXCEPTION 'Confirm the visitor has signed the NDA';
    END IF;
  ELSE
    IF v_date IS NULL THEN RAISE EXCEPTION 'Choose the day the visitor is expected'; END IF;
    IF v_id IS NULL AND v_date < v_today THEN RAISE EXCEPTION 'The expected day has passed. Pick today or a later day'; END IF;
  END IF;
  IF v_date > v_today + 366 THEN RAISE EXCEPTION 'Pre-register up to a year ahead'; END IF;
  IF v_badge IS NOT NULL AND EXISTS (SELECT 1 FROM hr.visitors WHERE tenant_id = p_tenant AND status = 'on_site'
       AND lower(badge_number) = lower(v_badge) AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'Badge % is already given to someone on site', v_badge;
  END IF;

  IF v_id IS NULL THEN
    INSERT INTO hr.visitors (tenant_id, visitor_name, company, phone, email, host_employee_id, host_user_id, purpose, expected_date, expected_time,
        badge_number, vehicle_reg, notes, status, walk_in, arrived_at, signed_in_by, safety_confirmed_at, nda_signed_at)
      VALUES (p_tenant, v_name, nullif(btrim(left(p_data->>'company', 120)), ''), v_phone, v_email, v_emp, v_host, v_purpose, v_date,
        CASE WHEN v_sign_in THEN coalesce(v_time, (now() AT TIME ZONE v_tz)::time(0)) ELSE v_time END,
        v_badge, v_reg, nullif(btrim(left(p_data->>'notes', 2000)), ''),
        CASE WHEN v_sign_in THEN 'on_site' ELSE 'expected' END, v_sign_in,
        CASE WHEN v_sign_in THEN now() END, CASE WHEN v_sign_in THEN auth.uid() END,
        CASE WHEN v_sign_in AND coalesce((p_data->>'safety_confirmed')::boolean, false) THEN now() END,
        CASE WHEN v_sign_in AND coalesce((p_data->>'nda_signed')::boolean, false) THEN now() END)
      RETURNING id INTO v_id;
  ELSE
    UPDATE hr.visitors SET visitor_name = v_name, company = nullif(btrim(left(p_data->>'company', 120)), ''), phone = v_phone, email = v_email,
      host_employee_id = v_emp, host_user_id = v_host, purpose = v_purpose, expected_date = v_date, expected_time = v_time,
      badge_number = v_badge, vehicle_reg = v_reg, notes = nullif(btrim(left(p_data->>'notes', 2000)), ''), updated_at = now()
      WHERE id = v_id;
  END IF;
  RETURN v_id;
END $$;

-- Sign in an expected visitor (badge, vehicle and agreements can be filled in at the desk)
CREATE OR REPLACE FUNCTION hr.visitor_sign_in(p_tenant uuid, p_id uuid, p_data jsonb DEFAULT '{}'::jsonb)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.require_visitors_desk(p_tenant); v hr.visitors; st hr.visitor_settings;
  v_badge text := nullif(btrim(left(p_data->>'badge_number', 40)), ''); v_reg text := nullif(upper(btrim(left(p_data->>'vehicle_reg', 20))), '');
  v_safety boolean := coalesce((p_data->>'safety_confirmed')::boolean, false); v_nda boolean := coalesce((p_data->>'nda_signed')::boolean, false);
BEGIN
  SELECT * INTO v FROM hr.visitors WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That visitor was not found'; END IF;
  IF v.status = 'on_site' THEN RAISE EXCEPTION '% is already signed in', v.visitor_name; END IF;
  IF v.status <> 'expected' THEN RAISE EXCEPTION 'This visit is % so it cannot be signed in', CASE v.status WHEN 'left' THEN 'over' ELSE 'cancelled' END; END IF;
  SELECT * INTO st FROM hr.visitor_settings WHERE tenant_id = p_tenant;
  IF coalesce(st.require_safety, false) AND NOT v_safety AND v.safety_confirmed_at IS NULL THEN RAISE EXCEPTION 'Confirm the visitor has had the safety briefing'; END IF;
  IF coalesce(st.require_nda, false) AND NOT v_nda AND v.nda_signed_at IS NULL THEN RAISE EXCEPTION 'Confirm the visitor has signed the NDA'; END IF;
  v_badge := coalesce(v_badge, v.badge_number);
  IF v_badge IS NOT NULL AND EXISTS (SELECT 1 FROM hr.visitors WHERE tenant_id = p_tenant AND status = 'on_site'
       AND lower(badge_number) = lower(v_badge) AND id <> p_id) THEN
    RAISE EXCEPTION 'Badge % is already given to someone on site', v_badge;
  END IF;
  UPDATE hr.visitors SET status = 'on_site', arrived_at = now(), signed_in_by = auth.uid(), badge_number = v_badge,
    vehicle_reg = coalesce(v_reg, vehicle_reg),
    safety_confirmed_at = coalesce(safety_confirmed_at, CASE WHEN v_safety THEN now() END),
    nda_signed_at = coalesce(nda_signed_at, CASE WHEN v_nda THEN now() END), updated_at = now()
    WHERE id = p_id;
  RETURN true;
END $$;

-- Sign out one visitor, or everyone on site (p_id null) at the end of the day. Returns how many were signed out.
CREATE OR REPLACE FUNCTION hr.visitor_sign_out(p_tenant uuid, p_id uuid DEFAULT NULL)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.require_visitors_desk(p_tenant); v hr.visitors; n int;
BEGIN
  IF p_id IS NULL THEN
    UPDATE hr.visitors SET status = 'left', left_at = greatest(now(), arrived_at), signed_out_by = auth.uid(), updated_at = now()
      WHERE tenant_id = p_tenant AND status = 'on_site';
    GET DIAGNOSTICS n = ROW_COUNT;
    RETURN n;
  END IF;
  SELECT * INTO v FROM hr.visitors WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That visitor was not found'; END IF;
  IF v.status <> 'on_site' THEN RAISE EXCEPTION '% is not signed in', v.visitor_name; END IF;
  UPDATE hr.visitors SET status = 'left', left_at = greatest(now(), arrived_at), signed_out_by = auth.uid(), updated_at = now() WHERE id = p_id;
  RETURN 1;
END $$;

-- Cancel an expected visit: the host or whoever added it, reception or a manager
CREATE OR REPLACE FUNCTION hr.visitor_cancel(p_tenant uuid, p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.require_visitors_member(p_tenant); v hr.visitors;
BEGIN
  SELECT * INTO v FROM hr.visitors WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That visitor was not found'; END IF;
  IF v_role NOT IN ('manager', 'reception') AND NOT hr.visitor_is_mine(v) THEN
    PERFORM access.check(p_tenant, true, false, 'You can only cancel your own visitors');
  END IF;
  IF v.status <> 'expected' THEN RAISE EXCEPTION 'Only an expected visit can be cancelled'; END IF;
  UPDATE hr.visitors SET status = 'cancelled', updated_at = now() WHERE id = p_id;
  RETURN true;
END $$;

-- Delete a record: managers any record; others only an expected or cancelled visit they added that never arrived
CREATE OR REPLACE FUNCTION hr.visitor_delete(p_tenant uuid, p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.require_visitors_member(p_tenant); v hr.visitors;
BEGIN
  SELECT * INTO v FROM hr.visitors WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That visitor was not found'; END IF;
  IF NOT (v_role = 'manager' OR (v.status IN ('expected', 'cancelled') AND v.arrived_at IS NULL AND v.created_by = auth.uid())) THEN
    PERFORM access.check(p_tenant, true, false, 'You can delete only visits you added that never arrived. Owners and admins can delete any visit');
  END IF;
  DELETE FROM hr.visitors WHERE id = p_id;
  RETURN true;
END $$;

CREATE OR REPLACE FUNCTION hr.visitor_settings_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_tz text := nullif(btrim(coalesce(p_data->>'time_zone', '')), ''); v_close time := coalesce(nullif(p_data->>'closing_time', '')::time, '18:00');
  v_rec uuid[];
BEGIN
  PERFORM hr.require_visitors_manager(p_tenant);
  IF v_tz IS NOT NULL AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = v_tz) THEN
    RAISE EXCEPTION 'That time zone was not recognised, for example Europe/London';
  END IF;
  IF jsonb_typeof(p_data->'reception_user_ids') = 'array' THEN
    SELECT coalesce(array_agg(DISTINCT x::uuid), '{}') INTO v_rec FROM jsonb_array_elements_text(p_data->'reception_user_ids') x;
  ELSE v_rec := '{}'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(v_rec) u WHERE NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = u)) THEN
    RAISE EXCEPTION 'Everyone on reception must be a member of this workspace';
  END IF;
  INSERT INTO hr.visitor_settings (tenant_id, require_safety, safety_text, require_nda, nda_text, closing_time, time_zone, reception_user_ids)
    VALUES (p_tenant, coalesce((p_data->>'require_safety')::boolean, false), nullif(btrim(left(p_data->>'safety_text', 4000)), ''),
      coalesce((p_data->>'require_nda')::boolean, false), nullif(btrim(left(p_data->>'nda_text', 4000)), ''), v_close, v_tz, v_rec)
    ON CONFLICT (tenant_id) DO UPDATE SET require_safety = excluded.require_safety, safety_text = excluded.safety_text,
      require_nda = excluded.require_nda, nda_text = excluded.nda_text, closing_time = excluded.closing_time,
      time_zone = excluded.time_zone, reception_user_ids = excluded.reception_user_ids, updated_at = now();
  RETURN jsonb_build_object('closing_time', to_char(v_close, 'HH24:MI'), 'time_zone', coalesce(v_tz, hr.visitor_tz(p_tenant)));
END $$;

REVOKE ALL ON FUNCTION hr.visitors_role(uuid), hr.require_visitors_manager(uuid), hr.require_visitors_desk(uuid), hr.require_visitors_member(uuid),
  hr.visitor_tz(uuid), hr.visitor_is_mine(hr.visitors), hr.visitor_json(hr.visitors, text, text)
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.visitors_overview(uuid), hr.visitors_history(uuid, text, date, date, text), hr.visitor_save(uuid, jsonb),
  hr.visitor_sign_in(uuid, uuid, jsonb), hr.visitor_sign_out(uuid, uuid), hr.visitor_cancel(uuid, uuid), hr.visitor_delete(uuid, uuid),
  hr.visitor_settings_save(uuid, jsonb)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.visitors_overview(uuid), hr.visitors_history(uuid, text, date, date, text), hr.visitor_save(uuid, jsonb),
  hr.visitor_sign_in(uuid, uuid, jsonb), hr.visitor_sign_out(uuid, uuid), hr.visitor_cancel(uuid, uuid), hr.visitor_delete(uuid, uuid),
  hr.visitor_settings_save(uuid, jsonb)
  TO authenticated;

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
