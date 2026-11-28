-- Undo 1654_small_fixes: restores the exact previous function bodies (md5 checked) and drops what 1654 added.

drop trigger if exists agent_skip_reminded on planning.agent_proposals;
drop function if exists planning.coll_skip_reminded();

drop trigger if exists morning_prefs_check_tz on planning.morning_prefs;
drop function if exists planning.morning_prefs_check_tz();

CREATE OR REPLACE FUNCTION planning.morning_kick()
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE k TEXT := einvoice.get_secret('einvoice_server_key');
BEGIN
  UPDATE planning.morning_runs g SET status = CASE WHEN r.status_code BETWEEN 200 AND 299 THEN 'sent' ELSE 'failed' END,
         error = CASE WHEN r.status_code BETWEEN 200 AND 299 THEN NULL ELSE 'Email service said ' || coalesce(r.status_code::text, 'nothing') END
    FROM net._http_response r WHERE g.status = 'sending' AND r.id = g.request_id;
  IF k IS NULL OR NOT EXISTS (
       SELECT 1 FROM planning.morning_prefs mp WHERE mp.enabled AND (now() AT TIME ZONE mp.tz)::time >= mp.send_time
          AND (mp.last_sent_on IS NULL OR mp.last_sent_on < (now() AT TIME ZONE mp.tz)::date)) THEN
    RETURN false;
  END IF;
  PERFORM net.http_post(url := accounting.app_url() || '/api/morning/run',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END;
$function$
;

CREATE OR REPLACE FUNCTION planning.morning_srv_due(p_key text, p_limit integer DEFAULT 20, p_tenant uuid DEFAULT NULL::uuid, p_user uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE out JSONB := '[]'::jsonb; r RECORD; v_run UUID;
BEGIN
  PERFORM analytics.check_key(p_key);
  FOR r IN
    SELECT mp.*, (now() AT TIME ZONE mp.tz)::date AS local_day FROM planning.morning_prefs mp
     WHERE (p_tenant IS NOT NULL AND mp.tenant_id = p_tenant AND mp.user_id = p_user)
        OR (p_tenant IS NULL AND mp.enabled
            AND (now() AT TIME ZONE mp.tz)::time >= mp.send_time
            AND (mp.last_sent_on IS NULL OR mp.last_sent_on < (now() AT TIME ZONE mp.tz)::date))
     ORDER BY mp.send_time LIMIT greatest(1, least(coalesce(p_limit, 20), 50))
     FOR UPDATE SKIP LOCKED
  LOOP
    IF NOT planning.morning_allowed(r.tenant_id, r.user_id) THEN
      UPDATE planning.morning_prefs SET enabled = false WHERE tenant_id = r.tenant_id AND user_id = r.user_id; CONTINUE;
    END IF;
    UPDATE planning.morning_prefs SET last_sent_on = r.local_day WHERE tenant_id = r.tenant_id AND user_id = r.user_id;
    INSERT INTO planning.morning_runs (tenant_id, user_id, for_date) VALUES (r.tenant_id, r.user_id, r.local_day) RETURNING id INTO v_run;
    out := out || jsonb_build_object('run', v_run, 'tenant', r.tenant_id, 'user', r.user_id, 'whatsapp', r.whatsapp AND r.phone IS NOT NULL, 'phone', r.phone);
  END LOOP;
  RETURN out;
END;
$function$
;

do $m$
declare f record; d text; nd text;
begin
  for f in select * from (values
      ('planning.morning_build(uuid)', 'd36ac7fd31bfa860a145a332f8314a0f',
       'v_tz TEXT := coalesce((SELECT tz FROM planning.morning_prefs WHERE tenant_id = p_tenant AND user_id = v_user), ''UTC'');',
       'v_tz TEXT := planning.morning_safe_tz((SELECT tz FROM planning.morning_prefs WHERE tenant_id = p_tenant AND user_id = v_user), p_tenant, v_user);'),
      ('planning.morning_yesterday(uuid)', 'd01e770ada243d9f2171fe16d07c8f25',
       'v_tz TEXT := coalesce((SELECT tz FROM planning.morning_prefs WHERE tenant_id = p_tenant AND user_id = auth.uid()), ''UTC'');',
       'v_tz TEXT := planning.morning_safe_tz((SELECT tz FROM planning.morning_prefs WHERE tenant_id = p_tenant AND user_id = auth.uid()), p_tenant, auth.uid());')
    ) v(sig, md, old_line, new_line)
  loop
    d := pg_get_functiondef(f.sig::regprocedure);
    nd := replace(d, f.new_line, f.old_line);
    if md5(nd) <> f.md then raise exception '1654 undo: % does not match the original after restore', f.sig; end if;
    execute nd;
  end loop;
  if md5(pg_get_functiondef('planning.morning_kick()'::regprocedure)) <> 'ef21040ff792e51e94bb136b861bcc54'
     or md5(pg_get_functiondef('planning.morning_srv_due(text,integer,uuid,uuid)'::regprocedure)) <> '4e86c2c75df14a86e5ced8c4cbd699a9' then
    raise exception '1654 undo: morning_kick / morning_srv_due do not match the originals';
  end if;
end $m$;

drop function if exists planning.morning_safe_tz(text, uuid, uuid);

delete from supabase_migrations.schema_migrations where name = '1654_small_fixes';
notify pgrst, 'reload schema';
