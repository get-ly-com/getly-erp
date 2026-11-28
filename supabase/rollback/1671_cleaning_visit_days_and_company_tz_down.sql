-- Undo 1671. Restores the function bodies that were live on 2026-11-28 before 1671.
BEGIN;

DELETE FROM core.step_checks WHERE path = '/saas/field/agreements' AND title_key = '' AND fn = 'step_service_agreement';
DROP FUNCTION IF EXISTS core.step_service_agreement(uuid);

UPDATE accounting.industry_packs
SET pack = jsonb_set(pack, '{workflow_links}', (
      SELECT jsonb_agg(CASE WHEN l->>'href' = '/saas/field/agreements' AND l->>'title' = 'Store service contracts'
        THEN jsonb_build_object('href', '/saas/projects/contracts', 'title', 'Store client contracts') ELSE l END ORDER BY o)
      FROM jsonb_array_elements(pack->'workflow_links') WITH ORDINALITY AS x(l, o)))
WHERE code = 'cleaning_facility';
UPDATE accounting.industry_packs
SET pack = jsonb_set(pack, '{workflows}', (
      SELECT jsonb_agg(CASE WHEN w #>> '{}' = 'Store service contracts' THEN to_jsonb('Store client contracts'::text) ELSE w END ORDER BY o)
      FROM jsonb_array_elements(pack->'workflows') WITH ORDINALITY AS x(w, o)))
WHERE code = 'cleaning_facility' AND pack->'workflows' ? 'Store service contracts';

CREATE OR REPLACE FUNCTION scheduler.tz(p_tenant uuid)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT coalesce((SELECT time_zone FROM scheduler.settings WHERE tenant_id = p_tenant), 'UTC');
$function$;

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
    v_next := a.next_visit;
    rounds := 0;
    WHILE rounds < 12 AND v_next <= current_date + a.lead_days AND (a.ends_on IS NULL OR v_next <= a.ends_on) LOOP
      PERFORM field.save_job_core(a.tenant_id, NULL, jsonb_build_object(
        'title', left(a.title || ' visit', 200), 'agreement_id', a.id::text,
        'window_date', v_next::text, 'window_from', '08:00', 'window_to', '18:00',
        'description', coalesce(a.notes, ''), 'priority', 'normal'), 'agreement');
      v_next := (v_next + a.every_months * interval '1 month')::date;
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
      site_address, site_lat, site_lng, job_type_id, every_months, next_visit, ends_on, response_hours, resolution_hours,
      bill_visits, status, notes)
    VALUES (p_tenant, next_number, v_title, v_customer, v_contact, v_name, v_phone, v_email,
      nullif(btrim(coalesce(p_data->>'site_address', '')), ''), nullif(p_data->>'site_lat', '')::numeric, nullif(p_data->>'site_lng', '')::numeric,
      v_type, coalesce(nullif(p_data->>'every_months', '')::int, 12), v_next, v_ends,
      nullif(p_data->>'response_hours', '')::int, nullif(p_data->>'resolution_hours', '')::int,
      coalesce((p_data->>'bill_visits')::boolean, true), v_status, nullif(btrim(coalesce(p_data->>'notes', '')), ''))
    RETURNING id INTO saved;
  ELSE
    UPDATE field.agreements SET title = v_title, customer_id = v_customer, contact_id = v_contact, customer_name = v_name,
      customer_phone = v_phone, customer_email = v_email,
      site_address = nullif(btrim(coalesce(p_data->>'site_address', '')), ''),
      site_lat = nullif(p_data->>'site_lat', '')::numeric, site_lng = nullif(p_data->>'site_lng', '')::numeric,
      job_type_id = v_type, every_months = coalesce(nullif(p_data->>'every_months', '')::int, 12), next_visit = v_next, ends_on = v_ends,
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

DROP FUNCTION IF EXISTS field.next_visit_day(date, smallint[]);
DROP FUNCTION IF EXISTS field.agreement_visit_days(jsonb);
-- Weekday agreements fall back to their every_months value once the column is gone
ALTER TABLE field.agreements DROP CONSTRAINT IF EXISTS agreements_visit_days_check;
ALTER TABLE field.agreements DROP COLUMN IF EXISTS visit_days;

DELETE FROM supabase_migrations.schema_migrations WHERE name = '1671_cleaning_visit_days_and_company_tz';
COMMIT;
