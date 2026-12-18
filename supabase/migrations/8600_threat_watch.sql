-- 8600: Threat watch. Rule-based alerts about risky behaviour inside a company, shown to owners and admins
-- on Security > Behaviour anomalies (frontend/pages/dashboard/security/anomalies.tsx).
--
-- Rules (no AI, no scores, every alert says in plain English why it was flagged):
--   new_country        sign-in from a country the person has not signed in from in the 90 days before
--   odd_hours          sign-in at an hour (UTC) the person has never signed in near in the 30 days before
--   impossible_travel  two sign-ins too far apart for the time between them (faster than a plane)
--   failed_logins      many failed sign-ins for one person within an hour
--   bulk_export        an export far above the person's own normal (reads accounting.data_exports, like 1651)
--   mass_delete        many deletes by one person within an hour (reads accounting.audit_log)
--   role_grant         access raised: owner/admin given, emergency access, self-grants (access.events + audit_log)
--
-- What is reused: security.require_role (3100), accounting.audit_log (008), accounting.data_exports (807),
-- access.events (127), the escalation and export rules of public.access_alerts (1651),
-- sysadmin.server_key_check (3212) for the server-only sign-in recorder.
-- What is new: security.login_events (sign-ins did not record country or failures anywhere; auth.sessions
-- keeps only the IP of live sessions), security.threat_alerts (alerts with a status), the scan, and grc.threat_*
-- functions for the page.
--
-- Sign-ins are recorded by POST /api/security/login-event (Next API route, server key 'guard'), which reads the
-- country, city and rough position from the hosting provider's request headers. Nothing is guessed: if the
-- country or position is not known, the rules that need it skip that sign-in.
--
-- NOT APPLIED. Live database apply needs the founder's yes.
-- Additive only. Undo:
--   select cron.unschedule('threat-watch-scan');
--   drop function if exists grc.threat_watch(uuid, text), grc.threat_watch_set_status(uuid, bigint, text, text),
--     grc.threat_watch_run(uuid), grc.threat_login_record(text, text, uuid, boolean, text, text, text, double precision, double precision, text, text),
--     security.threat_watch_scan(uuid, timestamptz), security.threat_watch_scan_all();
--   drop table if exists security.threat_alerts, security.threat_watch_runs, security.login_events;

-- ---------------------------------------------------------------------------------------------------- tables

-- One row per sign-in attempt. Not per company: a person signs in once and may belong to several companies;
-- each company's scan only reads the sign-ins of its own members.
create table if not exists security.login_events (
  id bigint generated always as identity primary key,
  user_id uuid references auth.users(id) on delete cascade,
  email text check (email is null or length(email) <= 320),
  success boolean not null,
  ip inet,
  country text check (country is null or country ~ '^[A-Z]{2}$'),
  city text check (city is null or length(city) <= 120),
  latitude double precision check (latitude is null or latitude between -90 and 90),
  longitude double precision check (longitude is null or longitude between -180 and 180),
  user_agent text check (user_agent is null or length(user_agent) <= 300),
  reason text check (reason is null or length(reason) <= 200),
  created_at timestamptz not null default now()
);
create index if not exists login_events_user_time on security.login_events (user_id, created_at desc);
create index if not exists login_events_time on security.login_events (created_at desc);

create table if not exists security.threat_alerts (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  rule text not null check (rule in ('new_country', 'odd_hours', 'impossible_travel', 'failed_logins',
                                      'bulk_export', 'mass_delete', 'role_grant')),
  severity text not null check (severity in ('high', 'medium', 'low')),
  user_id uuid,
  email text,
  title text not null,
  what text not null,
  why text not null,
  evidence jsonb not null default '[]'::jsonb,
  fingerprint text not null check (length(fingerprint) between 3 and 300),
  happened_at timestamptz not null,
  status text not null default 'open' check (status in ('open', 'acknowledged', 'dismissed')),
  status_note text check (status_note is null or length(status_note) <= 500),
  status_by uuid,
  status_at timestamptz,
  created_at timestamptz not null default now(),
  unique (tenant_id, fingerprint)
);
create index if not exists threat_alerts_tenant_time on security.threat_alerts (tenant_id, happened_at desc);
create index if not exists threat_alerts_tenant_open on security.threat_alerts (tenant_id) where status = 'open';

