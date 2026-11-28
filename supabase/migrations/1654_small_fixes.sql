-- 1654: two small fixes.
--
-- 1. Morning summary: one bad stored time zone ('Tz 552') made planning.morning_kick() fail on every run
--    (pg_cron job 'morning-summary', 286 failures in 4 days), so nobody got a summary.
--    * planning.morning_safe_tz(tz, tenant, user): the stored zone if Postgres knows it, else the person's
--      notification time zone (core.notification_settings, the only other stored zone; companies have no
--      time zone column), else UTC. Never raises.
--    * A trigger on planning.morning_prefs refuses an unknown zone on any insert/update (morning_save_prefs
--      already checked; this also covers direct writes and imports).
--    * morning_kick and morning_srv_due use the safe zone; morning_srv_due handles each person on its own,
--      so one failure is written to planning.morning_runs as 'failed' and the rest carry on.
--    * morning_build and morning_yesterday use the safe zone (same bodies otherwise; replaced from the live
--      definition with a checked text swap so nothing else changes).
--
-- 2. Collections: after a grouped reminder is approved (1643, planning.collections_send), the reminder is
--    logged against the customer's oldest invoice only, so the next collections run re-proposed that
--    customer's other invoices. A BEFORE INSERT trigger on planning.agent_proposals (collections only)
--    leaves out invoices of customers reminded in the last 4 days (planning.collections_draft_log or
--    accounting.reminder_log), the same 4 days the drafts use. planning.run_agent is not replaced.
--
-- Needs 1643. Undo: supabase/rollback/1654_small_fixes_down.sql

-- ---------- 1. Morning summary ----------

create or replace function planning.morning_safe_tz(p_tz text, p_tenant uuid, p_user uuid)
returns text language sql stable security definer set search_path to '' as $$
  select coalesce(
    (select n.name from pg_catalog.pg_timezone_names n where n.name = p_tz limit 1),
    (select n.name from core.notification_settings s join pg_catalog.pg_timezone_names n on n.name = s.time_zone
      where s.tenant_id = p_tenant and s.user_id = p_user limit 1),
    'UTC');
$$;
revoke all on function planning.morning_safe_tz(text, uuid, uuid) from public, anon, authenticated;

create or replace function planning.morning_prefs_check_tz()
returns trigger language plpgsql set search_path to '' as $$
begin
  if new.tz is null or not exists (select 1 from pg_catalog.pg_timezone_names where name = new.tz) then
    raise exception 'Unknown time zone' using errcode = '22023';
  end if;
  return new;
end $$;
revoke all on function planning.morning_prefs_check_tz() from public, anon, authenticated;

