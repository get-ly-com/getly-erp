-- 8920 QR attendance: staff scan a changing QR code on a screen at work to check in and out.
-- Scans write to hr.attendance through hr.clock_toggle, so approvals, overtime and payroll use them as they are.
--   hr.attendance_rules  one row per company: planned day, days off, grace, half day, QR only
--   hr.qr_devices        screens: place, area (GPS), allowed networks. Only a hash of the screen's link is kept
--   hr.qr_tokens         the codes: random, short-lived, used once
--   hr.qr_scans          every scan that worked or was refused. Keeps the distance, never where the person was
-- Staff functions run as the signed-in person. The screen itself has no sign-in: public.qr_display checks its secret link.

-- 1. Tables ---------------------------------------------------------------------------------------------------------
create table if not exists hr.attendance_rules (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  time_zone text not null default 'UTC' check (length(time_zone) between 1 and 64),
  start_time time not null default '09:00',
  end_time time not null default '17:00',
  break_minutes int not null default 0 check (break_minutes between 0 and 240),
  work_days int[] not null default '{1,2,3,4,5}' check (work_days <@ '{1,2,3,4,5,6,7}'::int[] and cardinality(work_days) between 1 and 7),
  late_grace int not null default 5 check (late_grace between 0 and 180),
  early_grace int not null default 5 check (early_grace between 0 and 180),
  late_exit_grace int not null default 15 check (late_exit_grace between 0 and 180),
  half_day_hours numeric(4,2) not null default 4 check (half_day_hours between 0 and 12),
  min_gap_seconds int not null default 60 check (min_gap_seconds between 60 and 3600),
  qr_only boolean not null default false,
  log_days int not null default 180 check (log_days between 30 and 730),
  live_topic uuid not null default gen_random_uuid(),
  updated_by uuid, updated_at timestamptz not null default now(),
  check (start_time <> end_time)
);

create table if not exists hr.qr_devices (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 80),
  place text check (length(place) <= 160),
  is_active boolean not null default true,
  geofence boolean not null default false,
  lat numeric(9,6) check (lat between -90 and 90),
  lng numeric(9,6) check (lng between -180 and 180),
  radius_m int not null default 100 check (radius_m between 20 and 5000),
  allowed_ips cidr[] not null default '{}' check (cardinality(allowed_ips) <= 20),
  token_seconds int not null default 20 check (token_seconds between 10 and 120),
  key_hash text unique,
  screen_hash text,
  live_topic uuid not null default gen_random_uuid(),
  last_seen_at timestamptz,
  created_by uuid, created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  check ((lat is null) = (lng is null)),
  check (not geofence or lat is not null)
);
create unique index if not exists qr_devices_name_idx on hr.qr_devices (tenant_id, lower(btrim(name)));

create table if not exists hr.qr_tokens (
  token text primary key,
  device_id uuid not null references hr.qr_devices(id) on delete cascade,
  created_at timestamptz not null default now(),
  shown_until timestamptz not null,
  used_at timestamptz, used_by uuid, result jsonb
);
create index if not exists qr_tokens_device_idx on hr.qr_tokens (device_id, shown_until);

create table if not exists hr.qr_scans (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  device_id uuid references hr.qr_devices(id) on delete set null,
  device_name text,
  employee_id uuid references hr.employees(id) on delete cascade,
  user_id uuid,
  attendance_id uuid references hr.attendance(id) on delete set null,
  at timestamptz not null default now(),
  result text not null check (result in ('in', 'out', 'refused')),
  reason text, message text,
  distance_m int, accuracy_m int, ip inet, agent text check (length(agent) <= 200)
);
create index if not exists qr_scans_tenant_idx on hr.qr_scans (tenant_id, id desc);
create index if not exists qr_scans_employee_idx on hr.qr_scans (employee_id, at desc);
create index if not exists qr_scans_user_idx on hr.qr_scans (user_id, at desc);
create index if not exists qr_scans_device_idx on hr.qr_scans (device_id, at desc);
create index if not exists qr_scans_attendance_idx on hr.qr_scans (attendance_id);

-- No policies on purpose: every read and write goes through the functions below
alter table hr.attendance_rules enable row level security;
alter table hr.qr_devices enable row level security;
alter table hr.qr_tokens enable row level security;
alter table hr.qr_scans enable row level security;
revoke all on hr.attendance_rules, hr.qr_devices, hr.qr_tokens, hr.qr_scans from public, anon, authenticated;

-- Who changed a screen's area or the rules goes in the audit trail; a screen reporting in does not
drop trigger if exists audit_row on hr.qr_devices;
create trigger audit_row after insert or delete or update of name, place, is_active, geofence, lat, lng, radius_m, allowed_ips, token_seconds, key_hash
  on hr.qr_devices for each row execute function accounting.audit_row('', 'key_hash,screen_hash,live_topic');
drop trigger if exists audit_row on hr.attendance_rules;
create trigger audit_row after insert or delete or update on hr.attendance_rules
  for each row execute function accounting.audit_row('tenant_id', 'live_topic');

-- Gives up rather than making everyone's clock-in wait behind it
set local lock_timeout = '5s';
alter table hr.attendance drop constraint if exists attendance_source_check;
alter table hr.attendance add constraint attendance_source_check check (source in ('self', 'kiosk', 'manual', 'qr'));

