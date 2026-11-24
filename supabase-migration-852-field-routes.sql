-- 852 Route planning for field jobs and deliveries
-- Page: /saas/field/routes (planner) and /saas/field/routes?driver=1 (driver view on a phone)
--
-- Stops are field.jobs (service visits and delivery drops both live there; drivers are field.technicians).
-- Ordering is nearest neighbour then 2-opt on straight-line (haversine) distance, with a large penalty for
-- every missed time window, so a window is kept where it can be and flagged where it can't.
-- No paid API and no map tiles. Stops without a map position are grouped by postcode or area instead.
--
-- Saving goes through the existing booking RPCs:
--   field.schedule_job(p_tenant, p_job, p_tech, p_date, p_time, p_minutes, p_force => true)  assign + time (sequence)
--   field.unschedule_job(p_tenant, p_job)                                                    back to the queue
-- field.route_plans / field.route_stops keep the saved order, start point and totals for the driver view.

-- ---------------------------------------------------------------- tables
CREATE TABLE IF NOT EXISTS field.route_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  avg_speed_kmh NUMERIC NOT NULL DEFAULT 40 CHECK (avg_speed_kmh BETWEEN 5 AND 130),
  return_to_base BOOLEAN NOT NULL DEFAULT true,
  default_capacity INT NOT NULL DEFAULT 8 CHECK (default_capacity BETWEEN 1 AND 100),
  unknown_leg_minutes INT NOT NULL DEFAULT 15 CHECK (unknown_leg_minutes BETWEEN 0 AND 120),
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS field.route_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_date DATE NOT NULL,
  technician_id UUID NOT NULL REFERENCES field.technicians(id) ON DELETE CASCADE,
  start_label TEXT CHECK (char_length(start_label) <= 200),
  start_lat NUMERIC CHECK (start_lat BETWEEN -90 AND 90),
  start_lng NUMERIC CHECK (start_lng BETWEEN -180 AND 180),
  start_min INT NOT NULL CHECK (start_min BETWEEN 0 AND 1439),
  end_min INT NOT NULL CHECK (end_min BETWEEN 1 AND 1440),
  capacity INT NOT NULL CHECK (capacity BETWEEN 1 AND 100),
  avg_speed_kmh NUMERIC NOT NULL CHECK (avg_speed_kmh BETWEEN 5 AND 130),
  return_to_base BOOLEAN NOT NULL DEFAULT true,
  method TEXT NOT NULL DEFAULT 'distance' CHECK (method IN ('distance', 'area', 'mixed')),
  total_km NUMERIC,
  total_minutes INT,
  violations INT NOT NULL DEFAULT 0,
  saved_by UUID,
  saved_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, plan_date, technician_id)
);

CREATE TABLE IF NOT EXISTS field.route_stops (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES field.route_plans(id) ON DELETE CASCADE,
  plan_date DATE NOT NULL,
  job_id UUID NOT NULL REFERENCES field.jobs(id) ON DELETE CASCADE,
  seq INT NOT NULL CHECK (seq >= 1),
  eta_min INT,
  leg_km NUMERIC,
  violated BOOLEAN NOT NULL DEFAULT false,
  UNIQUE (plan_id, seq),
  UNIQUE (tenant_id, plan_date, job_id)
);
CREATE INDEX IF NOT EXISTS route_plans_day ON field.route_plans (tenant_id, plan_date);
CREATE INDEX IF NOT EXISTS route_stops_plan ON field.route_stops (plan_id, seq);
CREATE INDEX IF NOT EXISTS route_stops_job ON field.route_stops (job_id);

ALTER TABLE field.route_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE field.route_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE field.route_stops ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON field.route_settings;
CREATE POLICY tenant_rows ON field.route_settings FOR SELECT USING (field.is_member(tenant_id));
DROP POLICY IF EXISTS tenant_rows ON field.route_plans;
CREATE POLICY tenant_rows ON field.route_plans FOR SELECT USING (field.is_member(tenant_id));
DROP POLICY IF EXISTS tenant_rows ON field.route_stops;
CREATE POLICY tenant_rows ON field.route_stops FOR SELECT USING (field.is_member(tenant_id));

-- ---------------------------------------------------------------- pure helpers
-- Great-circle distance in km
CREATE OR REPLACE FUNCTION field.route_hav(a_lat float8, a_lng float8, b_lat float8, b_lng float8)
RETURNS float8 LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = '' AS $$
  SELECT 6371.0088 * 2 * asin(least(1.0, sqrt(power(sin(radians(b_lat - a_lat) / 2), 2) +
    cos(radians(a_lat)) * cos(radians(b_lat)) * power(sin(radians(b_lng - a_lng) / 2), 2))))
