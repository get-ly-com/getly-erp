-- 1671: what a UAE cleaning company needs from the UAE cleaning flow test (2026-11-28)
-- 1. Service agreements can repeat on chosen weekdays (daily, Mon-Fri, weekly), not only every N months.
-- 2. Scheduling and the dispatch board use the company's own country time zone (from its installed
--    country pack) when no time zone was picked in scheduler settings, instead of UTC.
-- 3. The cleaning pack's "contracts" step opens service agreements, not construction contracts.
-- Additive only. Undo: supabase/rollback/1671_cleaning_visit_days_and_company_tz_down.sql

-- 1. Weekday visits -----------------------------------------------------------
ALTER TABLE field.agreements ADD COLUMN IF NOT EXISTS visit_days smallint[];
ALTER TABLE field.agreements DROP CONSTRAINT IF EXISTS agreements_visit_days_check;
ALTER TABLE field.agreements ADD CONSTRAINT agreements_visit_days_check
  CHECK (visit_days IS NULL OR (cardinality(visit_days) BETWEEN 1 AND 7 AND visit_days <@ ARRAY[1,2,3,4,5,6,7]::smallint[]));
COMMENT ON COLUMN field.agreements.visit_days IS 'ISO weekdays (1 = Monday) for daily or weekly visits. When set, every_months is ignored.';

-- Reads the weekday list from the form; null or [] means "every N months"
CREATE OR REPLACE FUNCTION field.agreement_visit_days(p_data jsonb)
RETURNS smallint[]
LANGUAGE plpgsql
IMMUTABLE
SET search_path TO ''
AS $$
DECLARE
  v smallint[];