-- 2. Small helpers (not callable from the app) ------------------------------------------------------------------------
create or replace function hr.qr_rules(p_tenant uuid) returns hr.attendance_rules
language plpgsql stable security definer set search_path = '' as $$
declare r hr.attendance_rules;
begin
  select * into r from hr.attendance_rules where tenant_id = p_tenant;
  if found then return r; end if;
  r.tenant_id := p_tenant; r.start_time := '09:00'; r.end_time := '17:00'; r.break_minutes := 0; r.work_days := '{1,2,3,4,5}';
  r.late_grace := 5; r.early_grace := 5; r.late_exit_grace := 15; r.half_day_hours := 4; r.min_gap_seconds := 60; r.qr_only := false; r.log_days := 180;
  -- hr.valid_tz reads every time zone file on the server, too slow for something asked every few seconds.
  -- So the zone is checked once here, and saved rules are checked when they are saved.
  begin
    select coalesce(max(time_zone), 'UTC') into r.time_zone from hr.rota_rules where tenant_id = p_tenant;
    perform now() at time zone r.time_zone;
  exception when invalid_parameter_value then r.time_zone := 'UTC'; end;
  return r;
end $$;

create or replace function hr.qr_metres(a_lat numeric, a_lng numeric, b_lat numeric, b_lng numeric) returns int
language sql immutable set search_path = '' as $$
  select round(12742000 * asin(least(1, sqrt(
    power(sin(radians((b_lat - a_lat)::float8) / 2), 2)
    + cos(radians(a_lat::float8)) * cos(radians(b_lat::float8)) * power(sin(radians((b_lng - a_lng)::float8) / 2), 2)))))::int $$;