$$;

-- Postcode or area from a free text address: UK outward code, a 4 to 6 digit postcode, else the last part
CREATE OR REPLACE FUNCTION field.route_area(p_address text)
RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE a text := upper(btrim(coalesce(p_address, ''))); m text[]; parts text[];
BEGIN
  IF a = '' THEN RETURN 'No address'; END IF;
  m := regexp_match(a, '\m([A-Z]{1,2}[0-9][A-Z0-9]?)\s*[0-9][A-Z]{2}\M');
  IF m IS NOT NULL THEN RETURN m[1]; END IF;
  m := regexp_match(a, '\m([0-9]{4,6})\M');
  IF m IS NOT NULL THEN RETURN m[1]; END IF;
  parts := regexp_split_to_array(a, '\s*,\s*');
  RETURN initcap(left(btrim(parts[array_length(parts, 1)]), 60));
END $$;

-- Score one order. Returns {km, finish minute, missed windows, late minutes}.
-- A stop with no position adds p_unknown minutes of travel and no distance.
CREATE OR REPLACE FUNCTION field.route_eval(la float8[], lo float8[], du int[], wf int[], wt int[], ord int[],
  s_la float8, s_lo float8, s_min float8, speed float8, ret boolean, unknown_min float8)
RETURNS float8[] LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE km float8 := 0; t float8 := s_min; viol int := 0; late float8 := 0; cla float8 := s_la; clo float8 := s_lo;
  k int; i int; leg float8;
BEGIN
  FOR k IN 1..coalesce(array_length(ord, 1), 0) LOOP
    i := ord[k];
    IF la[i] IS NULL THEN
      t := t + unknown_min;
    ELSE
      IF cla IS NOT NULL THEN leg := field.route_hav(cla, clo, la[i], lo[i]); km := km + leg; t := t + leg / speed * 60; END IF;
      cla := la[i]; clo := lo[i];
    END IF;
    IF wf[i] IS NOT NULL AND t < wf[i] THEN t := wf[i]; END IF;
    IF (wt[i] IS NOT NULL AND t > wt[i]) OR (wf[i] IS NOT NULL AND wf[i] >= 1440) THEN
      viol := viol + 1; late := late + greatest(0, t - coalesce(wt[i], t));
    END IF;
    t := t + coalesce(du[i], 0);
  END LOOP;
  IF ret AND s_la IS NOT NULL AND cla IS NOT NULL AND coalesce(array_length(ord, 1), 0) > 0 THEN
    leg := field.route_hav(cla, clo, s_la, s_lo); km := km + leg; t := t + leg / speed * 60;
  END IF;
  RETURN ARRAY[km, t, viol, late];
END $$;

-- 2-opt: reverse any stretch that lowers the cost (missed windows first, then late minutes, then km)
CREATE OR REPLACE FUNCTION field.route_two_opt(la float8[], lo float8[], du int[], wf int[], wt int[], ord int[],
  s_la float8, s_lo float8, s_min float8, speed float8, ret boolean, unknown_min float8)
RETURNS int[] LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE best int[] := ord; cand int[]; n int := coalesce(array_length(ord, 1), 0); e float8[]; bc float8; c float8;
  improved boolean := true; passes int := 0; i int; j int;
BEGIN
  IF n < 2 THEN RETURN ord; END IF;
  e := field.route_eval(la, lo, du, wf, wt, best, s_la, s_lo, s_min, speed, ret, unknown_min);
  bc := e[3] * 10000 + e[4] * 0.1 + e[1];
  WHILE improved AND passes < 40 LOOP
    improved := false; passes := passes + 1;
    FOR i IN 1..(n - 1) LOOP
      FOR j IN (i + 1)..n LOOP
        cand := best[1:i - 1] || (SELECT array_agg(best[x] ORDER BY x DESC) FROM generate_series(i, j) x) || best[j + 1:n];
        e := field.route_eval(la, lo, du, wf, wt, cand, s_la, s_lo, s_min, speed, ret, unknown_min);
        c := e[3] * 10000 + e[4] * 0.1 + e[1];
        IF c + 1e-9 < bc THEN best := cand; bc := c; improved := true; END IF;
      END LOOP;
    END LOOP;
  END LOOP;
  RETURN best;
END $$;

