-- Wave 10, gap register category 58 "Audit Logs":
--   "Audit log analytics AI"    -> accounting.audit_activity_summary (dashboard aggregates)
--   "Anomaly detection in logs" -> accounting.audit_user_daily_counts + accounting.audit_off_hours_events
--     (raw inputs; the deterministic volume-spike and off-hours rules themselves run in Node, see
--     backend/services/accounting-service/audit-analytics-calc.js, so they stay unit-tested and easy
--     to read - this migration only reads and shapes accounting.audit_log, it does not score anything)
--
-- NOT APPLIED. Live database apply needs the founder's yes.
--
-- Honest data-depth note: as of this migration, accounting.audit_log holds about six weeks of mostly
-- seeded/test traffic across a handful of users per tenant. The volume-spike rule in
-- audit-analytics-calc.js requires a minimum number of active baseline days before it will flag
-- anything specifically because of this - with so little real history, a looser rule would mostly
-- flag noise, not genuine anomalies. Both the summary and the anomaly inputs below read only
-- accounting.audit_log, which is the one generic, cross-module (table_name/schema_name-tagged) audit
-- trail in this database; the numerous other `*audit*` tables found during research are either
-- domain-specific registers (compliance.audit_log for compliance test engagements, grc.audits for
-- governance audits, hr.payroll_audit_log, sysadmin.audit for platform admin actions, etc.) or the
-- pre-existing event-trigger alert system (accounting.audit_alert_rules/audit_alerts) and the
-- financial-transaction anomaly scanner (accounting.run_anomaly_scan, duplicate bills/payments,
-- Benford's law, statistical outliers on journals and bills) - neither of which looks at "how many
-- actions did this person do today" the way this migration's functions do. No existing function
-- or frontend route provides this per-day/per-user/per-table rollup, so this is additive, not a
-- duplicate.
--
-- Access: GET /audit already restricts the raw audit trail to owners and admins (see
-- accounting.audit_require, "Only an owner or admin can see the audit trail"); the functions below
-- call that same helper, so analytics and anomaly flags are no more exposed than the raw log already is.
-- Accountants and viewers get neither the raw trail nor these aggregates.

create or replace function accounting.audit_activity_summary(p_tenant uuid, p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_from date := coalesce(p_from, current_date - 29);
  v_to date := coalesce(p_to, current_date);
begin
  perform accounting.audit_require(p_tenant);
  if v_from > v_to then
    raise exception 'from must be on or before to';
  end if;
  if v_to - v_from > 366 then
    raise exception 'Pick a range of at most 366 days';
  end if;

  return jsonb_build_object(
    'from', v_from,
    'to', v_to,
    'total_actions', (select count(*) from accounting.audit_log a
      where a.tenant_id = p_tenant and a.created_at >= v_from and a.created_at < v_to + 1),
    'distinct_users', (select count(distinct a.user_id) from accounting.audit_log a
      where a.tenant_id = p_tenant and a.created_at >= v_from and a.created_at < v_to + 1),
    'distinct_tables', (select count(distinct a.table_name) from accounting.audit_log a
      where a.tenant_id = p_tenant and a.created_at >= v_from and a.created_at < v_to + 1),
    'by_day', coalesce((select jsonb_agg(jsonb_build_object('day', d.day, 'total', d.total) order by d.day) from (
      select a.created_at::date as day, count(*) as total from accounting.audit_log a
        where a.tenant_id = p_tenant and a.created_at >= v_from and a.created_at < v_to + 1
        group by a.created_at::date) d), '[]'::jsonb),
    'by_user', coalesce((select jsonb_agg(jsonb_build_object('user_id', u.user_id, 'user_email', u.user_email, 'total', u.total)
        order by u.total desc, u.user_email) from (
      select a.user_id, a.user_email, count(*) as total from accounting.audit_log a
        where a.tenant_id = p_tenant and a.created_at >= v_from and a.created_at < v_to + 1
        group by a.user_id, a.user_email) u), '[]'::jsonb),
    'by_table', coalesce((select jsonb_agg(jsonb_build_object('table_name', t.table_name, 'total', t.total)
        order by t.total desc, t.table_name) from (
      select coalesce(a.table_name, '(unknown)') as table_name, count(*) as total from accounting.audit_log a
        where a.tenant_id = p_tenant and a.created_at >= v_from and a.created_at < v_to + 1
        group by coalesce(a.table_name, '(unknown)')
        order by count(*) desc limit 20) t), '[]'::jsonb)
  );
end;
$function$;

-- Raw per-user, per-day action counts for the date range plus enough trailing history
-- (p_lookback_days before p_from) for the Node-side volume-spike rule to compute each user's
-- baseline. No scoring happens here: this is a plain GROUP BY, read by audit-analytics-calc.js.
create or replace function accounting.audit_user_daily_counts(p_tenant uuid, p_from date, p_to date, p_lookback_days integer default 14)
returns table(user_id uuid, user_email text, day date, action_count integer)
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_from date := coalesce(p_from, current_date - 29);
  v_to date := coalesce(p_to, current_date);
  v_lookback int := least(greatest(coalesce(p_lookback_days, 14), 0), 366);
  v_hist date;
begin
  perform accounting.audit_require(p_tenant);
  if v_from > v_to then
    raise exception 'from must be on or before to';
  end if;
  if v_to - v_from > 366 then
    raise exception 'Pick a range of at most 366 days';
  end if;
  v_hist := v_from - v_lookback;

  return query
    select a.user_id, a.user_email, a.created_at::date as day, count(*)::int as action_count
      from accounting.audit_log a
     where a.tenant_id = p_tenant and a.user_id is not null
       and a.created_at >= v_hist and a.created_at < v_to + 1
     group by a.user_id, a.user_email, a.created_at::date;
end;
$function$;

-- Raw actions outside the 06:00-22:00 UTC window for the date range (see the migration header for
-- the honest caveat: this is UTC clock time, not each tenant's local business hours). No scoring:
-- the "is this off hours" check itself is intentionally kept in audit-analytics-calc.js so it stays
-- unit-tested; this function only supplies the candidate rows.
create or replace function accounting.audit_off_hours_events(p_tenant uuid, p_from date, p_to date, p_limit integer default 200)
returns table(id uuid, user_id uuid, user_email text, table_name text, action text, created_at timestamp)
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_from date := coalesce(p_from, current_date - 29);
  v_to date := coalesce(p_to, current_date);
  v_limit int := least(greatest(coalesce(p_limit, 200), 1), 2000);
begin
  perform accounting.audit_require(p_tenant);
  if v_from > v_to then
    raise exception 'from must be on or before to';
  end if;
  if v_to - v_from > 366 then
    raise exception 'Pick a range of at most 366 days';
  end if;

  return query
    select a.id, a.user_id, a.user_email, a.table_name, a.action, a.created_at
      from accounting.audit_log a
     where a.tenant_id = p_tenant and a.user_id is not null
       and a.created_at >= v_from and a.created_at < v_to + 1
       and (extract(hour from a.created_at) < 6 or extract(hour from a.created_at) >= 22)
     order by a.created_at desc
     limit v_limit;
end;
$function$;

grant execute on function accounting.audit_activity_summary(uuid, date, date) to authenticated;
grant execute on function accounting.audit_user_daily_counts(uuid, date, date, integer) to authenticated;
grant execute on function accounting.audit_off_hours_events(uuid, date, date, integer) to authenticated;