-- Tells open screens and dashboards to look again. The message is empty; anyone who misses it still asks every few seconds.
create or replace function hr.qr_nudge(p_topic uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_topic is not null then perform realtime.send('{}'::jsonb, 'changed', 'qr-attendance:' || p_topic, false); end if;
exception when others then null;
end $$;

-- With "QR only" on, staff can't clock in from the app or change their own time. Owners, admins and managers still can for others.
create or replace function hr.qr_only_check(p_tenant uuid, p_employee uuid) returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if exists (select 1 from hr.attendance_rules where tenant_id = p_tenant and qr_only)
     and exists (select 1 from hr.qr_devices where tenant_id = p_tenant and is_active)
     and exists (select 1 from hr.employees where id = p_employee and tenant_id = p_tenant and user_id = auth.uid())
     and not hr.decides_for(p_tenant, p_employee) then
    raise exception 'Your company records time by scanning the QR code at work. Ask your manager to fix a missed scan.';
  end if;
end $$;

-- One line in each of the three functions staff use for their own time. Patched in place, so later fixes to them are kept.
do $patch$
declare f record; def text;
begin
  for f in select * from (values
      ('hr.clock(uuid,text)', '  result := hr.clock_toggle(person, p_tz, ''self'');', '  PERFORM hr.qr_only_check(p_tenant, person.id);'),
      ('hr.save_attendance(uuid,uuid,jsonb)', '  IF v_in IS NULL THEN', '  PERFORM hr.qr_only_check(p_tenant, v_employee);'),
      ('hr.delete_attendance(uuid,uuid)', '  DELETE FROM hr.attendance WHERE id = p_entry;', '  PERFORM hr.qr_only_check(p_tenant, entry.employee_id);')
    ) as t(fn, anchor, line) loop
    def := pg_get_functiondef(f.fn::regprocedure);
    if position('hr.qr_only_check' in def) > 0 then continue; end if;
    if (length(def) - length(replace(def, f.anchor, ''))) <> length(f.anchor) then raise exception '8920: % has changed, check it by hand', f.fn; end if;
    execute replace(def, f.anchor, f.line || E'\n' || f.anchor);
  end loop;
end $patch$;

-- 3. The day by day picture --------------------------------------------------------------------------------------------
-- One row per person per day. The plan comes from the published rota when that person has one that week, otherwise from the
-- company's usual day. Days off, public holidays and approved leave are never counted as absent.
-- Time is saved under the date someone came in. Here it counts for the shift it belongs to, so a night shift, or coming in at 23:55
-- for a midnight start, stays with the right day. Only this picture does that; the saved date, which payroll uses, isn't touched.
create or replace function hr.qr_days(p_tenant uuid, p_from date, p_to date, p_employee uuid default null)
returns table (employee_id uuid, name text, employee_number int, department text, day date, plan text, plan_start timestamptz, plan_end timestamptz,
  plan_hours numeric, first_in timestamptz, last_out timestamptz, sessions int, is_open boolean, hours numeric,
  late_min int, early_min int, variance numeric, status text, open_since timestamptz, session_ids uuid[])
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare r hr.attendance_rules := hr.qr_rules(p_tenant); v_tz text := r.time_zone; v_all boolean := hr.is_manager(p_tenant);
  v_today date := (now() at time zone v_tz)::date;
  v_end_next interval := case when r.end_time <= r.start_time then interval '1 day' else interval '0' end;
  v_usual numeric := greatest(0, round((extract(epoch from (r.end_time - r.start_time + v_end_next)) / 3600 - r.break_minutes / 60.0)::numeric, 2));
begin
  return query
  with people as (
    select e.id, btrim(e.first_name || ' ' || e.last_name) as nm, e.employee_number as num, d.name as dep, e.start_date, e.end_date, e.employment_type
    from hr.employees e left join hr.employees m on m.id = e.manager_id left join hr.departments d on d.id = e.department_id
    where e.tenant_id = p_tenant and (p_employee is null or e.id = p_employee)
      and (v_all or e.user_id = auth.uid() or m.user_id = auth.uid())
  ), rota as (
    select s.employee_id as emp, s.shift_date as d, min(s.starts_at) as s, max(s.ends_at) as e, sum(s.hours) as h, sum(s.break_minutes) as b
    from hr.rota_shifts s where s.tenant_id = p_tenant and s.published and s.employee_id is not null
      and s.shift_date between date_trunc('week', p_from - 1)::date and date_trunc('week', p_to + 1)::date + 6
    group by 1, 2
  ), rota_week as (select distinct emp, date_trunc('week', d)::date as w from rota
  ), base as materialized (  -- one day extra on each side, for time that belongs to the day before or after
    select p.*, g.d::date as d, ro.s as rs, ro.e as re, ro.h as rh, ro.b as rb, rw.emp is not null as on_rota,
      exists (select 1 from hr.holidays hd where hd.tenant_id = p_tenant and hd.holiday_date = g.d::date) as hol,
      (select case when bool_or(not l.half_day) then 'full' when count(*) > 0 then 'half' end from hr.leave_requests l
        where l.tenant_id = p_tenant and l.employee_id = p.id and l.status = 'approved' and g.d::date between l.start_date and l.end_date) as lv
    from people p cross join generate_series(p_from - 1, p_to + 1, interval '1 day') g(d)
    left join rota ro on ro.emp = p.id and ro.d = g.d::date
    left join rota_week rw on rw.emp = p.id and rw.w = date_trunc('week', g.d)::date
    where g.d::date >= p.start_date and (p.end_date is null or g.d::date <= p.end_date)
  ), planned as (
    select b.*, case when b.rs is not null and b.lv is distinct from 'full' then 'rota'
        when b.lv = 'full' and (b.rs is not null or (not b.hol and not b.on_rota and extract(isodow from b.d)::int = any (r.work_days))) then 'leave'
        when b.hol then 'holiday' when b.on_rota then 'off'
        when extract(isodow from b.d)::int = any (r.work_days) then 'usual' else 'off' end as pl
    from base b
  ), timed as materialized (
    select x.*, x.pl in ('rota', 'usual') as due,
      case x.pl when 'rota' then x.rs at time zone v_tz when 'usual' then (x.d + r.start_time) at time zone v_tz end as ps,
      case x.pl when 'rota' then x.re at time zone v_tz when 'usual' then (x.d + r.end_time + v_end_next) at time zone v_tz end as pe,
      case x.pl when 'rota' then x.rh when 'usual' then v_usual else 0 end * case when x.lv = 'half' then 0.5 else 1 end as ph,
      case when x.lv is null then case x.pl when 'rota' then coalesce(x.rb, 0) when 'usual' then r.break_minutes else 0 end / 60.0 else 0 end as pb
    from planned x
  ), placed as (  -- each session goes to the shift it started in, or came early for; failing that, the date it was saved under
    select distinct on (a.id) a.id, a.employee_id as emp, a.check_in, a.check_out, a.hours, a.break_minutes, coalesce(x.d, a.work_date) as d
    from hr.attendance a cross join (values (-1), (0), (1)) o(n)
    left join timed x on x.id = a.employee_id and x.d = a.work_date + o.n and x.due and a.check_in >= x.ps - interval '4 hours' and a.check_in < x.pe
    where a.tenant_id = p_tenant and a.work_date between p_from - 1 and p_to + 1 and (p_employee is null or a.employee_id = p_employee)
    order by a.id, x.d is null, abs(extract(epoch from a.check_in - x.ps))
  ), att as (
    select emp, d, min(check_in) as fi, max(check_out) as lo, count(*)::int as n, bool_or(check_out is null) as op, max(check_in) filter (where check_out is null) as oi,
      coalesce(sum(hours), 0) as h, sum(break_minutes) as brk, array_agg(id order by check_in) as ids
    from placed group by 1, 2
  ), joined as (
    select x.*, att.fi, att.lo, coalesce(att.n, 0) as n, coalesce(att.op, false) as op, att.oi, coalesce(att.h, 0) as h, att.ids,
      -- Someone who stays in for their break and doesn't scan out for it isn't given extra time for it. Shorter days lose a smaller share.
      case when att.n = 1 and att.brk = 0 and x.pb > 0 then least(x.pb, att.h * x.pb / nullif(x.ph + x.pb, 0)) else 0 end as unscanned
    from timed x left join att on att.emp = x.id and att.d = x.d
    where x.d between p_from and p_to and (x.employment_type <> 'contractor' or att.emp is not null)
  ), judged as (
    select t.*, not t.due or now() >= t.pe as over,
      -- With half a day's leave we don't know which half, so nobody is marked late or early for it
      case when t.due and t.lv is null and t.fi > t.ps + make_interval(mins => r.late_grace) then ceil(extract(epoch from t.fi - t.ps) / 60)::int else 0 end as lm,
      case when t.due and t.lv is null and not t.op and now() >= t.pe and t.lo < t.pe - make_interval(mins => r.early_grace)
        then ceil(extract(epoch from t.pe - t.lo) / 60)::int else 0 end as em,
      -- Staying on for a few minutes isn't counted as extra; it only changes the variance, never the hours for pay
      case when t.due and t.lo > t.pe and t.lo <= t.pe + make_interval(mins => r.late_exit_grace)
        then least(t.h, extract(epoch from t.lo - t.pe) / 3600) else 0 end as spare
    from joined t
  )
  select j.id, j.nm, j.num, j.dep, j.d, j.pl, j.ps, j.pe, round(j.ph, 2), j.fi, j.lo, j.n, j.op, round(j.h, 2), j.lm, j.em,
    case when j.op or not j.over then null else round((j.h - j.spare - j.unscanned - j.ph)::numeric, 2) end,
    case when j.n > 0 then
        case when j.due and j.over and not j.op and j.h < least(r.half_day_hours, j.ph * 0.6) then 'half_day' when j.lm > 0 then 'late' else 'present' end
      when not j.due then j.pl
      when j.over then 'absent'
      else 'due' end, j.oi, j.ids
  from judged j;
end $$;

-- 4. The screen at work (no sign-in: the link's secret key, held by one browser) --------------------------------------
create or replace function public.qr_display(p_key text, p_screen text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare d hr.qr_devices; t hr.qr_tokens; r hr.attendance_rules; v_screen text; v_last jsonb;
begin
  if p_key is null or p_key !~ '^[0-9a-f]{64}$' or p_screen is null or p_screen !~ '^[0-9a-f]{32}$' then return jsonb_build_object('state', 'gone'); end if;
  select * into d from hr.qr_devices where key_hash = encode(extensions.digest(p_key, 'sha256'), 'hex');
  if not found or not exists (select 1 from public.tenants where id = d.tenant_id) then return jsonb_build_object('state', 'gone'); end if;
  v_screen := encode(extensions.digest(p_screen, 'sha256'), 'hex');
  if d.screen_hash is null then
    -- The first browser to open the link becomes the screen
    update hr.qr_devices set screen_hash = v_screen, last_seen_at = now() where id = d.id and screen_hash is null returning * into d;
    if not found then return jsonb_build_object('state', 'taken'); end if;
  elsif d.screen_hash <> v_screen then return jsonb_build_object('state', 'taken');
  end if;
  if not d.is_active then return jsonb_build_object('state', 'off', 'device', d.name); end if;
  r := hr.qr_rules(d.tenant_id);

  perform pg_advisory_xact_lock(hashtextextended('hr.qr_device:' || d.id::text, 0));
  select * into t from hr.qr_tokens where device_id = d.id and used_at is null and shown_until > now() + interval '2 seconds' order by shown_until desc limit 1;
  if not found then
    delete from hr.qr_tokens where device_id = d.id and shown_until < now() - interval '1 hour';
    insert into hr.qr_tokens (token, device_id, shown_until)
      values (encode(extensions.gen_random_bytes(16), 'hex'), d.id, now() + make_interval(secs => d.token_seconds)) returning * into t;
  end if;
  if d.last_seen_at is null or d.last_seen_at < now() - interval '20 seconds' then update hr.qr_devices set last_seen_at = now() where id = d.id; end if;

  select jsonb_build_object('id', s.id, 'name', e.first_name, 'status', s.result, 'at', s.at) into v_last
    from hr.qr_scans s join hr.employees e on e.id = s.employee_id
    where s.device_id = d.id and s.result in ('in', 'out') and s.at > now() - interval '10 seconds' order by s.at desc limit 1;
  return jsonb_build_object('state', 'on', 'device', d.name, 'place', d.place, 'company', (select name from public.tenants where id = d.tenant_id),
    'time_zone', r.time_zone, 'token', t.token, 'seconds', d.token_seconds,
    'left_ms', greatest(0, floor(extract(epoch from t.shown_until - clock_timestamp()) * 1000))::int, 'topic', d.live_topic, 'last', v_last);
end $$;

-- 5. The scan ---------------------------------------------------------------------------------------------------------
-- A refusal comes back as { ok: false } instead of an error, so it is still written to the scan log.
create or replace function hr.qr_scan(p_tenant uuid, p_token text, p_lat numeric default null, p_lng numeric default null,
  p_accuracy numeric default null, p_agent text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare person hr.employees; t hr.qr_tokens; d hr.qr_devices; r hr.attendance_rules := hr.qr_rules(p_tenant);
  v_ip inet := access.request_ip(); v_reason text; v_msg text; v_dist int; v_acc int; v_res jsonb; v_last timestamptz; v_entry uuid; v_late int; v_open timestamptz; v_hours numeric; v_day date := (now() at time zone r.time_zone)::date;
begin
  if not hr.is_member(p_tenant) then raise exception 'Not found'; end if;
  if (select count(*) from hr.qr_scans where user_id = auth.uid() and result = 'refused' and at > now() - interval '5 minutes') >= 20 then
    return jsonb_build_object('ok', false, 'reason', 'slow_down', 'message', 'Too many scans that didn''t work. Wait five minutes, then try again.');
  end if;
  person := hr.my_employee(p_tenant);
  if p_accuracy is not null and p_accuracy >= 0 then v_acc := least(p_accuracy, 1000000)::int; end if;

  if person.id is null then
    v_reason := 'not_linked'; v_msg := 'Your sign-in isn''t linked to an employee. Ask an owner or admin to link it.';
  elsif p_token is null or p_token !~ '^[0-9a-f]{32}$' then
    v_reason := 'not_ours'; v_msg := 'That isn''t an attendance code. Scan the code on the screen at work.';
  else
    -- The screen is locked before the code, the same order as when a screen gets a new link or is deleted
    select q.* into d from hr.qr_devices q where q.id = (select device_id from hr.qr_tokens where token = p_token) for key share;
    select * into t from hr.qr_tokens where token = p_token for update;
    if not found or d.id is null then v_reason := 'expired'; v_msg := 'That code has run out. Scan the one on the screen now.'; end if;
  end if;

  if v_reason is null then
    if d.tenant_id <> p_tenant then
      v_reason := 'other_company'; v_msg := 'That screen belongs to a different company. Switch company in ErpJoy, then scan again.'; d := null;
    elsif t.used_at is not null and t.used_by = auth.uid() and t.used_at > now() - interval '1 minute' then
      return t.result;  -- the same scan sent twice on a bad connection
    elsif t.used_at is not null then v_reason := 'used'; v_msg := 'That code has been used. Scan the new one on the screen.';
    elsif not d.is_active then v_reason := 'off'; v_msg := 'This screen is switched off. Ask your manager.';
    elsif now() > t.shown_until + interval '10 seconds' then v_reason := 'expired'; v_msg := 'That code has run out. Scan the one on the screen now.';
    elsif cardinality(d.allowed_ips) > 0 and (v_ip is null or not exists (select 1 from unnest(d.allowed_ips) a where v_ip <<= a::inet)) then
      v_reason := 'network'; v_msg := 'Connect to the network at work (for example the office Wi-Fi), then scan again.';
    elsif d.geofence then
      if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then
        v_reason := 'no_location'; v_msg := 'This screen checks where you are. Allow location for ErpJoy on your phone, then scan again.';
      elsif v_acc is null or v_acc > 200 then
        v_reason := 'rough_location'; v_msg := 'Your phone isn''t sure where it is yet. Turn on precise location, wait a moment, then scan again.';
      else
        v_dist := hr.qr_metres(d.lat, d.lng, p_lat, p_lng);
        -- Up to 50 m of the phone's own uncertainty counts in the person's favour
        if v_dist > d.radius_m + least(v_acc, 50) then
          v_reason := 'too_far'; v_msg := 'You''re about ' || case when v_dist >= 1000 then round(v_dist / 1000.0, 1) || ' km' else v_dist || ' m' end
            || ' from ' || d.name || '. Scan again when you''re there.';
        end if;
      end if;
    end if;
  end if;

  if v_reason is null then
    perform pg_advisory_xact_lock(hashtextextended('hr.attendance:' || person.id::text, 0));  -- the lock clock_toggle takes
    select max(at) into v_last from hr.qr_scans where employee_id = person.id and result in ('in', 'out');
    select check_in into v_open from hr.attendance where employee_id = person.id and check_out is null;
    if v_last > now() - make_interval(secs => r.min_gap_seconds) then
      v_reason := 'too_soon'; v_msg := 'You scanned a moment ago, and it worked. To scan again, wait '
        || ceil(extract(epoch from v_last + make_interval(secs => r.min_gap_seconds) - now()))::int || ' seconds.';
    elsif v_open < now() - interval '16 hours' then
      -- Otherwise this morning's scan would check them out of yesterday, and every scan after it would be the wrong way round
      v_reason := 'forgot_out'; v_msg := 'You didn''t scan out after ' || to_char(v_open at time zone r.time_zone, 'FMDD Mon HH24:MI')
        || '. Ask your manager to put in the time you left, then scan again.';
    else
      v_res := hr.clock_toggle(person, r.time_zone, 'qr')::jsonb;
      if v_res ->> 'error' is not null then v_reason := 'clock'; v_msg := v_res ->> 'error'; end if;
    end if;
  end if;

  if v_reason is not null then
    insert into hr.qr_scans (tenant_id, device_id, device_name, employee_id, user_id, result, reason, message, distance_m, accuracy_m, ip, agent)
      values (p_tenant, d.id, d.name, person.id, auth.uid(), 'refused', v_reason, v_msg, v_dist, v_acc, v_ip, left(p_agent, 200));
    return jsonb_build_object('ok', false, 'reason', v_reason, 'message', v_msg);
  end if;

  select id into v_entry from hr.attendance where employee_id = person.id and (case when v_res ->> 'status' = 'in' then check_out is null else check_out is not null end)
    order by check_in desc limit 1;
  select q.hours, case when q.sessions = 1 and q.is_open then q.late_min else 0 end into v_hours, v_late
    from hr.qr_days(p_tenant, v_day - 1, v_day + 1, person.id) q where v_entry = any (q.session_ids);
  v_res := v_res || jsonb_build_object('ok', true, 'device', d.name, 'late_min', coalesce(v_late, 0), 'hours_today', coalesce(v_hours, 0));
  update hr.qr_tokens set used_at = now(), used_by = auth.uid(), result = v_res where token = t.token;
  insert into hr.qr_scans (tenant_id, device_id, device_name, employee_id, user_id, attendance_id, result, distance_m, accuracy_m, ip, agent)
    values (p_tenant, d.id, d.name, person.id, auth.uid(), v_entry, v_res ->> 'status', v_dist, v_acc, v_ip, left(p_agent, 200));
  perform hr.qr_nudge(d.live_topic);
  perform hr.qr_nudge((select live_topic from hr.attendance_rules where tenant_id = p_tenant));
  return v_res;
end $$;

-- What the scanner page needs before the first scan
create or replace function hr.qr_me(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare person hr.employees; r hr.attendance_rules := hr.qr_rules(p_tenant); v_today date := (now() at time zone r.time_zone)::date; v_active int; v_geo boolean;
begin
  if not hr.is_member(p_tenant) then raise exception 'Not found'; end if;
  person := hr.my_employee(p_tenant);
  select count(*), coalesce(bool_or(geofence), false) into v_active, v_geo from hr.qr_devices where tenant_id = p_tenant and is_active;
  return jsonb_build_object('linked', person.id is not null, 'name', person.first_name, 'screens', v_active, 'needs_location', v_geo,
    'qr_only', r.qr_only and v_active > 0 and person.id is not null and not hr.decides_for(p_tenant, person.id),
    'since', (select check_in from hr.attendance where employee_id = person.id and check_out is null),
    'hours_today', (select coalesce(sum(hours), 0) from hr.attendance where employee_id = person.id and work_date = v_today));
end $$;

-- 6. Dashboard and reports ----------------------------------------------------------------------------------------------
create or replace function hr.qr_board(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare r hr.attendance_rules := hr.qr_rules(p_tenant); v_mgr boolean := hr.is_manager(p_tenant); v_today date := (now() at time zone r.time_zone)::date; v jsonb;
begin
  if not hr.is_member(p_tenant) then raise exception 'Not found'; end if;
  -- After midnight, people on a night shift stay on the board under the day it started
  with near as materialized (select * from hr.qr_days(p_tenant, v_today - 1, v_today + 1)
  ), d as materialized (
    select distinct on (q.employee_id) q.* from near q
    where q.day = v_today or (q.is_open and q.open_since > now() - interval '16 hours') or (q.day = v_today - 1 and q.plan_end > now())
    order by q.employee_id, (q.is_open and q.open_since > now() - interval '16 hours') desc, (q.day = v_today and q.sessions > 0) desc, (q.day < v_today) desc
  )
  select jsonb_build_object('day', v_today, 'time_zone', r.time_zone, 'can_manage', v_mgr, 'topic', r.live_topic,
    'set_up', exists (select 1 from hr.attendance_rules where tenant_id = p_tenant),
    'counts', (select jsonb_build_object('people', count(*), 'in_now', count(*) filter (where is_open), 'came', count(*) filter (where sessions > 0),
        'late', count(*) filter (where late_min > 0), 'early', count(*) filter (where early_min > 0), 'due', count(*) filter (where status = 'due'),
        'absent', count(*) filter (where status = 'absent'), 'away', count(*) filter (where status in ('leave', 'holiday', 'off'))) from d),
    'rows', (select coalesce(jsonb_agg(to_jsonb(d) - 'session_ids' order by (status in ('leave', 'holiday', 'off')), d.name), '[]') from d),
    'scans', (select coalesce(jsonb_agg(x order by x.id desc), '[]') from (
        select s.id, s.at, s.result, s.message, s.device_name as device, btrim(e.first_name || ' ' || e.last_name) as name
        from hr.qr_scans s left join hr.employees e on e.id = s.employee_id
        where s.tenant_id = p_tenant and s.at > now() - interval '24 hours' and (v_mgr or s.employee_id in (select employee_id from d))
        order by s.id desc limit 12) x),
    'devices', case when v_mgr then (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'name', q.name, 'is_active', q.is_active,
        'online', coalesce(q.last_seen_at > now() - interval '90 seconds', false), 'last_seen_at', q.last_seen_at) order by lower(q.name)), '[]')
        from hr.qr_devices q where q.tenant_id = p_tenant) end) into v;
  return v;
end $$;

create or replace function hr.qr_report(p_tenant uuid, p_from date, p_to date, p_employee uuid default null, p_status text default null,
  p_limit int default 100, p_offset int default 0) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_tz text := (hr.qr_rules(p_tenant)).time_zone; v_to date := least(p_to, (now() at time zone v_tz)::date); v jsonb;
begin
  if not hr.is_member(p_tenant) then raise exception 'Not found'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 92 then raise exception 'Choose up to three months'; end if;
  if p_status is not null and p_status not in ('present', 'late', 'half_day', 'absent', 'leave', 'holiday', 'off', 'due', 'early', 'open') then raise exception 'Choose a status from the list'; end if;
  with d as materialized (
    select * from hr.qr_days(p_tenant, p_from, v_to, p_employee) q
    where p_status is null or q.status = p_status or (p_status = 'early' and q.early_min > 0) or (p_status = 'open' and q.is_open) or (p_status = 'late' and q.late_min > 0)
  )
  select jsonb_build_object('total', count(*), 'time_zone', v_tz, 'can_manage', hr.is_manager(p_tenant),
    'totals', jsonb_build_object('hours', coalesce(sum(hours), 0), 'planned', coalesce(sum(plan_hours) filter (where variance is not null), 0), 'variance', coalesce(sum(variance), 0),
      'present', count(*) filter (where status = 'present'), 'late', count(*) filter (where late_min > 0), 'half_day', count(*) filter (where status = 'half_day'),
      'absent', count(*) filter (where status = 'absent'), 'early', count(*) filter (where early_min > 0)),
    'rows', (select coalesce(jsonb_agg(to_jsonb(x) - 'session_ids' order by x.day desc, x.name, x.employee_id), '[]') from (
      select * from d order by day desc, name, employee_id limit least(greatest(coalesce(p_limit, 100), 1), 10000) offset greatest(coalesce(p_offset, 0), 0)) x)) into v from d;
  return v;
end $$;

-- One person's day: each session, and the scans behind it
create or replace function hr.qr_day(p_tenant uuid, p_employee uuid, p_day date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_tz text := (hr.qr_rules(p_tenant)).time_zone; v_decides boolean; v_ids uuid[];
begin
  if not hr.can_see_employee(p_tenant, p_employee) then raise exception 'Not found'; end if;
  v_decides := hr.decides_for(p_tenant, p_employee);
  select q.session_ids into v_ids from hr.qr_days(p_tenant, p_day, p_day, p_employee) q;
  if not found then v_ids := array(select id from hr.attendance where tenant_id = p_tenant and employee_id = p_employee and work_date = p_day); end if;
  return jsonb_build_object('can_edit', v_decides or ((hr.my_employee(p_tenant)).id = p_employee and not coalesce((hr.qr_rules(p_tenant)).qr_only
        and exists (select 1 from hr.qr_devices where tenant_id = p_tenant and is_active), false)),
    'sessions', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'employee_id', a.employee_id, 'work_date', a.work_date, 'check_in', a.check_in, 'check_out', a.check_out, 'break_minutes', a.break_minutes,
        'hours', a.hours, 'source', a.source, 'note', a.note, 'approved_at', a.approved_at) order by a.check_in), '[]')
      from hr.attendance a where a.tenant_id = p_tenant and a.employee_id = p_employee and a.id = any (v_ids)),
    'scans', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'at', s.at, 'result', s.result, 'message', s.message, 'device', s.device_name, 'distance_m', s.distance_m) order by s.id), '[]')
      from hr.qr_scans s where s.tenant_id = p_tenant and s.employee_id = p_employee
        and (s.attendance_id = any (v_ids) or (s.attendance_id is null and (s.at at time zone v_tz)::date = p_day))));