create table if not exists security.threat_watch_runs (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  last_run_at timestamptz not null default now(),
  new_alerts int not null default 0
);

alter table security.login_events enable row level security;
alter table security.threat_alerts enable row level security;
alter table security.threat_watch_runs enable row level security;
revoke all on security.login_events, security.threat_alerts, security.threat_watch_runs from public, anon, authenticated;

-- Owners and admins of the company may read its alerts directly; all writes go through the functions below.
drop policy if exists threat_alerts_managers_read on security.threat_alerts;
create policy threat_alerts_managers_read on security.threat_alerts for select to authenticated
  using (tenant_id in (select tm.tenant_id from public.tenant_members tm
                        where tm.user_id = (select auth.uid()) and tm.role in ('owner', 'admin')));
grant select on security.threat_alerts to authenticated;

-- ---------------------------------------------------------------------------------------------------- recorder

-- Server only (the API route passes its server key). The user id is resolved from the email when not given,
-- so failed sign-ins for a real account are tied to that person; unknown emails are kept without a user.
create or replace function grc.threat_login_record(
  p_key text, p_email text, p_user uuid, p_success boolean, p_ip text,
  p_country text default null, p_city text default null,
  p_latitude double precision default null, p_longitude double precision default null,
  p_user_agent text default null, p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_email text := nullif(lower(btrim(left(coalesce(p_email, ''), 320))), '');
  v_user uuid := p_user;
  v_ip inet;
  v_country text := nullif(upper(btrim(coalesce(p_country, ''))), '');
begin
  if sysadmin.server_key_check(p_key) is null then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if p_success is null then raise exception 'Say whether the sign-in worked'; end if;
  if v_user is null and v_email is not null then
    select u.id into v_user from auth.users u where lower(u.email) = v_email limit 1;
  end if;
  if v_email is null and v_user is not null then
    select u.email::text into v_email from auth.users u where u.id = v_user;
  end if;
  begin
    v_ip := nullif(btrim(coalesce(p_ip, '')), '')::inet;
  exception when others then
    v_ip := null;
  end;
  if v_country is not null and v_country !~ '^[A-Z]{2}$' then v_country := null; end if;

  insert into security.login_events (user_id, email, success, ip, country, city, latitude, longitude, user_agent, reason)
  values (v_user, v_email, p_success, v_ip, v_country, nullif(left(btrim(coalesce(p_city, '')), 120), ''),
          case when p_latitude between -90 and 90 and p_longitude between -180 and 180 then p_latitude end,
          case when p_latitude between -90 and 90 and p_longitude between -180 and 180 then p_longitude end,
          nullif(left(coalesce(p_user_agent, ''), 300), ''), nullif(left(coalesce(p_reason, ''), 200), ''));
  return jsonb_build_object('recorded', true);
end;
$function$;

-- ---------------------------------------------------------------------------------------------------- scan

-- Runs every rule for one company over activity since p_since and stores new alerts. Safe to run again:
-- each alert has a fingerprint, so a repeat scan never duplicates. Counting alerts (failed sign-ins,
-- mass deletes) refresh their numbers while still open. Internal: no client may call it.
create or replace function security.threat_watch_scan(p_tenant uuid, p_since timestamptz default null)
returns integer
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_since timestamptz := greatest(coalesce(p_since, now() - interval '1 day'), now() - interval '90 days');
  v_before int;
  v_after int;
begin
  select count(*) into v_before from security.threat_alerts where tenant_id = p_tenant;

  -- Rule: new country. Needs 5+ earlier successful sign-ins with a known country in the 90 days before.
  insert into security.threat_alerts (tenant_id, rule, severity, user_id, email, title, what, why, evidence, fingerprint, happened_at)
  select p_tenant, 'new_country', 'medium', e.user_id, e.email, 'Sign-in from a new country',
         'Signed in from ' || e.country || coalesce(' (' || e.city || ')', '') || ' on '
           || to_char(e.created_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI') || ' UTC'
           || coalesce(' from ' || host(e.ip), ''),
         'In the 90 days before, this person signed in ' || h.n || ' times, only from ' || h.countries
           || '. They had never signed in from ' || e.country || '.',
         jsonb_build_array(jsonb_build_object('source', 'security.login_events', 'id', e.id, 'country', e.country,
           'city', e.city, 'ip', host(e.ip), 'device', left(coalesce(e.user_agent, ''), 120), 'at', e.created_at)),
         'new_country:' || e.id, e.created_at
    from security.login_events e
    join public.tenant_members tm on tm.tenant_id = p_tenant and tm.user_id = e.user_id
    cross join lateral (
      select count(*) as n, string_agg(distinct p.country, ', ') as countries, coalesce(bool_or(p.country = e.country), false) as seen
        from security.login_events p
       where p.user_id = e.user_id and p.success and p.country is not null
         and p.created_at >= e.created_at - interval '90 days' and p.created_at < e.created_at
    ) h
   where e.success and e.country is not null and e.created_at >= v_since
     and h.n >= 5 and not h.seen
  on conflict (tenant_id, fingerprint) do nothing;

  -- Rule: odd hours. Needs 10+ earlier successful sign-ins in the 30 days before; flags a sign-in when none of
  -- them was within an hour (UTC) of this one.
  insert into security.threat_alerts (tenant_id, rule, severity, user_id, email, title, what, why, evidence, fingerprint, happened_at)
  select p_tenant, 'odd_hours', 'low', e.user_id, e.email, 'Sign-in at an unusual hour',
         'Signed in at ' || to_char(e.created_at at time zone 'UTC', 'HH24:MI') || ' UTC on '
           || to_char(e.created_at at time zone 'UTC', 'YYYY-MM-DD') || coalesce(' from ' || e.country, ''),
         'In the 30 days before, this person signed in ' || h.n || ' times, most often around '
           || lpad(h.usual_hour::text, 2, '0') || ':00 UTC, and never within an hour of '
           || to_char(e.created_at at time zone 'UTC', 'HH24') || ':00 UTC.',
         jsonb_build_array(jsonb_build_object('source', 'security.login_events', 'id', e.id, 'country', e.country,
           'ip', host(e.ip), 'at', e.created_at)),
         'odd_hours:' || e.id, e.created_at
    from security.login_events e
    join public.tenant_members tm on tm.tenant_id = p_tenant and tm.user_id = e.user_id
    cross join lateral (
      select count(*) as n,
             mode() within group (order by extract(hour from p.created_at at time zone 'UTC')::int) as usual_hour,
             count(*) filter (where least(abs(extract(hour from p.created_at at time zone 'UTC')::int - extract(hour from e.created_at at time zone 'UTC')::int),
                                          24 - abs(extract(hour from p.created_at at time zone 'UTC')::int - extract(hour from e.created_at at time zone 'UTC')::int)) <= 1) as near
        from security.login_events p
       where p.user_id = e.user_id and p.success
         and p.created_at >= e.created_at - interval '30 days' and p.created_at < e.created_at
    ) h
   where e.success and e.created_at >= v_since and h.n >= 10 and h.near = 0
  on conflict (tenant_id, fingerprint) do nothing;

  -- Rule: impossible travel. Compares each successful sign-in with the person's previous one. With a known
  -- position: 500+ km apart at over 900 km/h (faster than a passenger plane) is high. Without positions:
  -- two different countries within one hour is medium.
  insert into security.threat_alerts (tenant_id, rule, severity, user_id, email, title, what, why, evidence, fingerprint, happened_at)
  select p_tenant, 'impossible_travel', case when t.km is not null then 'high' else 'medium' end, t.user_id, t.email,
         'Sign-ins too far apart, too fast',
         'Signed in from ' || coalesce(t.prev_city || ', ', '') || coalesce(t.prev_country, 'one place') || ' at '
           || to_char(t.prev_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI') || ' UTC, then from '
           || coalesce(t.city || ', ', '') || coalesce(t.country, 'another place') || ' at '
           || to_char(t.created_at at time zone 'UTC', 'HH24:MI') || ' UTC',
         case when t.km is not null
           then 'The two places are about ' || round(t.km)::text || ' km apart and only ' || round(t.minutes)::text
                || ' minutes passed. That is about ' || round(t.km / greatest(t.minutes / 60.0, 1.0 / 60))::text
                || ' km/h, faster than a plane. Someone else may be using this account.'
           else 'Two different countries only ' || round(t.minutes)::text
                || ' minutes apart. Unless a VPN is in use, someone else may be using this account.' end,
         jsonb_build_array(
           jsonb_build_object('source', 'security.login_events', 'id', t.prev_id, 'country', t.prev_country, 'city', t.prev_city, 'ip', host(t.prev_ip), 'at', t.prev_at),
           jsonb_build_object('source', 'security.login_events', 'id', t.id, 'country', t.country, 'city', t.city, 'ip', host(t.ip), 'at', t.created_at)),
         'impossible_travel:' || t.id, t.created_at
    from (
      select s.*,
             extract(epoch from (s.created_at - s.prev_at)) / 60.0 as minutes,
             case when s.latitude is not null and s.prev_lat is not null then
               2 * 6371 * asin(least(1, sqrt(
                 power(sin(radians(s.latitude - s.prev_lat) / 2), 2)
                 + cos(radians(s.prev_lat)) * cos(radians(s.latitude)) * power(sin(radians(s.longitude - s.prev_lon) / 2), 2))))
             end as km
        from (
          select e.id, e.user_id, e.email, e.ip, e.country, e.city, e.latitude, e.longitude, e.created_at,
                 lag(e.id) over w as prev_id, lag(e.ip) over w as prev_ip, lag(e.country) over w as prev_country,
                 lag(e.city) over w as prev_city, lag(e.latitude) over w as prev_lat,
                 lag(e.longitude) over w as prev_lon, lag(e.created_at) over w as prev_at
            from security.login_events e
            join public.tenant_members tm on tm.tenant_id = p_tenant and tm.user_id = e.user_id
           where e.success and e.created_at >= v_since - interval '1 day'
          window w as (partition by e.user_id order by e.created_at)
        ) s
       where s.prev_at is not null and s.created_at >= v_since
    ) t
   where (t.km is not null and t.km >= 500 and t.km / greatest(t.minutes / 60.0, 1.0 / 60) > 900)
      or (t.km is null and t.country is not null and t.prev_country is not null
          and t.country <> t.prev_country and t.minutes <= 60)
  on conflict (tenant_id, fingerprint) do nothing;

  -- Rule: many failed sign-ins. 5+ failures for one person within one clock hour is medium; 15+ or a
  -- successful sign-in from a different address within the hour after is high.
  insert into security.threat_alerts (tenant_id, rule, severity, user_id, email, title, what, why, evidence, fingerprint, happened_at)
  select p_tenant, 'failed_logins',
         case when f.n >= 15 or f.later_success_ip is not null then 'high' else 'medium' end,
         f.user_id, f.email, 'Many failed sign-ins',
         f.n || ' failed sign-ins between ' || to_char(f.hour at time zone 'UTC', 'YYYY-MM-DD HH24:00') || ' and '
           || to_char((f.hour + interval '1 hour') at time zone 'UTC', 'HH24:00') || ' UTC from ' || f.ips || ' address(es)'
           || coalesce(', countries ' || f.countries, ''),
         'Five or more wrong passwords in an hour can mean someone is guessing the password.'
           || case when f.later_success_ip is not null
                then ' Then a sign-in worked from ' || f.later_success_ip || ', an address not used in the failed tries.'
                else '' end,
         jsonb_build_array(jsonb_build_object('source', 'security.login_events', 'failed', f.n, 'addresses', f.ip_list,
           'first', f.first_at, 'last', f.last_at)),
         'failed_logins:' || f.user_id || ':' || to_char(f.hour at time zone 'UTC', 'YYYYMMDDHH24'), f.last_at
    from (
      select e.user_id, max(e.email) as email, date_trunc('hour', e.created_at, 'UTC') as hour, count(*) as n,
             count(distinct e.ip) as ips, string_agg(distinct e.country, ', ') as countries,
             to_jsonb((array_agg(distinct host(e.ip)) filter (where e.ip is not null))[1:10]) as ip_list,
             min(e.created_at) as first_at, max(e.created_at) as last_at
        from security.login_events e
        join public.tenant_members tm on tm.tenant_id = p_tenant and tm.user_id = e.user_id
       where not e.success and e.created_at >= date_trunc('hour', v_since, 'UTC')
       group by e.user_id, date_trunc('hour', e.created_at, 'UTC')
      having count(*) >= 5
    ) g
    cross join lateral (
      select (select host(s.ip) from security.login_events s
               where s.user_id = g.user_id and s.success and s.ip is not null
                 and s.created_at > g.last_at and s.created_at <= g.last_at + interval '1 hour'
                 and not exists (select 1 from security.login_events x
                                  where x.user_id = g.user_id and not x.success and x.ip = s.ip
                                    and x.created_at between g.first_at and g.last_at)
               order by s.created_at limit 1) as later_success_ip
    ) l
    cross join lateral (select g.*, l.later_success_ip) f
  on conflict (tenant_id, fingerprint) do update
    set severity = excluded.severity, what = excluded.what, why = excluded.why,
        evidence = excluded.evidence, happened_at = excluded.happened_at
    where security.threat_alerts.status = 'open';

  -- Rule: bulk export (the 1651 rule): 500+ rows and over 3x the person's average export in the 30 days
  -- before (high over 10x). A first-ever export of 5,000+ rows is medium.
  insert into security.threat_alerts (tenant_id, rule, severity, user_id, email, title, what, why, evidence, fingerprint, happened_at)
  select p_tenant, 'bulk_export',
         case when b.prior_n > 0 and b.row_count > 10 * greatest(b.avg_rows, 50) then 'high' else 'medium' end,
         b.user_id, b.user_email, 'Large data export',
         'Exported ' || b.row_count || ' rows (' || b.format || ') from ' || cardinality(b.tables) || ' table(s) on '
           || to_char(b.created_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI') || ' UTC',
         case when b.prior_n > 0
           then 'Their average export in the 30 days before was ' || round(b.avg_rows)::text || ' rows over '
                || b.prior_n || ' export(s). This one is ' || round(b.row_count / greatest(b.avg_rows, 1))::text || ' times bigger.'
           else 'This person had not exported anything in the 30 days before, and this export is very large.' end,
         jsonb_build_array(jsonb_build_object('source', 'accounting.data_exports', 'id', b.id, 'rows', b.row_count,
           'format', b.format, 'tables', to_jsonb(b.tables[1:10]), 'at', b.created_at)),
         'bulk_export:' || b.id, b.created_at
    from (
      select x.*, coalesce(p.avg_rows, 0) as avg_rows, coalesce(p.n, 0) as prior_n
        from accounting.data_exports x
        cross join lateral (
          select avg(q.row_count) as avg_rows, count(*) as n from accounting.data_exports q
           where q.tenant_id = p_tenant and q.user_id = x.user_id
             and q.created_at >= x.created_at - interval '30 days' and q.created_at < x.created_at
        ) p
       where x.tenant_id = p_tenant and x.created_at >= v_since
    ) b
   where (b.prior_n > 0 and b.row_count >= 500 and b.row_count > 3 * b.avg_rows)
      or (b.prior_n = 0 and b.row_count >= 5000)
  on conflict (tenant_id, fingerprint) do nothing;

  -- Rule: mass delete. 50+ deletes by one person within one clock hour is medium, 200+ is high.
  -- accounting.audit_log.created_at has no time zone and is written in UTC.
  insert into security.threat_alerts (tenant_id, rule, severity, user_id, email, title, what, why, evidence, fingerprint, happened_at)
  select p_tenant, 'mass_delete', case when d.n >= 200 then 'high' else 'medium' end, d.user_id, d.email,
         'Many records deleted',
         d.n || ' records deleted between ' || to_char(d.hour, 'YYYY-MM-DD HH24:00') || ' and '
           || to_char(d.hour + interval '1 hour', 'HH24:00') || ' UTC, mostly from ' || d.top_table,
         'In the 30 days before, this person deleted about ' || round(d.usual_per_day, 1)::text
           || ' records a day. Deleting this many at once can be a mistake or an attempt to remove data.',
         jsonb_build_array(jsonb_build_object('source', 'accounting.audit_log', 'deleted', d.n, 'tables', d.tables,
           'first', d.first_at, 'last', d.last_at)),
         'mass_delete:' || d.user_id || ':' || to_char(d.hour, 'YYYYMMDDHH24'), d.last_at at time zone 'UTC'
    from (
      select al.user_id, max(al.user_email) as email, date_trunc('hour', al.created_at) as hour, count(*) as n,
             mode() within group (order by al.table_name) as top_table,
             to_jsonb((array_agg(distinct al.table_name))[1:10]) as tables,
             min(al.created_at) as first_at, max(al.created_at) as last_at
        from accounting.audit_log al
       where al.tenant_id = p_tenant and al.action = 'delete' and al.user_id is not null
         and al.created_at >= date_trunc('hour', v_since at time zone 'UTC')
       group by al.user_id, date_trunc('hour', al.created_at)
      having count(*) >= 50
    ) g
    cross join lateral (
      select count(*) / 30.0 as usual_per_day from accounting.audit_log q
       where q.tenant_id = p_tenant and q.user_id = g.user_id and q.action = 'delete'
         and q.created_at >= g.hour - interval '30 days' and q.created_at < g.hour
    ) u
    cross join lateral (select g.*, u.usual_per_day) d
  on conflict (tenant_id, fingerprint) do update
    set severity = excluded.severity, what = excluded.what, why = excluded.why,
        evidence = excluded.evidence, happened_at = excluded.happened_at
    where security.threat_alerts.status = 'open';

  -- Rule: access raised (the 1651 escalation rule, with plain reasons). Someone made owner or admin, emergency
  -- access opened, or a person raising their own access is high; any other role, exception or cover is medium.
  insert into security.threat_alerts (tenant_id, rule, severity, user_id, email, title, what, why, evidence, fingerprint, happened_at)
  select p_tenant, 'role_grant',
         case when ev.kind = 'break_glass' or ev.user_id = ev.target_user
                   or coalesce(ev.detail->>'role', ev.detail->>'base_role', ev.perm_key, '') ilike any (array['%admin%', '%owner%'])
              then 'high' else 'medium' end,
         ev.user_id, (select u.email::text from auth.users u where u.id = ev.user_id),
         'Access raised',
         case ev.kind when 'role_assigned' then 'Gave a role' when 'override' then 'Set a permission exception'
                      when 'break_glass' then 'Opened emergency access' else 'Gave cover' end
           || coalesce(' to ' || (select u.email::text from auth.users u where u.id = ev.target_user), '')
           || coalesce(' (' || coalesce(ev.detail->>'role', ev.perm_key) || ')', ''),
         case when ev.user_id = ev.target_user then 'This person raised their own access.'
              when ev.kind = 'break_glass' then 'Emergency access skips the normal permission rules.'
              when coalesce(ev.detail->>'role', ev.detail->>'base_role', ev.perm_key, '') ilike any (array['%admin%', '%owner%'])
                then 'Admin-level access lets someone see and change almost everything, including who has access.'
              else 'Access was widened. Check it was expected.' end,
         jsonb_build_array(jsonb_build_object('source', 'access.events', 'id', ev.id, 'kind', ev.kind,
           'permission', ev.perm_key, 'target_user', ev.target_user, 'detail', ev.detail, 'at', ev.created_at)),
         'role_grant:event:' || ev.id, ev.created_at
    from access.events ev
   where ev.tenant_id = p_tenant and ev.created_at >= v_since
     and ev.kind in ('role_assigned', 'override', 'break_glass', 'delegated')
     and not (ev.kind = 'override' and coalesce(ev.detail->>'effect', '') = 'deny')
  on conflict (tenant_id, fingerprint) do nothing;

  insert into security.threat_alerts (tenant_id, rule, severity, user_id, email, title, what, why, evidence, fingerprint, happened_at)
  select p_tenant, 'role_grant', 'high', al.user_id, al.user_email, 'Made owner or admin',
         case when al.action = 'insert' then 'Added a member as ' else 'Changed a member to ' end
           || coalesce(al.changes->'role'->>'to', al.changes->>'role')
           || coalesce(' (' || (select u.email::text from auth.users u
                                 where u.id::text = coalesce(al.changes->>'user_id', al.row_id)) || ')', ''),
         case when al.user_id::text = coalesce(al.changes->>'user_id', al.row_id)
              then 'This person made themselves ' || coalesce(al.changes->'role'->>'to', al.changes->>'role') || '.'
              else 'Owners and admins can see and change almost everything, including who has access.' end,
         jsonb_build_array(jsonb_build_object('source', 'accounting.audit_log', 'id', al.id, 'table', 'tenant_members',
           'action', al.action, 'changes', al.changes, 'at', al.created_at)),
         'role_grant:member:' || al.id, al.created_at at time zone 'UTC'
    from accounting.audit_log al
   where al.tenant_id = p_tenant and al.table_name = 'tenant_members'
     and al.created_at >= (v_since at time zone 'UTC')
     and al.action in ('insert', 'update')
     and coalesce(al.changes->'role'->>'to', case when al.action = 'insert' then al.changes->>'role' end) in ('owner', 'admin')
  on conflict (tenant_id, fingerprint) do nothing;

  select count(*) into v_after from security.threat_alerts where tenant_id = p_tenant;
  insert into security.threat_watch_runs (tenant_id, last_run_at, new_alerts)
  values (p_tenant, now(), v_after - v_before)
  on conflict (tenant_id) do update set last_run_at = excluded.last_run_at, new_alerts = excluded.new_alerts;
  return v_after - v_before;
end;
$function$;

-- For pg_cron: every company, the last day of activity (fingerprints stop repeats), plus clean-up of
-- sign-in records older than 180 days.
create or replace function security.threat_watch_scan_all()
returns integer
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_tenant uuid;
  v_total int := 0;
begin
  for v_tenant in select t.id from public.tenants t loop
    begin
      v_total := v_total + security.threat_watch_scan(v_tenant, now() - interval '1 day');
    exception when others then
      raise warning 'threat watch scan failed for %: %', v_tenant, sqlerrm;
    end;
  end loop;
  delete from security.login_events where created_at < now() - interval '180 days';
  return v_total;
end;
$function$;

-- ---------------------------------------------------------------------------------------------------- page

create or replace function grc.threat_watch(p_tenant uuid, p_status text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
begin
  perform security.require_role(p_tenant, array['owner', 'admin', 'compliance_officer']);
  if p_status is not null and p_status not in ('open', 'acknowledged', 'dismissed') then
    raise exception 'Status must be open, acknowledged or dismissed';
  end if;
  return jsonb_build_object(
    'alerts', coalesce((
      select jsonb_agg(to_jsonb(a) order by a.happened_at desc)
        from (select x.id, x.rule, x.severity, x.user_id, x.email, x.title, x.what, x.why, x.evidence,
                     x.happened_at, x.status, x.status_note, x.status_at,
                     (select u.email::text from auth.users u where u.id = x.status_by) as status_by_email
                from security.threat_alerts x
               where x.tenant_id = p_tenant and (p_status is null or x.status = p_status)
               order by x.happened_at desc
               limit 200) a), '[]'::jsonb),
    'open', (select jsonb_build_object(
               'high', count(*) filter (where severity = 'high'),
               'medium', count(*) filter (where severity = 'medium'),
               'low', count(*) filter (where severity = 'low'))
               from security.threat_alerts where tenant_id = p_tenant and status = 'open'),
    'last_run_at', (select r.last_run_at from security.threat_watch_runs r where r.tenant_id = p_tenant),
    'sign_ins_30d', (select count(*) from security.login_events e
                       join public.tenant_members tm on tm.tenant_id = p_tenant and tm.user_id = e.user_id
                      where e.created_at >= now() - interval '30 days')
  );
end;
$function$;

create or replace function grc.threat_watch_set_status(p_tenant uuid, p_id bigint, p_status text, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  if coalesce(p_status, '') not in ('open', 'acknowledged', 'dismissed') then
    raise exception 'Status must be open, acknowledged or dismissed';
  end if;
  update security.threat_alerts
     set status = p_status,
         status_note = nullif(left(btrim(coalesce(p_note, '')), 500), ''),
         status_by = case when p_status = 'open' then null else auth.uid() end,
         status_at = case when p_status = 'open' then null else now() end
   where tenant_id = p_tenant and id = p_id;
  if not found then raise exception 'Not found'; end if;
  return jsonb_build_object('id', p_id, 'status', p_status);
end;
$function$;

-- "Check now" on the page: the last 7 days for this company.
create or replace function grc.threat_watch_run(p_tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  return jsonb_build_object('new_alerts', security.threat_watch_scan(p_tenant, now() - interval '7 days'));
end;
$function$;

revoke all on function grc.threat_login_record(text, text, uuid, boolean, text, text, text, double precision, double precision, text, text),
  security.threat_watch_scan(uuid, timestamptz), security.threat_watch_scan_all(),
  grc.threat_watch(uuid, text), grc.threat_watch_set_status(uuid, bigint, text, text), grc.threat_watch_run(uuid)
  from public, anon, authenticated;
grant execute on function grc.threat_watch(uuid, text), grc.threat_watch_set_status(uuid, bigint, text, text),
  grc.threat_watch_run(uuid) to authenticated;
-- The recorder is key-checked inside (like public.srv_rate_hit), so the server route can call it with the public key.
grant execute on function grc.threat_login_record(text, text, uuid, boolean, text, text, text, double precision, double precision, text, text)
  to anon, authenticated, service_role;

-- Let the 'guard' server key open the recorder (server keys only open functions under their scopes, 3212/8454).
-- Guarded: does nothing where sysadmin.server_keys is missing.
do $$
begin
  if to_regclass('sysadmin.server_keys') is not null then
    update sysadmin.server_keys
       set scopes = scopes || array['grc.threat_login_']
     where name = 'guard' and not ('grc.threat_login_' = any (scopes));
  end if;
end $$;

-- ---------------------------------------------------------------------------------------------------- schedule

-- Every 15 minutes. Guarded: only where pg_cron is installed and the job is not already there.
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    if not exists (select 1 from cron.job where jobname = 'threat-watch-scan') then
      perform cron.schedule('threat-watch-scan', '4-59/15 * * * *', 'select security.threat_watch_scan_all()');
    end if;
  end if;
end $$;

notify pgrst, 'reload schema';
