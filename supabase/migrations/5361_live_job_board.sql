-- 5361 Live Job Board (wave 7, pain: "I can't see what my team is doing in the field")
-- Jobs, statuses (travelling sends the customer an "on the way" message), photos, signatures and routes already exist.
-- Missing was one live view of the day that says what needs attention:
--   field.today_board(p_tenant, p_date)  each technician's jobs for the day, where they are in the job, time on site,
--   and flags: running late to start, on site much longer than planned, finished without photo or signature,
--   customer not told they are on the way, nobody assigned.

CREATE OR REPLACE FUNCTION field.today_board(p_tenant uuid, p_date date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_tz text := coalesce(scheduler.tz(p_tenant), 'UTC');
  v_day date := coalesce(p_date, (now() AT TIME ZONE coalesce(scheduler.tz(p_tenant), 'UTC'))::date);
  v_jobs jsonb;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;

  WITH j AS (
    SELECT jb.*, t.display_name AS tech,
      (SELECT count(*) FROM field.job_photos ph WHERE ph.job_id = jb.id) AS photos,
      EXISTS (SELECT 1 FROM field.job_events ev WHERE ev.job_id = jb.id AND ev.status = 'travelling') AS told_on_the_way,
      CASE WHEN jb.arrived_at IS NOT NULL THEN
        round(extract(epoch FROM coalesce(jb.completed_at, now()) - jb.arrived_at) / 60)::int END AS minutes_on_site
    FROM field.jobs jb LEFT JOIN field.technicians t ON t.id = jb.technician_id
    WHERE jb.tenant_id = p_tenant AND jb.status <> 'cancelled'
      AND (jb.scheduled_start AT TIME ZONE v_tz)::date = v_day
  ), flagged AS (
    SELECT j.*, array_remove(ARRAY[
        CASE WHEN technician_id IS NULL THEN 'Nobody assigned' END,
        CASE WHEN status IN ('new', 'scheduled') AND scheduled_start < now() - interval '15 minutes'
             THEN 'Should have started ' || round(extract(epoch FROM now() - scheduled_start) / 60) || ' min ago' END,
        CASE WHEN status = 'on_site' AND coalesce(estimated_minutes, 0) > 0 AND minutes_on_site > estimated_minutes * 1.5
             THEN 'On site ' || minutes_on_site || ' min, planned ' || estimated_minutes END,
        CASE WHEN status = 'completed' AND photos = 0 THEN 'Finished without a photo' END,
        CASE WHEN status = 'completed' AND signed_at IS NULL THEN 'Finished without a signature' END,
        CASE WHEN status IN ('on_site', 'completed') AND NOT told_on_the_way AND customer_phone IS NOT NULL
             THEN 'Customer wasn''t told they were on the way' END], NULL) AS flags
    FROM j
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', id, 'number', number, 'title', title, 'customer', customer_name, 'address', site_address,
      'technician_id', technician_id, 'technician', coalesce(tech, 'Unassigned'), 'status', status,
      'scheduled_start', scheduled_start, 'scheduled_end', scheduled_end, 'estimated_minutes', estimated_minutes,
      'travel_at', travel_at, 'arrived_at', arrived_at, 'completed_at', completed_at,
      'minutes_on_site', minutes_on_site, 'photos', photos, 'signed', signed_at IS NOT NULL, 'flags', to_jsonb(flags)
    ) ORDER BY coalesce(tech, 'zzz'), scheduled_start), '[]')
  INTO v_jobs FROM flagged;

  RETURN jsonb_build_object(
    'date', v_day,
    'jobs', jsonb_array_length(v_jobs),
    'done', (SELECT count(*) FROM jsonb_array_elements(v_jobs) x WHERE x->>'status' = 'completed'),
    'on_site', (SELECT count(*) FROM jsonb_array_elements(v_jobs) x WHERE x->>'status' = 'on_site'),
    'travelling', (SELECT count(*) FROM jsonb_array_elements(v_jobs) x WHERE x->>'status' = 'travelling'),
    'waiting', (SELECT count(*) FROM jsonb_array_elements(v_jobs) x WHERE x->>'status' IN ('new', 'scheduled')),
    'needs_attention', (SELECT count(*) FROM jsonb_array_elements(v_jobs) x WHERE jsonb_array_length(x->'flags') > 0),
    'technicians', (SELECT count(DISTINCT x->>'technician_id') FROM jsonb_array_elements(v_jobs) x WHERE x->>'technician_id' IS NOT NULL),
    'rows', v_jobs);
END $$;

REVOKE ALL ON FUNCTION field.today_board(uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION field.today_board(uuid, date) TO authenticated;