end $$;

-- Who the report can be narrowed to: everyone the caller may see who worked here in those dates, so also people who have left
create or replace function hr.qr_people(p_tenant uuid, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_all boolean := hr.is_manager(p_tenant);
begin
  if not hr.is_member(p_tenant) then raise exception 'Not found'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'name', btrim(e.first_name || ' ' || e.last_name)) order by lower(e.first_name), lower(e.last_name), e.id), '[]')
    from hr.employees e left join hr.employees m on m.id = e.manager_id
    where e.tenant_id = p_tenant and e.start_date <= p_to and (e.end_date is null or e.end_date >= p_from) and (v_all or e.user_id = auth.uid() or m.user_id = auth.uid()));
end $$;

-- 7. Owners and admins: screens, rules and the scan log ------------------------------------------------------------------
create or replace function hr.qr_require_admin(p_tenant uuid) returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if not hr.is_member(p_tenant) then raise exception 'Not found'; end if;
  perform accounting.require_manager(p_tenant);
end $$;

create or replace function hr.qr_device_list(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform hr.qr_require_admin(p_tenant);
  return jsonb_build_object('my_ip', host(access.request_ip()), 'devices', (select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name, 'place', d.place, 'is_active', d.is_active,
      'geofence', d.geofence, 'lat', d.lat, 'lng', d.lng, 'radius_m', d.radius_m, 'allowed_ips', to_jsonb(d.allowed_ips::text[]), 'token_seconds', d.token_seconds,
      'has_link', d.key_hash is not null, 'paired', d.screen_hash is not null, 'last_seen_at', d.last_seen_at,
      'online', d.is_active and coalesce(d.last_seen_at > now() - interval '90 seconds', false),
      'scans_7d', (select count(*) from hr.qr_scans s where s.device_id = d.id and s.result <> 'refused' and s.at > now() - interval '7 days')) order by lower(d.name)), '[]')
    from hr.qr_devices d where d.tenant_id = p_tenant));