-- Order one route.
-- p_data: {start_lat, start_lng, start_min, speed, return_to_base, unknown_leg_minutes,
--          stops: [{id, lat, lng, minutes, win_from, win_to, area, locked}]}   (win_* are minutes of the day)
-- Locked stops (already under way or done) stay first, in the order given.
CREATE OR REPLACE FUNCTION field.route_sequence(p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE
  st jsonb := coalesce(p_data->'stops', '[]'); n int := jsonb_array_length(coalesce(p_data->'stops', '[]'));
  s_la float8 := (p_data->>'start_lat')::float8; s_lo float8 := (p_data->>'start_lng')::float8;
  s_min float8 := coalesce((p_data->>'start_min')::float8, 480);
  speed float8 := greatest(5, least(130, coalesce((p_data->>'speed')::float8, 40)));
  ret boolean := coalesce((p_data->>'return_to_base')::boolean, true);
  unk float8 := coalesce((p_data->>'unknown_leg_minutes')::float8, 15);
  ids text[] := '{}'; la float8[] := '{}'; lo float8[] := '{}'; du int[] := '{}'; wf int[] := '{}'; wt int[] := '{}'; ar text[] := '{}';
  lk boolean[] := '{}';
  locked int[] := '{}'; free int[] := '{}'; nopos int[] := '{}'; ident int[] := '{}';
  p_la float8; p_lo float8; p_min float8; e float8[]; i int; k int; cur int; best int; bd float8; d float8;
  used boolean[]; nn int[]; edf int[]; inp int[]; c1 int[]; c2 int[]; c3 int[]; pick int[]; pc float8; cc float8;
  final int[]; ein float8[]; efin float8[]; out jsonb := '[]'; t float8; cla float8; clo float8; leg float8; travel float8;
  arrive float8; wait float8; v boolean; late float8; method text;
BEGIN
  IF n > 120 THEN RAISE EXCEPTION 'A route can have up to 120 stops'; END IF;
  FOR i IN 0..n - 1 LOOP
    ids := ids || (st->i->>'id');
    la := la || CASE WHEN st->i->>'lat' ~ '^-?[0-9.]+$' AND st->i->>'lng' ~ '^-?[0-9.]+$' THEN (st->i->>'lat')::float8 END;
    lo := lo || CASE WHEN st->i->>'lat' ~ '^-?[0-9.]+$' AND st->i->>'lng' ~ '^-?[0-9.]+$' THEN (st->i->>'lng')::float8 END;
    du := du || greatest(0, coalesce((st->i->>'minutes')::int, 60));
    wf := wf || (st->i->>'win_from')::int;
    wt := wt || (st->i->>'win_to')::int;
    ar := ar || coalesce(nullif(st->i->>'area', ''), 'No address');
    lk := lk || coalesce((st->i->>'locked')::boolean, false);
    ident := ident || (i + 1);
    IF coalesce((st->i->>'locked')::boolean, false) THEN locked := locked || (i + 1);
    ELSIF la[i + 1] IS NULL THEN nopos := nopos || (i + 1);
    ELSE free := free || (i + 1); END IF;
  END LOOP;

  -- Where and when the free part of the route starts: after the locked stops
  p_la := s_la; p_lo := s_lo; p_min := s_min;
  IF array_length(locked, 1) > 0 THEN
    e := field.route_eval(la, lo, du, wf, wt, locked, s_la, s_lo, s_min, speed, false, unk);
    p_min := e[2];
    FOR k IN REVERSE array_length(locked, 1)..1 LOOP
      IF la[locked[k]] IS NOT NULL THEN p_la := la[locked[k]]; p_lo := lo[locked[k]]; EXIT; END IF;
    END LOOP;
  END IF;

  IF coalesce(array_length(free, 1), 0) > 1 THEN
    -- Candidate 1: nearest neighbour from the start (or from the earliest window when there is no start point)
    used := array_fill(false, ARRAY[n]); nn := '{}';
    IF p_la IS NULL THEN
      SELECT f INTO cur FROM unnest(free) f ORDER BY wf[f] NULLS LAST, f LIMIT 1;
      nn := ARRAY[cur]; used[cur] := true;
    ELSE cur := NULL; END IF;
    WHILE coalesce(array_length(nn, 1), 0) < array_length(free, 1) LOOP
      best := NULL; bd := NULL;
      FOREACH i IN ARRAY free LOOP
        IF NOT used[i] THEN
          d := CASE WHEN cur IS NULL THEN field.route_hav(p_la, p_lo, la[i], lo[i]) ELSE field.route_hav(la[cur], lo[cur], la[i], lo[i]) END;
          IF bd IS NULL OR d < bd THEN bd := d; best := i; END IF;
        END IF;
      END LOOP;
      nn := nn || best; used[best] := true; cur := best;
    END LOOP;
    c1 := field.route_two_opt(la, lo, du, wf, wt, nn, p_la, p_lo, p_min, speed, ret, unk);
    -- Candidate 2: earliest deadline first, then 2-opt, which keeps tight windows
    SELECT array_agg(f ORDER BY wt[f] NULLS LAST, wf[f] NULLS LAST, f) INTO edf FROM unnest(free) f;
    c2 := field.route_two_opt(la, lo, du, wf, wt, edf, p_la, p_lo, p_min, speed, ret, unk);
    -- Candidate 3: the order given, so the result is never worse than what came in
    c3 := free;
    pick := c3;
    e := field.route_eval(la, lo, du, wf, wt, c3, p_la, p_lo, p_min, speed, ret, unk); pc := e[3] * 10000 + e[4] * 0.1 + e[1];
    e := field.route_eval(la, lo, du, wf, wt, c1, p_la, p_lo, p_min, speed, ret, unk); cc := e[3] * 10000 + e[4] * 0.1 + e[1];
    IF cc + 1e-9 < pc THEN pick := c1; pc := cc; END IF;
    e := field.route_eval(la, lo, du, wf, wt, c2, p_la, p_lo, p_min, speed, ret, unk); cc := e[3] * 10000 + e[4] * 0.1 + e[1];
    IF cc + 1e-9 < pc THEN pick := c2; pc := cc; END IF;
    free := pick;
  END IF;

  -- Stops with no position: grouped by area, areas in order of their earliest window, then by deadline
  IF coalesce(array_length(nopos, 1), 0) > 0 THEN
    SELECT array_agg(f ORDER BY (SELECT min(coalesce(wf[g], 9999)) FROM unnest(nopos) g WHERE ar[g] = ar[f]), ar[f], wt[f] NULLS LAST, wf[f] NULLS LAST, f)
      INTO nopos FROM unnest(nopos) f;
  END IF;

  final := locked || free || nopos;
  method := CASE WHEN coalesce(array_length(nopos, 1), 0) = 0 THEN 'distance'
    WHEN coalesce(array_length(free, 1), 0) = 0 AND NOT EXISTS (SELECT 1 FROM unnest(locked) l WHERE la[l] IS NOT NULL) THEN 'area' ELSE 'mixed' END;

  -- Timeline of the final order
  t := s_min; cla := s_la; clo := s_lo;
  FOR k IN 1..coalesce(array_length(final, 1), 0) LOOP
    i := final[k]; leg := NULL; travel := 0;
    IF la[i] IS NULL THEN travel := unk;
    ELSE
      IF cla IS NOT NULL THEN leg := field.route_hav(cla, clo, la[i], lo[i]); travel := leg / speed * 60; END IF;
      cla := la[i]; clo := lo[i];
    END IF;
    arrive := t + travel; wait := 0;
    IF wf[i] IS NOT NULL AND arrive < wf[i] THEN wait := wf[i] - arrive; END IF;
    v := (wt[i] IS NOT NULL AND arrive + wait > wt[i]) OR (wf[i] IS NOT NULL AND wf[i] >= 1440);
    late := CASE WHEN v AND wt[i] IS NOT NULL THEN greatest(0, arrive + wait - wt[i]) ELSE 0 END;
    out := out || jsonb_build_object('id', ids[i], 'seq', k, 'leg_km', CASE WHEN leg IS NOT NULL THEN round(leg::numeric, 2) END,
      'travel_min', round(travel::numeric), 'arrive_min', round(arrive::numeric), 'wait_min', round(wait::numeric),
      'start_min', round((arrive + wait)::numeric), 'end_min', round((arrive + wait + du[i])::numeric),
      'violated', v, 'late_min', round(late::numeric), 'has_position', la[i] IS NOT NULL, 'area', ar[i], 'locked', lk[i]);
    t := arrive + wait + du[i];
  END LOOP;
  efin := field.route_eval(la, lo, du, wf, wt, final, s_la, s_lo, s_min, speed, ret, unk);
  ein := field.route_eval(la, lo, du, wf, wt, ident, s_la, s_lo, s_min, speed, ret, unk);
  RETURN jsonb_build_object('stops', out, 'method', method,
    'km', round(efin[1]::numeric, 2), 'finish_min', round(efin[2]::numeric), 'minutes', round((efin[2] - s_min)::numeric),
    'violations', efin[3]::int, 'late_min', round(efin[4]::numeric),
    'input_km', round(ein[1]::numeric, 2), 'input_violations', ein[3]::int, 'saved_km', round((ein[1] - efin[1])::numeric, 2),
    'no_position', coalesce(array_length(nopos, 1), 0));
END $$;

-- ---------------------------------------------------------------- RPCs
-- Order one route (read only; the page calls it for every driver after auto plan and on "Optimise")
CREATE OR REPLACE FUNCTION field.route_order(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN field.route_sequence(p_data);
END $$;

-- Everything the planner needs for one day
CREATE OR REPLACE FUNCTION field.route_day(p_tenant uuid, p_date date, p_include_undated boolean DEFAULT true)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r text := field.require_member(p_tenant);
  zone text := field.zone(p_tenant);
  day_start timestamptz := p_date::timestamp AT TIME ZONE zone;
  day_end timestamptz := (p_date + 1)::timestamp AT TIME ZONE zone;
  cfg field.route_settings;
BEGIN
  SELECT * INTO cfg FROM field.route_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'date', p_date, 'zone', zone, 'role', r, 'can_edit', r <> 'viewer', 'is_manager', r IN ('owner', 'admin'),
    'my_technician', (SELECT id FROM field.technicians WHERE tenant_id = p_tenant AND user_id = auth.uid() LIMIT 1),
    'settings', jsonb_build_object('avg_speed_kmh', coalesce(cfg.avg_speed_kmh, 40), 'return_to_base', coalesce(cfg.return_to_base, true),
      'default_capacity', coalesce(cfg.default_capacity, 8), 'unknown_leg_minutes', coalesce(cfg.unknown_leg_minutes, 15)),
    -- The people list: every active driver or technician
    'technicians', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.display_name, 'phone', t.phone, 'skills', to_jsonb(t.skills),
        'home_base', t.home_base, 'home_lat', t.home_lat, 'home_lng', t.home_lng,
        'work_start_min', (extract(epoch FROM t.work_start) / 60)::int, 'work_end_min', (extract(epoch FROM t.work_end) / 60)::int,
        'works_today', extract(isodow FROM p_date)::smallint = ANY (t.work_days),
        'away', field.away_reason(p_tenant, t.id, p_date)) ORDER BY lower(t.display_name))
      FROM field.technicians t WHERE t.tenant_id = p_tenant AND t.active), '[]'),
    'stops', coalesce((SELECT jsonb_agg(jsonb_build_object('id', j.id, 'number', j.number, 'title', j.title, 'customer_name', j.customer_name,
        'customer_phone', j.customer_phone, 'address', j.site_address, 'lat', j.site_lat, 'lng', j.site_lng, 'area', field.route_area(j.site_address),
        'minutes', coalesce(j.estimated_minutes, 60), 'priority', j.priority, 'status', j.status, 'technician_id', j.technician_id,
        'required_skills', to_jsonb(j.required_skills),
        'scheduled_min', CASE WHEN j.scheduled_start IS NOT NULL THEN round(extract(epoch FROM j.scheduled_start - day_start) / 60) END,
        'window_start', j.window_start, 'window_end', j.window_end,
        'win_from', CASE WHEN j.window_start IS NULL THEN NULL WHEN j.window_start < day_start THEN 0 WHEN j.window_start >= day_end THEN 1440
          ELSE round(extract(epoch FROM j.window_start - day_start) / 60) END,
        'win_to', CASE WHEN j.window_end IS NULL THEN NULL WHEN j.window_end >= day_end THEN 1440 WHEN j.window_end < day_start THEN -1
          ELSE round(extract(epoch FROM j.window_end - day_start) / 60) END,
        'locked', j.status IN ('travelling', 'on_site', 'completed'))
        ORDER BY j.scheduled_start NULLS LAST, j.window_start NULLS LAST, j.number)
      FROM (SELECT * FROM field.jobs j WHERE j.tenant_id = p_tenant AND j.status <> 'cancelled' AND (
          (j.technician_id IS NOT NULL AND j.scheduled_start < day_end AND j.scheduled_end > day_start)
          OR (j.status = 'new' AND ((j.window_start IS NULL AND j.window_end IS NULL AND p_include_undated)
               OR (coalesce(j.window_start, j.window_end) < day_end AND coalesce(j.window_end, j.window_start) >= day_start))))
        ORDER BY j.scheduled_start NULLS LAST, j.number LIMIT 400) j), '[]'),
    'plans', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'technician_id', p.technician_id, 'start_label', p.start_label,
        'start_lat', p.start_lat, 'start_lng', p.start_lng, 'start_min', p.start_min, 'end_min', p.end_min, 'capacity', p.capacity,
        'avg_speed_kmh', p.avg_speed_kmh, 'return_to_base', p.return_to_base, 'method', p.method, 'total_km', p.total_km,
        'total_minutes', p.total_minutes, 'violations', p.violations, 'saved_at', p.saved_at,
        'saved_by_name', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = p.saved_by),
        'job_ids', coalesce((SELECT jsonb_agg(s.job_id ORDER BY s.seq) FROM field.route_stops s WHERE s.plan_id = p.id), '[]')))
      FROM field.route_plans p WHERE p.tenant_id = p_tenant AND p.plan_date = p_date), '[]'));