BEGIN
  IF p_data IS NULL OR jsonb_typeof(p_data->'visit_days') IS DISTINCT FROM 'array' OR jsonb_array_length(p_data->'visit_days') = 0 THEN
    RETURN NULL;
  END IF;
  SELECT array_agg(DISTINCT d ORDER BY d) INTO v
  FROM (SELECT (x #>> '{}')::smallint AS d FROM jsonb_array_elements(p_data->'visit_days') x) s;
  IF NOT v <@ ARRAY[1,2,3,4,5,6,7]::smallint[] THEN
    RAISE EXCEPTION 'Choose weekdays from Monday to Sunday';
  END IF;
  RETURN v;
END;
$$;
REVOKE ALL ON FUNCTION field.agreement_visit_days(jsonb) FROM PUBLIC, anon, authenticated;

-- First allowed day on or after p_day
CREATE OR REPLACE FUNCTION field.next_visit_day(p_day date, p_days smallint[])
RETURNS date
LANGUAGE sql
IMMUTABLE
SET search_path TO ''
AS $$
  SELECT min(d)::date FROM generate_series(p_day, p_day + 6, interval '1 day') d
  WHERE extract(isodow FROM d)::smallint = ANY (p_days);
$$;
REVOKE ALL ON FUNCTION field.next_visit_day(date, smallint[]) FROM PUBLIC, anon, authenticated;

-- save_agreement: same as before, plus visit_days
CREATE OR REPLACE FUNCTION field.save_agreement(p_tenant uuid, p_agreement uuid, p_data jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_customer UUID := nullif(p_data->>'customer_id', '')::uuid;
  v_contact UUID := nullif(p_data->>'contact_id', '')::uuid;
  v_name TEXT := btrim(coalesce(p_data->>'customer_name', ''));
  v_phone TEXT := nullif(btrim(coalesce(p_data->>'customer_phone', '')), '');
  v_email TEXT := nullif(btrim(coalesce(p_data->>'customer_email', '')), '');
  v_type UUID := nullif(p_data->>'job_type_id', '')::uuid;
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'active');
  v_next DATE := nullif(p_data->>'next_visit', '')::date;
  v_ends DATE := nullif(p_data->>'ends_on', '')::date;
  v_days SMALLINT[] := field.agreement_visit_days(p_data);
  c accounting.customers;
  ct crm.contacts;
  next_number INT;
  saved UUID;
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF v_title = '' THEN
    RAISE EXCEPTION 'Give the agreement a name';
  END IF;
  IF v_customer IS NOT NULL THEN
    SELECT * INTO c FROM accounting.customers WHERE id = v_customer AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Customer not found';
    END IF;
    v_name := coalesce(nullif(v_name, ''), c.name);
    v_phone := coalesce(v_phone, nullif(c.phone, ''));
    v_email := coalesce(v_email, nullif(c.email, ''));
  END IF;
  IF v_contact IS NOT NULL THEN
    SELECT * INTO ct FROM crm.contacts WHERE id = v_contact AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Contact not found';
    END IF;
    v_name := coalesce(nullif(v_name, ''), ct.name);
    v_phone := coalesce(v_phone, nullif(ct.phone, ''));
    v_email := coalesce(v_email, nullif(ct.email, ''));
  END IF;
  IF v_name = '' THEN
    RAISE EXCEPTION 'Enter the customer''s name or choose a customer';
  END IF;
  IF v_type IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.job_types WHERE id = v_type AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Job type not found';
  END IF;
  IF v_next IS NULL THEN
    RAISE EXCEPTION 'Choose the date of the next visit';
  END IF;
  -- With weekday visits, the first visit moves to the first chosen weekday
  IF v_days IS NOT NULL THEN
    v_next := field.next_visit_day(v_next, v_days);
  END IF;
  IF v_ends IS NOT NULL AND v_ends < v_next THEN
    RAISE EXCEPTION 'The agreement must end after the next visit';
  END IF;
  IF v_status NOT IN ('active', 'paused', 'ended') THEN
    RAISE EXCEPTION 'Choose active, paused or ended';
  END IF;

  IF p_agreement IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 6302));
    SELECT coalesce(max(number), 0) + 1 INTO next_number FROM field.agreements WHERE tenant_id = p_tenant;
    INSERT INTO field.agreements (tenant_id, number, title, customer_id, contact_id, customer_name, customer_phone, customer_email,
      site_address, site_lat, site_lng, job_type_id, every_months, visit_days, next_visit, ends_on, response_hours, resolution_hours,
      bill_visits, status, notes)
    VALUES (p_tenant, next_number, v_title, v_customer, v_contact, v_name, v_phone, v_email,
      nullif(btrim(coalesce(p_data->>'site_address', '')), ''), nullif(p_data->>'site_lat', '')::numeric, nullif(p_data->>'site_lng', '')::numeric,
      v_type, coalesce(nullif(p_data->>'every_months', '')::int, 12), v_days, v_next, v_ends,
      nullif(p_data->>'response_hours', '')::int, nullif(p_data->>'resolution_hours', '')::int,
      coalesce((p_data->>'bill_visits')::boolean, true), v_status, nullif(btrim(coalesce(p_data->>'notes', '')), ''))
    RETURNING id INTO saved;
  ELSE
    UPDATE field.agreements SET title = v_title, customer_id = v_customer, contact_id = v_contact, customer_name = v_name,
      customer_phone = v_phone, customer_email = v_email,
      site_address = nullif(btrim(coalesce(p_data->>'site_address', '')), ''),
      site_lat = nullif(p_data->>'site_lat', '')::numeric, site_lng = nullif(p_data->>'site_lng', '')::numeric,
      job_type_id = v_type, every_months = coalesce(nullif(p_data->>'every_months', '')::int, 12), visit_days = v_days,
      next_visit = v_next, ends_on = v_ends,
      response_hours = nullif(p_data->>'response_hours', '')::int, resolution_hours = nullif(p_data->>'resolution_hours', '')::int,
      bill_visits = coalesce((p_data->>'bill_visits')::boolean, true), status = v_status,
      notes = nullif(btrim(coalesce(p_data->>'notes', '')), ''), updated_at = now()
    WHERE id = p_agreement AND tenant_id = p_tenant RETURNING id INTO saved;
    IF saved IS NULL THEN
      RAISE EXCEPTION 'Service agreement not found';
    END IF;
  END IF;
  RETURN saved;
END;
$function$;

-- agreement_jobs: same as before; weekday agreements step to the next chosen weekday
-- (up to 31 visits a run, since a daily contract fills the 14-day planning window)
CREATE OR REPLACE FUNCTION field.agreement_jobs(p_tenant uuid, p_limit integer)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  a RECORD;
  v_next DATE;
  rounds INT;
  max_rounds INT;
  made INT := 0;