end $$;

create or replace function hr.qr_device_save(p_tenant uuid, p_id uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_name text := btrim(coalesce(p_data ->> 'name', '')); v_place text := nullif(btrim(coalesce(p_data ->> 'place', '')), '');
  v_geo boolean; v_lat numeric; v_lng numeric; v_radius int; v_secs int; v_active boolean; v_ips cidr[] := '{}'; v_net cidr; x text; v_id uuid;
begin
  perform hr.qr_require_admin(p_tenant);
  begin
    v_geo := coalesce((p_data ->> 'geofence')::boolean, false); v_active := coalesce((p_data ->> 'is_active')::boolean, true);
    v_lat := nullif(p_data ->> 'lat', '')::numeric; v_lng := nullif(p_data ->> 'lng', '')::numeric;
    v_radius := coalesce(nullif(p_data ->> 'radius_m', '')::int, 100); v_secs := coalesce(nullif(p_data ->> 'token_seconds', '')::int, 20);
  exception when others then raise exception 'Check the numbers and try again'; end;
  if length(v_name) not between 1 and 80 then raise exception 'Give the screen a name of up to 80 characters'; end if;
  if length(v_place) > 160 then raise exception 'Keep the place under 160 characters'; end if;
  if (v_lat is null) <> (v_lng is null) or v_lat not between -90 and 90 or v_lng not between -180 and 180 then raise exception 'Enter a latitude from -90 to 90 and a longitude from -180 to 180'; end if;
  if v_geo and v_lat is null then raise exception 'Set where the screen is before you turn on the location check'; end if;
  if v_radius not between 20 and 5000 then raise exception 'The distance can be 20 to 5000 metres'; end if;
  if v_secs not between 10 and 120 then raise exception 'A code can last 10 to 120 seconds'; end if;
  if jsonb_typeof(coalesce(p_data -> 'allowed_ips', '[]')) <> 'array' or jsonb_array_length(coalesce(p_data -> 'allowed_ips', '[]')) > 20 then raise exception 'List up to 20 networks'; end if;
  for x in select btrim(e) from jsonb_array_elements_text(coalesce(p_data -> 'allowed_ips', '[]')) e loop
    if x = '' then continue; end if;
    begin v_net := network(x::inet); exception when others then raise exception '% isn''t a network address. Use one like 203.0.113.7 or 203.0.113.0/24.', left(x, 60); end;
    if masklen(v_net) < (case family(v_net) when 4 then 8 else 16 end) then raise exception '% covers too much of the internet', left(x, 60); end if;
    if not v_net = any (v_ips) then v_ips := v_ips || v_net; end if;
  end loop;
  if exists (select 1 from hr.qr_devices where tenant_id = p_tenant and lower(btrim(name)) = lower(v_name) and id is distinct from p_id) then raise exception 'Another screen already has that name'; end if;
  if p_id is null then
    if (select count(*) from hr.qr_devices where tenant_id = p_tenant) >= 100 then raise exception 'You can have up to 100 screens'; end if;
    insert into hr.qr_devices (tenant_id, name, place, is_active, geofence, lat, lng, radius_m, allowed_ips, token_seconds, created_by)
      values (p_tenant, v_name, v_place, v_active, v_geo, v_lat, v_lng, v_radius, v_ips, v_secs, auth.uid()) returning id into v_id;
  else
    update hr.qr_devices set name = v_name, place = v_place, is_active = v_active, geofence = v_geo, lat = v_lat, lng = v_lng, radius_m = v_radius,
      allowed_ips = v_ips, token_seconds = v_secs, updated_at = now() where id = p_id and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'Screen not found'; end if;
    perform hr.qr_nudge((select live_topic from hr.qr_devices where id = v_id));
  end if;
  return v_id;
end $$;

-- Makes a new secret link. The old link, the screen using it and any code it is showing stop working at once.
create or replace function hr.qr_device_link(p_tenant uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_key text := encode(extensions.gen_random_bytes(32), 'hex'); v_topic uuid;
begin
  perform hr.qr_require_admin(p_tenant);
  select live_topic into v_topic from hr.qr_devices where id = p_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Screen not found'; end if;
  update hr.qr_devices set key_hash = encode(extensions.digest(v_key, 'sha256'), 'hex'), screen_hash = null, last_seen_at = null, live_topic = gen_random_uuid(), updated_at = now() where id = p_id;
  delete from hr.qr_tokens where device_id = p_id;
  perform hr.qr_nudge(v_topic);
  return jsonb_build_object('key', v_key);
end $$;

create or replace function hr.qr_device_delete(p_tenant uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform hr.qr_require_admin(p_tenant);
  delete from hr.qr_devices where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Screen not found'; end if;
end $$;

create or replace function hr.qr_rules_get(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not hr.is_member(p_tenant) then raise exception 'Not found'; end if;
  return to_jsonb(hr.qr_rules(p_tenant)) - 'live_topic' - 'updated_by' - 'tenant_id'
    || jsonb_build_object('can_manage', hr.is_manager(p_tenant), 'screens', (select count(*) from hr.qr_devices where tenant_id = p_tenant and is_active));
end $$;

create or replace function hr.qr_rules_save(p_tenant uuid, p_data jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r hr.attendance_rules;
begin
  perform hr.qr_require_admin(p_tenant);
  r := hr.qr_rules(p_tenant);
  begin
    r := jsonb_populate_record(r, p_data - 'tenant_id' - 'live_topic' - 'updated_by' - 'updated_at');
    r.work_days := array(select distinct u from unnest(r.work_days) u order by 1);
  exception when others then raise exception 'Check the times and numbers, then try again'; end;
  if r.time_zone is null or hr.valid_tz(r.time_zone) <> r.time_zone then raise exception 'Choose a time zone from the list'; end if;
  if r.start_time is null or r.end_time is null or r.start_time = r.end_time then raise exception 'The day must start and end at different times'; end if;
  if cardinality(r.work_days) = 0 or not r.work_days <@ '{1,2,3,4,5,6,7}'::int[] then raise exception 'Choose at least one working day'; end if;
  if r.break_minutes * interval '1 minute' >= (r.end_time - r.start_time) + (case when r.end_time < r.start_time then interval '1 day' else interval '0' end) then raise exception 'The break must be shorter than the day'; end if;
  if r.qr_only and not exists (select 1 from hr.qr_devices where tenant_id = p_tenant and is_active) then raise exception 'Add a screen first. Without one, nobody could check in.'; end if;
  begin
    insert into hr.attendance_rules as a (tenant_id, time_zone, start_time, end_time, break_minutes, work_days, late_grace, early_grace, late_exit_grace, half_day_hours, min_gap_seconds, qr_only, log_days, updated_by)
      values (p_tenant, r.time_zone, r.start_time, r.end_time, r.break_minutes, r.work_days, r.late_grace, r.early_grace, r.late_exit_grace, r.half_day_hours, r.min_gap_seconds, r.qr_only, r.log_days, auth.uid())
      on conflict (tenant_id) do update set time_zone = excluded.time_zone, start_time = excluded.start_time, end_time = excluded.end_time, break_minutes = excluded.break_minutes, work_days = excluded.work_days,
        late_grace = excluded.late_grace, early_grace = excluded.early_grace, late_exit_grace = excluded.late_exit_grace, half_day_hours = excluded.half_day_hours, min_gap_seconds = excluded.min_gap_seconds,
        qr_only = excluded.qr_only, log_days = excluded.log_days, updated_by = excluded.updated_by, updated_at = now();
  exception when check_violation or not_null_violation or numeric_value_out_of_range then raise exception 'One of the numbers is too big or too small'; end;
  return hr.qr_rules_get(p_tenant);
end $$;

create or replace function hr.qr_scan_log(p_tenant uuid, p_from date, p_to date, p_device uuid default null, p_result text default null, p_before bigint default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_tz text := (hr.qr_rules(p_tenant)).time_zone;
begin
  perform hr.qr_require_admin(p_tenant);
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose the dates'; end if;
  return (select coalesce(jsonb_agg(to_jsonb(x) order by x.id desc), '[]') from (
    select s.id, s.at, s.result, s.reason, s.message, s.device_name as device, btrim(e.first_name || ' ' || e.last_name) as name, s.distance_m, s.accuracy_m, host(s.ip) as ip, s.agent
    from hr.qr_scans s left join hr.employees e on e.id = s.employee_id
    where s.tenant_id = p_tenant and s.at >= p_from::timestamp at time zone v_tz and s.at < (p_to + 1)::timestamp at time zone v_tz
      and (p_device is null or s.device_id = p_device) and (p_result is null or s.result = p_result) and (p_before is null or s.id < p_before)
    order by s.id desc limit 100) x);
end $$;

create or replace function hr.qr_purge() returns void
language sql security definer set search_path = '' as $$
  delete from hr.qr_tokens where shown_until < now() - interval '1 day';
  delete from hr.qr_scans s using (select t.id, coalesce(r.log_days, 180) as keep from public.tenants t left join hr.attendance_rules r on r.tenant_id = t.id) k
    where s.tenant_id = k.id and s.at < now() - make_interval(days => k.keep) $$;

-- 8. Who may call what ---------------------------------------------------------------------------------------------------
do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p where p.pronamespace = 'hr'::regnamespace and p.proname ~ '^qr_' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname in ('qr_scan', 'qr_me', 'qr_board', 'qr_report', 'qr_people', 'qr_day', 'qr_device_list', 'qr_device_save', 'qr_device_link', 'qr_device_delete', 'qr_rules_get', 'qr_rules_save', 'qr_scan_log') then
      execute format('grant execute on function %s to authenticated', f.sig);
    end if;
  end loop;
end $$;
revoke all on function public.qr_display(text, text) from public;
grant execute on function public.qr_display(text, text) to anon, authenticated;

select cron.schedule('qr-attendance-purge', '33 4 * * *', 'select hr.qr_purge()');
notify pgrst, 'reload schema';