drop trigger if exists morning_prefs_check_tz on planning.morning_prefs;
create trigger morning_prefs_check_tz before insert or update of tz on planning.morning_prefs
  for each row execute function planning.morning_prefs_check_tz();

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
       SELECT 1 FROM planning.morning_prefs mp
        CROSS JOIN LATERAL (SELECT planning.morning_safe_tz(mp.tz, mp.tenant_id, mp.user_id) AS z) t
        WHERE mp.enabled AND (now() AT TIME ZONE t.z)::time >= mp.send_time
          AND (mp.last_sent_on IS NULL OR mp.last_sent_on < (now() AT TIME ZONE t.z)::date)) THEN
    RETURN false;
  END IF;
  PERFORM net.http_post(url := accounting.app_url() || '/api/morning/run',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END;
$function$;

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
    SELECT mp.*, (now() AT TIME ZONE t.z)::date AS local_day FROM planning.morning_prefs mp
     CROSS JOIN LATERAL (SELECT planning.morning_safe_tz(mp.tz, mp.tenant_id, mp.user_id) AS z) t
     WHERE (p_tenant IS NOT NULL AND mp.tenant_id = p_tenant AND mp.user_id = p_user)
        OR (p_tenant IS NULL AND mp.enabled
            AND (now() AT TIME ZONE t.z)::time >= mp.send_time
            AND (mp.last_sent_on IS NULL OR mp.last_sent_on < (now() AT TIME ZONE t.z)::date))
     ORDER BY mp.send_time LIMIT greatest(1, least(coalesce(p_limit, 20), 50))
     FOR UPDATE OF mp SKIP LOCKED
  LOOP
    -- Each person on their own: one failure is logged and skipped, the others still go out
    BEGIN
      IF NOT planning.morning_allowed(r.tenant_id, r.user_id) THEN
        UPDATE planning.morning_prefs SET enabled = false WHERE tenant_id = r.tenant_id AND user_id = r.user_id; CONTINUE;
      END IF;
      UPDATE planning.morning_prefs SET last_sent_on = r.local_day WHERE tenant_id = r.tenant_id AND user_id = r.user_id;
      INSERT INTO planning.morning_runs (tenant_id, user_id, for_date) VALUES (r.tenant_id, r.user_id, r.local_day) RETURNING id INTO v_run;
      out := out || jsonb_build_object('run', v_run, 'tenant', r.tenant_id, 'user', r.user_id, 'whatsapp', r.whatsapp AND r.phone IS NOT NULL, 'phone', r.phone);
    EXCEPTION WHEN others THEN
      BEGIN
        UPDATE planning.morning_prefs SET last_sent_on = r.local_day WHERE tenant_id = r.tenant_id AND user_id = r.user_id;
        INSERT INTO planning.morning_runs (tenant_id, user_id, for_date, status, error)
          VALUES (r.tenant_id, r.user_id, coalesce(r.local_day, current_date), 'failed', left('Skipped: ' || SQLERRM, 500));
      EXCEPTION WHEN others THEN NULL;
      END;
    END;
  END LOOP;
  RETURN out;
END;
$function$;

-- morning_build / morning_yesterday: swap only the time zone line, checked against the live body
do $m$
declare
  f record; d text; nd text;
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
    if md5(d) <> f.md then raise exception '1654: % changed since this migration was written', f.sig; end if;
    nd := replace(d, f.old_line, f.new_line);
    if nd = d then raise exception '1654: time zone line not found in %', f.sig; end if;
    execute nd;
  end loop;
end $m$;

-- ---------- 2. Collections: skip customers reminded in the last 4 days ----------

create or replace function planning.coll_skip_reminded()
returns trigger language plpgsql security definer set search_path to '' as $$
declare kept jsonb := '[]'::jsonb; it jsonb; n_out int := 0; tot numeric := 0;
begin
  if new.agent <> 'collections' or new.status <> 'pending' then return new; end if;
  for it in select x from jsonb_array_elements(coalesce(new.items, '[]'::jsonb)) x loop
    if it->>'customer_id' ~ '^[0-9a-f-]{36}$' and (
         exists (select 1 from planning.collections_draft_log l where l.tenant_id = new.tenant_id
                   and l.customer_id = (it->>'customer_id')::uuid and l.created_at > now() - interval '4 days')
      or exists (select 1 from accounting.reminder_log g where g.tenant_id = new.tenant_id
                   and g.customer_id = (it->>'customer_id')::uuid and g.status <> 'failed' and g.created_at > now() - interval '4 days')) then
      n_out := n_out + 1;
      continue;
    end if;
    kept := kept || it;
    tot := tot + coalesce((it->>'base_amount')::numeric, (it->>'amount')::numeric, 0);
  end loop;
  if n_out = 0 then return new; end if;
  new.items := kept;
  new.total := tot;
  new.title := case jsonb_array_length(kept) when 0 then 'No payment reminders to send' when 1 then '1 payment reminder to send'
    else jsonb_array_length(kept) || ' payment reminders to send' end;
  new.summary := coalesce(new.summary, '') || ' Left out ' || n_out || ' invoice' || case when n_out = 1 then '' else 's' end
    || ' of customers reminded in the last 4 days.';
  return new;
end $$;
revoke all on function planning.coll_skip_reminded() from public, anon, authenticated;

drop trigger if exists agent_skip_reminded on planning.agent_proposals;
create trigger agent_skip_reminded before insert on planning.agent_proposals
  for each row execute function planning.coll_skip_reminded();

notify pgrst, 'reload schema';
