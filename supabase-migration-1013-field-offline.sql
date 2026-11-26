-- 1013: Field technician app that works with no signal.
--
-- field.offline_pack  - everything a technician's phone keeps for offline use: their jobs for the next few days
--                       (address, contact, notes, checklist, parts, photos, charges), the price book and the van stock.
-- field.offline_sync  - one change made on the phone (checklist ticks, notes, time, parts, price book lines, photos,
--                       signature, on my way / arrived / completed). Each change carries an id made on the device;
--                       marketing.offline_ops remembers every id applied, so a retry never counts twice.
--
-- Conflicts: the phone sends what it saw before the change ("base"). If the office changed the same thing since,
-- nothing is overwritten. The answer is { conflict: true, office: ..., mine: ... }, a note goes on the job's activity,
-- and the technician chooses on the phone. Choosing "keep mine" sends the change again with force = true.

ALTER TABLE marketing.offline_ops DROP CONSTRAINT IF EXISTS offline_ops_kind_check;
ALTER TABLE marketing.offline_ops ADD CONSTRAINT offline_ops_kind_check CHECK (kind = ANY (ARRAY['clock', 'job', 'field']));

CREATE OR REPLACE FUNCTION field.offline_pack(p_tenant uuid, p_from date, p_days integer)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  t field.technicians;
  zone text := field.zone(p_tenant);
  v_today date;
  v_from date;
  v_days int := least(greatest(coalesce(p_days, 3), 1), 7);
  from_ts timestamptz;
  to_ts timestamptz;
  r text := field.require_member(p_tenant);
BEGIN
  v_today := (now() AT TIME ZONE zone)::date;
  v_from := coalesce(p_from, v_today);
  from_ts := v_from::timestamp AT TIME ZONE zone;
  to_ts := (v_from + v_days)::timestamp AT TIME ZONE zone;
  SELECT * INTO t FROM field.technicians WHERE tenant_id = p_tenant AND user_id = auth.uid();
  RETURN jsonb_build_object(
    'at', now(), 'today', v_today, 'from', v_from, 'days', v_days, 'role', r,
    'technician', CASE WHEN t.id IS NULL THEN NULL ELSE to_jsonb(t) || jsonb_build_object('van_name', (SELECT name FROM inventory.locations WHERE id = t.van_location_id)) END,
    'jobs', CASE WHEN t.id IS NULL THEN '[]'::jsonb ELSE coalesce((
      SELECT jsonb_agg(field.detail(j.id) || jsonb_build_object(
          'lines', coalesce((SELECT jsonb_agg(jsonb_build_object('id', l.id, 'service_id', l.service_id, 'code', l.code, 'description', l.description,
              'quantity', l.quantity, 'unit_price', l.unit_price, 'amount', round(l.quantity * l.unit_price, 2)) ORDER BY l.created_at, l.id)
            FROM field.job_lines l WHERE l.job_id = j.id), '[]'),
          'updated_at', j.updated_at)
        ORDER BY j.scheduled_start NULLS LAST)
      FROM field.jobs j WHERE j.tenant_id = p_tenant AND j.technician_id = t.id
        AND ((j.status IN ('scheduled', 'travelling', 'on_site', 'completed') AND j.scheduled_start < to_ts AND j.scheduled_end > from_ts)
          OR j.status IN ('travelling', 'on_site'))), '[]') END,
    'price_book', jsonb_build_object(
      'services', coalesce((SELECT jsonb_agg(field.pb_service_json(sv) ORDER BY lower(coalesce(sv.category, '')), lower(sv.name))
        FROM field.pb_services sv WHERE sv.tenant_id = p_tenant AND sv.active), '[]'),
      'materials', coalesce((SELECT jsonb_agg(jsonb_build_object('item_id', i.id, 'name', i.name, 'sku', i.sku, 'unit', i.unit,
          'sell', field.pb_material_price(i, pm.markup_pct), 'in_stock', coalesce(i.quantity, 0)) ORDER BY lower(i.name))
        FROM field.pb_materials pm JOIN inventory.items i ON i.id = pm.item_id WHERE pm.tenant_id = p_tenant AND pm.active), '[]'),
      'labour_rate', coalesce((SELECT labour_rate FROM field.settings WHERE tenant_id = p_tenant), 0),
      'currency', coalesce((SELECT base_currency FROM accounting.settings WHERE tenant_id = p_tenant LIMIT 1), 'USD')),
    'van', field.van_stock(p_tenant, NULL, NULL));
END;
$function$;