END $$;

-- Save the day: assign and time every stop with field.schedule_job, send removed ones back with field.unschedule_job,
-- and keep the order. p_data: {routes: [{technician_id, start_label, start_lat, start_lng, start_min, end_min, capacity,
-- avg_speed_kmh, return_to_base, method, total_km, total_minutes, stops: [{job_id, start_min, minutes, leg_km, violated}]}],
-- unassign: [job_id]}
CREATE OR REPLACE FUNCTION field.route_save(p_tenant uuid, p_date date, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  rt jsonb; sp jsonb; v_plan uuid; v_tech uuid; j field.jobs; k int; v_start int; v_min int; res jsonb;
  scheduled int := 0; unchanged int := 0; unassigned int := 0; skipped int := 0; warnings jsonb := '[]';
  seen uuid[] := '{}'; v_job uuid; zone text := field.zone(p_tenant); v_cur_min int;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF p_date IS NULL THEN RAISE EXCEPTION 'Choose a day'; END IF;
  IF jsonb_typeof(p_data->'routes') <> 'array' THEN RAISE EXCEPTION 'Nothing to save'; END IF;

  FOR rt IN SELECT * FROM jsonb_array_elements(p_data->'routes') LOOP
    v_tech := (rt->>'technician_id')::uuid;
    IF NOT EXISTS (SELECT 1 FROM field.technicians WHERE id = v_tech AND tenant_id = p_tenant AND active) THEN
      RAISE EXCEPTION 'Driver or technician not found';
    END IF;
    DELETE FROM field.route_plans WHERE tenant_id = p_tenant AND plan_date = p_date AND technician_id = v_tech;
    IF jsonb_array_length(coalesce(rt->'stops', '[]')) = 0 THEN CONTINUE; END IF;
    INSERT INTO field.route_plans (tenant_id, plan_date, technician_id, start_label, start_lat, start_lng, start_min, end_min, capacity,
      avg_speed_kmh, return_to_base, method, total_km, total_minutes, violations, saved_by)
    VALUES (p_tenant, p_date, v_tech, left(nullif(btrim(rt->>'start_label'), ''), 200), (rt->>'start_lat')::numeric, (rt->>'start_lng')::numeric,
      coalesce((rt->>'start_min')::int, 480), coalesce((rt->>'end_min')::int, 1020), coalesce((rt->>'capacity')::int, 8),
      coalesce((rt->>'avg_speed_kmh')::numeric, 40), coalesce((rt->>'return_to_base')::boolean, true), coalesce(rt->>'method', 'distance'),
      (rt->>'total_km')::numeric, (rt->>'total_minutes')::int,
      (SELECT count(*) FROM jsonb_array_elements(rt->'stops') x WHERE coalesce((x->>'violated')::boolean, false)), auth.uid())
    RETURNING id INTO v_plan;

    k := 0;
    FOR sp IN SELECT * FROM jsonb_array_elements(rt->'stops') LOOP
      k := k + 1;
      v_job := (sp->>'job_id')::uuid;
      IF v_job = ANY (seen) THEN RAISE EXCEPTION 'A stop is on more than one route'; END IF;
      seen := seen || v_job;
      SELECT * INTO j FROM field.jobs WHERE id = v_job AND tenant_id = p_tenant;
      IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;
      IF j.status = 'cancelled' THEN RAISE EXCEPTION 'Job % is cancelled', j.number; END IF;
      v_start := (sp->>'start_min')::int;
      v_min := coalesce((sp->>'minutes')::int, j.estimated_minutes, 60);
      IF j.status IN ('travelling', 'on_site', 'completed') THEN
        -- Under way or done: keep the booking, only record the place in the order
        IF j.technician_id IS DISTINCT FROM v_tech THEN RAISE EXCEPTION 'Job % is already under way with someone else', j.number; END IF;
        skipped := skipped + 1;
      ELSE
        IF v_start IS NULL OR v_start < 0 THEN RAISE EXCEPTION 'Job % has no start time', j.number; END IF;
        IF v_start > 1439 THEN RAISE EXCEPTION 'Job % would start after midnight. Move it to another driver or day.', j.number; END IF;
        v_cur_min := CASE WHEN j.scheduled_start IS NOT NULL THEN round(extract(epoch FROM j.scheduled_start - (p_date::timestamp AT TIME ZONE zone)) / 60) END;
        IF j.technician_id = v_tech AND v_cur_min = v_start AND j.estimated_minutes = v_min AND j.status = 'scheduled' THEN
          unchanged := unchanged + 1;
        ELSE
          res := field.schedule_job(p_tenant, j.id, v_tech, p_date, make_time(v_start / 60, v_start % 60, 0), greatest(15, v_min), true);
          scheduled := scheduled + 1;
          IF jsonb_array_length(coalesce(res->'warnings', '[]')) > 0 THEN
            warnings := warnings || jsonb_build_object('job_id', j.id, 'number', j.number, 'warnings', res->'warnings');
          END IF;
        END IF;
      END IF;
      DELETE FROM field.route_stops WHERE tenant_id = p_tenant AND plan_date = p_date AND job_id = j.id;
      INSERT INTO field.route_stops (tenant_id, plan_id, plan_date, job_id, seq, eta_min, leg_km, violated)
      VALUES (p_tenant, v_plan, p_date, j.id, k, v_start, (sp->>'leg_km')::numeric, coalesce((sp->>'violated')::boolean, false));
    END LOOP;
  END LOOP;

  FOR v_job IN SELECT (x #>> '{}')::uuid FROM jsonb_array_elements(coalesce(p_data->'unassign', '[]')) x LOOP
    IF v_job = ANY (seen) THEN CONTINUE; END IF;
    SELECT * INTO j FROM field.jobs WHERE id = v_job AND tenant_id = p_tenant;
    IF FOUND AND j.status = 'scheduled' THEN
      PERFORM field.unschedule_job(p_tenant, j.id);
      DELETE FROM field.route_stops WHERE tenant_id = p_tenant AND job_id = j.id AND plan_date = p_date;
      unassigned := unassigned + 1;
    END IF;
  END LOOP;

  RETURN jsonb_build_object('scheduled', scheduled, 'unchanged', unchanged, 'unassigned', unassigned, 'kept', skipped,
    'warnings', warnings, 'day', field.route_day(p_tenant, p_date));
END $$;

-- Delete a saved route. The jobs keep their driver and time; only the saved order goes.
CREATE OR REPLACE FUNCTION field.route_delete(p_tenant uuid, p_plan uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_editor(p_tenant);
  DELETE FROM field.route_plans WHERE id = p_plan AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found'; END IF;
  RETURN jsonb_build_object('deleted', true);
END $$;

-- Route defaults for the company (owners and admins)
CREATE OR REPLACE FUNCTION field.route_save_settings(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := field.require_editor(p_tenant); v_speed numeric; v_cap int; v_unk int;
BEGIN
  PERFORM access.check(p_tenant, false, r IN ('owner', 'admin'), 'Only an owner or admin can change route settings');
  v_speed := coalesce((p_data->>'avg_speed_kmh')::numeric, 40);
  v_cap := coalesce((p_data->>'default_capacity')::int, 8);
  v_unk := coalesce((p_data->>'unknown_leg_minutes')::int, 15);
  IF v_speed < 5 OR v_speed > 130 THEN RAISE EXCEPTION 'Average speed must be between 5 and 130 km/h'; END IF;
  IF v_cap < 1 OR v_cap > 100 THEN RAISE EXCEPTION 'Stops per route must be between 1 and 100'; END IF;
  IF v_unk < 0 OR v_unk > 120 THEN RAISE EXCEPTION 'Travel for a stop with no map position must be 0 to 120 minutes'; END IF;
  INSERT INTO field.route_settings (tenant_id, avg_speed_kmh, return_to_base, default_capacity, unknown_leg_minutes, updated_by, updated_at)
  VALUES (p_tenant, v_speed, coalesce((p_data->>'return_to_base')::boolean, true), v_cap, v_unk, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET avg_speed_kmh = EXCLUDED.avg_speed_kmh, return_to_base = EXCLUDED.return_to_base,
    default_capacity = EXCLUDED.default_capacity, unknown_leg_minutes = EXCLUDED.unknown_leg_minutes, updated_by = auth.uid(), updated_at = now();
  RETURN (SELECT to_jsonb(s) FROM field.route_settings s WHERE s.tenant_id = p_tenant);
END $$;

-- Driver view: one person's stops for a day, in order. A driver sees their own; owners and admins can pick anyone.
CREATE OR REPLACE FUNCTION field.my_route(p_tenant uuid, p_date date, p_tech uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r text := field.require_member(p_tenant);
  zone text := field.zone(p_tenant);
  day_start timestamptz := p_date::timestamp AT TIME ZONE zone;
  day_end timestamptz := (p_date + 1)::timestamp AT TIME ZONE zone;
  v_me uuid; v_tech uuid; p field.route_plans; t field.technicians;
BEGIN
  SELECT id INTO v_me FROM field.technicians WHERE tenant_id = p_tenant AND user_id = auth.uid() LIMIT 1;
  v_tech := coalesce(p_tech, v_me);
  IF v_tech IS NULL THEN
    RETURN jsonb_build_object('date', p_date, 'technician', NULL, 'is_manager', r IN ('owner', 'admin'), 'stops', '[]'::jsonb,
      'technicians', CASE WHEN r IN ('owner', 'admin') THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'name', x.display_name) ORDER BY lower(x.display_name))
        FROM field.technicians x WHERE x.tenant_id = p_tenant AND x.active), '[]') ELSE '[]' END);
  END IF;
  IF v_tech IS DISTINCT FROM v_me AND r NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'You can only see your own route'; END IF;
  SELECT * INTO t FROM field.technicians WHERE id = v_tech AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Driver or technician not found'; END IF;
  SELECT * INTO p FROM field.route_plans WHERE tenant_id = p_tenant AND plan_date = p_date AND technician_id = v_tech;
  RETURN jsonb_build_object('date', p_date, 'is_manager', r IN ('owner', 'admin'),
    'technician', jsonb_build_object('id', t.id, 'name', t.display_name),
    'start', jsonb_build_object('label', coalesce(p.start_label, t.home_base), 'lat', coalesce(p.start_lat, t.home_lat), 'lng', coalesce(p.start_lng, t.home_lng)),
    'return_to_base', coalesce(p.return_to_base, true),
    'saved', p.id IS NOT NULL, 'total_km', p.total_km, 'total_minutes', p.total_minutes,
    'technicians', CASE WHEN r IN ('owner', 'admin') THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'name', x.display_name) ORDER BY lower(x.display_name))
        FROM field.technicians x WHERE x.tenant_id = p_tenant AND x.active), '[]') ELSE '[]' END,
    'stops', coalesce((SELECT jsonb_agg(jsonb_build_object('id', j.id, 'number', j.number, 'title', j.title, 'customer_name', j.customer_name,
        'customer_phone', j.customer_phone, 'address', j.site_address, 'lat', j.site_lat, 'lng', j.site_lng, 'status', j.status,
        'minutes', j.estimated_minutes, 'start_min', round(extract(epoch FROM j.scheduled_start - day_start) / 60),
        'window_start', j.window_start, 'window_end', j.window_end, 'violated', coalesce(s.violated, false), 'leg_km', s.leg_km)
        ORDER BY s.seq NULLS LAST, j.scheduled_start)
      FROM field.jobs j LEFT JOIN field.route_stops s ON s.job_id = j.id AND s.plan_id = p.id
      WHERE j.tenant_id = p_tenant AND j.technician_id = v_tech AND j.status <> 'cancelled'
        AND j.scheduled_start < day_end AND j.scheduled_end > day_start), '[]'));
END $$;

-- ---------------------------------------------------------------- grants
REVOKE ALL ON FUNCTION field.route_order(uuid, jsonb), field.route_day(uuid, date, boolean), field.route_save(uuid, date, jsonb),
  field.route_delete(uuid, uuid), field.route_save_settings(uuid, jsonb), field.my_route(uuid, date, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION field.route_order(uuid, jsonb), field.route_day(uuid, date, boolean), field.route_save(uuid, date, jsonb),
  field.route_delete(uuid, uuid), field.route_save_settings(uuid, jsonb), field.my_route(uuid, date, uuid) TO authenticated;
REVOKE ALL ON FUNCTION field.route_eval(float8[], float8[], int[], int[], int[], int[], float8, float8, float8, float8, boolean, float8),
  field.route_two_opt(float8[], float8[], int[], int[], int[], int[], float8, float8, float8, float8, boolean, float8),
  field.route_sequence(jsonb) FROM PUBLIC;