BEGIN
  FOR a IN
    SELECT ag.*, coalesce(s.agreement_lead_days, 14) AS lead_days
    FROM field.agreements ag LEFT JOIN field.settings s ON s.tenant_id = ag.tenant_id
    WHERE ag.status = 'active' AND (p_tenant IS NULL OR ag.tenant_id = p_tenant)
      AND ag.next_visit <= current_date + coalesce(s.agreement_lead_days, 14)
      AND (ag.ends_on IS NULL OR ag.next_visit <= ag.ends_on)
    ORDER BY ag.next_visit
    LIMIT greatest(1, least(coalesce(p_limit, 200), 1000))
    FOR UPDATE OF ag SKIP LOCKED
  LOOP
    v_next := CASE WHEN a.visit_days IS NOT NULL THEN field.next_visit_day(a.next_visit, a.visit_days) ELSE a.next_visit END;
    max_rounds := CASE WHEN a.visit_days IS NOT NULL THEN 31 ELSE 12 END;
    rounds := 0;
    WHILE rounds < max_rounds AND v_next <= current_date + a.lead_days AND (a.ends_on IS NULL OR v_next <= a.ends_on) LOOP
      PERFORM field.save_job_core(a.tenant_id, NULL, jsonb_build_object(
        'title', left(a.title || ' visit', 200), 'agreement_id', a.id::text,
        'window_date', v_next::text, 'window_from', '08:00', 'window_to', '18:00',
        'description', coalesce(a.notes, ''), 'priority', 'normal'), 'agreement');
      v_next := CASE WHEN a.visit_days IS NOT NULL THEN field.next_visit_day(v_next + 1, a.visit_days)
        ELSE (v_next + a.every_months * interval '1 month')::date END;
      made := made + 1;
      rounds := rounds + 1;
    END LOOP;
    UPDATE field.agreements SET next_visit = v_next,
      status = CASE WHEN a.ends_on IS NOT NULL AND v_next > a.ends_on THEN 'ended' ELSE status END, updated_at = now()
    WHERE id = a.id;
  END LOOP;
  RETURN made;
END;
$function$;

-- 2. Company time zone --------------------------------------------------------
-- A time zone picked in scheduler settings wins; otherwise the latest installed country pack's
-- time zone; otherwise UTC. ('UTC' in settings is the column default, so it counts as not picked.)
CREATE OR REPLACE FUNCTION scheduler.tz(p_tenant uuid)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT coalesce(
    (SELECT nullif(time_zone, 'UTC') FROM scheduler.settings WHERE tenant_id = p_tenant),
    (SELECT nullif(cp.pack->'locale'->>'timezone', '')
       FROM accounting.tenant_packs tp JOIN accounting.country_packs cp ON cp.country = tp.code
      WHERE tp.tenant_id = p_tenant AND tp.kind = 'country'
      ORDER BY tp.installed_at DESC LIMIT 1),
    'UTC');
$function$;

-- 3. Cleaning pack: contracts step opens service agreements -------------------
UPDATE accounting.industry_packs
SET pack = jsonb_set(pack, '{workflow_links}', (
      SELECT jsonb_agg(CASE WHEN l->>'href' = '/saas/projects/contracts'
        THEN jsonb_build_object('title', 'Store service contracts', 'href', '/saas/field/agreements') ELSE l END ORDER BY o)
      FROM jsonb_array_elements(pack->'workflow_links') WITH ORDINALITY AS x(l, o))),
    updated_at = now()
WHERE code = 'cleaning_facility' AND pack->'workflow_links' @> '[{"href":"/saas/projects/contracts"}]';

UPDATE accounting.industry_packs
SET pack = jsonb_set(pack, '{workflows}', (
      SELECT jsonb_agg(CASE WHEN w #>> '{}' = 'Store client contracts' THEN to_jsonb('Store service contracts'::text) ELSE w END ORDER BY o)
      FROM jsonb_array_elements(pack->'workflows') WITH ORDINALITY AS x(w, o)))
WHERE code = 'cleaning_facility' AND pack->'workflows' ? 'Store client contracts';

CREATE OR REPLACE FUNCTION core.step_service_agreement(p_tenant uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$ SELECT EXISTS (SELECT 1 FROM field.agreements x WHERE x.tenant_id = p_tenant) $function$;
REVOKE ALL ON FUNCTION core.step_service_agreement(uuid) FROM PUBLIC, anon, authenticated;

INSERT INTO core.step_checks (path, title_key, fn, description)
VALUES ('/saas/field/agreements', '', 'step_service_agreement', 'Ticks itself when: a service agreement is saved')
ON CONFLICT DO NOTHING;