CREATE OR REPLACE FUNCTION field.offline_sync(p_tenant uuid, p_op uuid, p_job uuid, p_action text, p_data jsonb, p_at timestamptz)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  seen jsonb := marketing.offline_seen(p_op);
  j field.jobs;
  d jsonb := coalesce(p_data, '{}'::jsonb);
  force boolean := coalesce((d->>'force')::boolean, false);
  v_at timestamptz := least(now(), greatest(coalesce(p_at, now()), now() - interval '7 days'));
  clashes jsonb := '[]'::jsonb;
  list jsonb;
  item jsonb;
  f text;
  idx int;
  cur jsonb;
  mins int;
  result jsonb;
BEGIN
  IF seen IS NOT NULL THEN RETURN seen; END IF;
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;

  IF p_action = 'status' THEN
    -- The office cancelled the job, or gave it to someone else, while the phone was offline
    IF j.status = 'cancelled' THEN
      clashes := jsonb_build_array(jsonb_build_object('what', 'status', 'office', 'cancelled', 'mine', d->>'status',
        'message', 'The office cancelled this job' || coalesce(': ' || j.cancel_reason, '')));
    ELSIF NOT force AND nullif(d->>'base_technician', '') IS NOT NULL AND j.technician_id IS DISTINCT FROM (d->>'base_technician')::uuid THEN
      clashes := jsonb_build_array(jsonb_build_object('what', 'technician', 'office', (SELECT display_name FROM field.technicians WHERE id = j.technician_id),
        'mine', d->>'status', 'message', 'The office gave this job to ' || coalesce((SELECT display_name FROM field.technicians WHERE id = j.technician_id), 'nobody')));
    END IF;
    IF jsonb_array_length(clashes) = 0 THEN
      -- marketing.sync_job remembers this id itself
      RETURN marketing.sync_job(p_tenant, p_op, p_job, d->>'status', coalesce(d->'data', '{}'::jsonb), p_at);
    END IF;

  ELSIF p_action = 'work' THEN
    PERFORM field.require_editor(p_tenant);
    IF j.status = 'cancelled' THEN RAISE EXCEPTION 'The office cancelled this job'; END IF;
    -- Notes and time: only overwrite what the office has not changed since the phone saw it
    FOR f IN SELECT jsonb_object_keys(coalesce(d->'fields', '{}'::jsonb)) LOOP
      IF f NOT IN ('work_summary', 'internal_notes', 'labour_minutes') THEN CONTINUE; END IF;
      cur := to_jsonb(j) -> f;
      IF NOT force AND coalesce(cur #>> '{}', '') IS DISTINCT FROM coalesce(d->'fields'->f->>'base', '')
         AND coalesce(cur #>> '{}', '') IS DISTINCT FROM coalesce(d->'fields'->f->>'value', '') THEN
        clashes := clashes || jsonb_build_object('what', f, 'office', cur #>> '{}', 'mine', d->'fields'->f->>'value', 'base', d->'fields'->f->>'base');
      END IF;
    END LOOP;
    -- Checklist ticks, matched by the step's words
    list := coalesce(j.checklist, '[]'::jsonb);
    FOR item IN SELECT * FROM jsonb_array_elements(coalesce(d->'checklist', '[]'::jsonb)) LOOP
      SELECT (o - 1)::int INTO idx FROM jsonb_array_elements(list) WITH ORDINALITY x(v, o) WHERE btrim(x.v->>'label') = btrim(item->>'label') LIMIT 1;
      IF idx IS NULL THEN
        IF NOT force THEN
          clashes := clashes || jsonb_build_object('what', 'checklist', 'office', 'removed', 'mine', item->>'label',
            'message', 'The office removed the step "' || left(item->>'label', 80) || '"');
        END IF;
      ELSIF NOT force AND coalesce((list->idx->>'done')::boolean, false) IS DISTINCT FROM coalesce((item->>'base')::boolean, false)
            AND coalesce((list->idx->>'done')::boolean, false) IS DISTINCT FROM coalesce((item->>'done')::boolean, false) THEN
        clashes := clashes || jsonb_build_object('what', 'checklist', 'office', list->idx->'done', 'mine', item->'done', 'label', item->>'label');
      END IF;
      idx := NULL;
    END LOOP;
    IF jsonb_array_length(clashes) = 0 THEN
      FOR item IN SELECT * FROM jsonb_array_elements(coalesce(d->'checklist', '[]'::jsonb)) LOOP
        SELECT (o - 1)::int INTO idx FROM jsonb_array_elements(list) WITH ORDINALITY x(v, o) WHERE btrim(x.v->>'label') = btrim(item->>'label') LIMIT 1;
        IF idx IS NOT NULL THEN
          list := jsonb_set(list, ARRAY[idx::text, 'done'], to_jsonb(coalesce((item->>'done')::boolean, false)));
        ELSIF force THEN
          list := list || jsonb_build_object('label', item->>'label', 'done', coalesce((item->>'done')::boolean, false));
        END IF;
        idx := NULL;
      END LOOP;
      FOR item IN SELECT * FROM jsonb_array_elements(coalesce(d->'add', '[]'::jsonb)) LOOP
        IF btrim(item #>> '{}') <> '' AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(list) x WHERE btrim(x->>'label') = btrim(item #>> '{}')) THEN
          list := list || jsonb_build_object('label', left(btrim(item #>> '{}'), 200), 'done', false);
        END IF;
      END LOOP;
      PERFORM field.save_work(p_tenant, j.id,
        jsonb_build_object('checklist', list) ||
        coalesce((SELECT jsonb_object_agg(k, d->'fields'->k->'value') FROM jsonb_object_keys(coalesce(d->'fields', '{}'::jsonb)) k
          WHERE k IN ('work_summary', 'internal_notes', 'labour_minutes')), '{}'::jsonb));
    END IF;

  ELSIF p_action = 'time' THEN
    -- Time is added, never replaced, so it can't clash
    PERFORM field.require_editor(p_tenant);
    IF j.status = 'cancelled' THEN RAISE EXCEPTION 'The office cancelled this job'; END IF;
    mins := nullif(d->>'minutes', '')::int;
    IF mins IS NULL OR mins < 1 OR mins > 1440 THEN RAISE EXCEPTION 'Enter the minutes worked, up to 24 hours'; END IF;
    UPDATE field.jobs SET labour_minutes = coalesce(labour_minutes, 0) + mins, updated_at = now() WHERE id = j.id;
    INSERT INTO field.job_events (tenant_id, job_id, status, note, at)
    VALUES (p_tenant, j.id, j.status, left('Logged ' || mins || ' min' || coalesce(': ' || nullif(btrim(d->>'note'), ''), ''), 300), v_at);

  ELSIF p_action = 'part' THEN
    PERFORM field.add_part(p_tenant, j.id, (d->>'item_id')::uuid, nullif(d->>'quantity', '')::int, field.uuid_or_null(d->>'location_id'));

  ELSIF p_action = 'line' THEN
    PERFORM field.job_line_add(p_tenant, j.id, d);

  ELSIF p_action = 'photo' THEN
    IF NOT EXISTS (SELECT 1 FROM field.job_photos WHERE job_id = j.id AND storage_path = d->>'path') THEN
      PERFORM field.add_photo(p_tenant, j.id, d->>'path', d->>'caption');
    END IF;

  ELSIF p_action = 'sign' THEN
    IF NOT force AND j.signed_at IS NOT NULL AND j.signed_at IS DISTINCT FROM nullif(d->>'base_signed_at', '')::timestamptz THEN
      clashes := jsonb_build_array(jsonb_build_object('what', 'signature', 'office', j.signed_name, 'mine', d->>'name',
        'message', 'Already signed by ' || coalesce(j.signed_name, 'someone') || ' while you were offline'));
    ELSE
      PERFORM field.sign_job(p_tenant, j.id, d->>'path', d->>'name', nullif(d->>'rating', '')::int, d->>'comment');
    END IF;

  ELSE
    RAISE EXCEPTION 'Unknown offline change';
  END IF;

  IF jsonb_array_length(clashes) > 0 THEN
    result := jsonb_build_object('conflict', true, 'clashes', clashes, 'action', p_action, 'at', v_at);
    INSERT INTO field.job_events (tenant_id, job_id, status, note)
    VALUES (p_tenant, j.id, j.status, left('A change from the technician''s phone clashed with an office change and is waiting for their decision (' || p_action || ')', 300));
  ELSE
    result := jsonb_build_object('ok', true, 'action', p_action, 'at', v_at);
  END IF;
  INSERT INTO marketing.offline_ops (id, tenant_id, user_id, kind, result) VALUES (p_op, p_tenant, auth.uid(), 'field', result);
  RETURN result || jsonb_build_object('job', field.detail(j.id));
END;
$function$;

REVOKE ALL ON FUNCTION field.offline_pack(uuid, date, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION field.offline_sync(uuid, uuid, uuid, text, jsonb, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION field.offline_pack(uuid, date, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION field.offline_sync(uuid, uuid, uuid, text, jsonb, timestamptz) TO authenticated;
