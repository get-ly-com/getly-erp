-- 9310: one inbox for errors in the app. A screen that crashes, a script that fails, a call to the server or database that
-- breaks: each is sent here without names, emails, numbers or typed text, grouped by cause, with the companies and releases
-- it was seen in. A new cause that reaches three companies within two hours alerts the platform admins.
-- Reports can come from signed-out pages too, so everything here is capped and treated as untrusted text.
-- Undo: supabase/rollback/9310_app_error_inbox_down.sql

create table platform.app_errors (
  id uuid primary key default gen_random_uuid(),
  fingerprint text not null unique,
  kind text not null check (kind in ('screen', 'script', 'server', 'call')),
  message text not null check (length(message) <= 300),
  page text not null default '' check (length(page) <= 160),
  place text not null default '' check (length(place) <= 300),
  status text not null default 'open' check (status in ('open', 'fixed', 'ignored')),
  came_back boolean not null default false,
  note text check (length(note) <= 500),
  decided_at timestamptz, decided_by uuid, alerted_at timestamptz,
  first_seen timestamptz not null default now(), last_seen timestamptz not null default now()
);
create index app_errors_last on platform.app_errors (status, last_seen desc);
create table platform.app_error_hits (
  error_id uuid not null references platform.app_errors(id) on delete cascade,
  hour timestamptz not null, release text not null default '',
  tenant_id uuid references public.tenants(id) on delete cascade,
  person uuid, -- who saw it, only to count people; removed with the hit after 90 days
  n int not null default 1,
  unique nulls not distinct (error_id, hour, release, tenant_id, person)
);
create index app_error_hits_hour on platform.app_error_hits (hour);
create index app_error_hits_tenant on platform.app_error_hits (tenant_id);
-- When each release was first seen, so a page left open on an old one is not mistaken for a new release
create table platform.app_releases (release text primary key, first_seen timestamptz not null default clock_timestamp());
alter table platform.app_releases enable row level security;
alter table platform.app_errors enable row level security;
alter table platform.app_error_hits enable row level security;
revoke all on platform.app_errors, platform.app_error_hits, platform.app_releases from public, anon, authenticated;

-- Takes out what could identify someone. The app does this before sending; this is the second lock.
create function platform.error_clean(p text, p_max int) returns text language plpgsql immutable set search_path to '' as $$
declare v text := left(coalesce(p, ''), 2000); r record;
begin
  -- The browser quotes the answer it could not read, which can hold anything
  if v ~* 'not valid json|in json at' then return 'SyntaxError: an answer was not valid JSON'; end if;
  for r in select * from (values
    (1, '[[:cntrl:]]+', ' '), (2, '"[^"]*("|$)|“[^”]*(”|$)', '<text>'),
    -- From the first opening quote to the last closing one, so O'Neil inside does not end it. "reading 'total'" names a field, not a person.
    (3, '(?<![[:alnum:]])(?<!reading )(?<!setting )''.*''(?![[:alnum:]])', '<text>'),
    (4, '(?<![[:alnum:]])(?<!reading )(?<!setting )''.*$', '<text>'),   -- one that was cut short
    (5, '[^\s@"''<>]+@[^\s@"''<>]+', '<email>'), (6, 'https?://\S+', '<link>'),
    -- A long run of letters and numbers is a key or an id; small letters and underscores only is a function's name
    (7, '(?![a-z_]+(?![A-Za-z0-9_-]))[A-Za-z0-9_-]{24,}(\.[A-Za-z0-9_-]+)*', '<id>'), (8, '\d{3,}', '<n>')) x(n, find, put) order by n
  loop v := regexp_replace(v, r.find, r.put, 'g'); end loop;
  return left(btrim(v), p_max);
end $$;

-- Counts one use against a limit; true while under it
create function platform.error_room(p_bucket text, p_max int) returns boolean language plpgsql security definer set search_path to '' as $$
declare v int;
begin
  insert into public.srv_rate_buckets as b (bucket, window_start, hits) values ('app_error:' || p_bucket, now(), 1)
    on conflict (bucket) do update set window_start = case when b.window_start < now() - interval '1 hour' then now() else b.window_start end,
      hits = case when b.window_start < now() - interval '1 hour' then 1 else b.hits + 1 end returning hits into v;
  return v <= p_max;
end $$;

-- Is there room for this report, and for a new line? Each person, visitor and our own server has a limit of its own, so none can use up another's.
create function platform.error_may(p_user uuid, p_server boolean, p_new boolean) returns boolean language plpgsql security definer set search_path to '' as $$
declare v_kind text := case when p_new then 'new-' else '' end;
begin
  if p_server then return platform.error_room(v_kind || 'server', case when p_new then 50 else 600 end); end if;
  if p_user is not null then
    return platform.error_room(v_kind || 'u:' || p_user, case when p_new then 10 else 40 end) and (not p_new or platform.error_room('new', 300));
  end if;
  return platform.error_room(v_kind || 'v:' || platform.public_caller(), case when p_new then 5 else 20 end)
    and platform.error_room(v_kind || 'signed-out', case when p_new then 40 else 600 end);
end $$;

create function platform.app_error_take(p_user uuid, p_tenant uuid, p_server boolean, p jsonb) returns void language plpgsql security definer set search_path to '' as $$
declare
  v_kind text := p->>'kind'; v_message text; v_page text; v_place text; v_release text; v_print text; e platform.app_errors; v_newer boolean; v_companies int; v_people int;
begin
  if jsonb_typeof(p) is distinct from 'object' or length(p::text) > 4000 or v_kind is null or v_kind not in ('screen', 'script', 'server', 'call') then return; end if;
  if not platform.error_may(p_user, p_server, false) then return; end if;
  v_message := coalesce(nullif(platform.error_clean(p->>'message', 300), ''), 'No message');
  v_page := left(regexp_replace(split_part(coalesce(p->>'page', ''), '?', 1), '[^A-Za-z0-9/_.\[\]-]', '', 'g'), 160);
  v_place := platform.error_clean(p->>'place', 300);
  v_release := left(regexp_replace(coalesce(p->>'release', ''), '[^A-Za-z0-9_.-]', '', 'g'), 40);
  -- A message that names the function or address that failed is one cause, whichever page asked for it
  v_print := md5(concat_ws('|', v_kind, case when v_place <> '' and strpos(v_message, v_place) > 0 then '' else v_page end, lower(v_message)));

  select * into e from platform.app_errors where fingerprint = v_print for update;
  if not found then
    if not platform.error_may(p_user, p_server, true) then return; end if;
    insert into platform.app_errors (fingerprint, kind, message, page, place) values (v_print, v_kind, v_message, v_page, v_place)
      on conflict (fingerprint) do update set last_seen = now() returning * into e;
  end if;
  -- Marked fixed, but seen again in a release newer than every release it was seen in before. A signed-out page can't claim that.
  if (p_user is not null or p_server) and v_release <> '' then
    insert into platform.app_releases (release) values (v_release) on conflict do nothing;
    if e.status = 'fixed' then
      select r.first_seen > coalesce((select max(o.first_seen) from platform.app_releases o where exists (select 1 from platform.app_error_hits h where h.error_id = e.id and h.release = o.release)), '-infinity')
        into v_newer from platform.app_releases r where r.release = v_release;
      if v_newer then update platform.app_errors set status = 'open', came_back = true, alerted_at = null where id = e.id returning * into e; end if;
    end if;
  end if;
  update platform.app_errors set last_seen = now(), place = coalesce(nullif(v_place, ''), place) where id = e.id;
  insert into platform.app_error_hits as h (error_id, hour, release, tenant_id, person) values (e.id, date_trunc('hour', now()), v_release, p_tenant, p_user)
    on conflict (error_id, hour, release, tenant_id, person) do update set n = h.n + 1;

  if e.status = 'open' and e.alerted_at is null and p_tenant is not null then
    -- Three people too, so someone who works in three companies can't set it off alone
    select count(distinct tenant_id), count(distinct person) into v_companies, v_people from platform.app_error_hits where error_id = e.id and hour > now() - interval '2 hours';
    if v_companies >= 3 and v_people >= 3 then
      update platform.app_errors set alerted_at = now() where id = e.id;
      perform platform.tell_admins('An error is reaching several companies', v_companies || ' companies saw it in the last two hours' || coalesce(' on ' || nullif(v_page, ''), '') || ': ' || v_message,
        '/dashboard/platform/problems?tab=errors', 'app-error:' || e.id || ':' || extract(epoch from now())::bigint, false);
    end if;
  end if;
end $$;

-- From the browser, signed in or not
create function public.app_error_report(p_tenant uuid, p jsonb) returns void language plpgsql security definer set search_path to '' as $$
declare v_user uuid := auth.uid(); v_tenant uuid := p_tenant;
begin
  if v_user is null then v_tenant := null;
  else
    -- Someone with one company never picks one, so the app may not know it yet
    if v_tenant is null and (select count(*) from public.tenant_members m where m.user_id = v_user) = 1 then
      select m.tenant_id into v_tenant from public.tenant_members m where m.user_id = v_user;
    end if;
    if not exists (select 1 from public.tenant_members m where m.tenant_id = v_tenant and m.user_id = v_user) or not access.signin_ok(v_tenant) then v_tenant := null; end if;
  end if;
  perform platform.app_error_take(v_user, v_tenant, false, p);
end $$;

-- From ErpJoy's own web server, which proves itself with a server key
create function public.srv_app_error_report(p_key text, p jsonb) returns void language plpgsql security definer set search_path to '' as $$
begin
  if sysadmin.server_key_check(p_key) is null then raise exception 'Not allowed' using errcode = '42501'; end if;
  perform platform.app_error_take(null, null, true, p);
end $$;

create function public.platform_app_errors(p_status text default 'open', p_days int default 7) returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_since timestamptz := now() - make_interval(days => least(greatest(coalesce(p_days, 7), 1), 90));
begin
  perform sysadmin.require_admin();
  if p_status is null or p_status not in ('open', 'fixed', 'ignored') then raise exception 'Unknown list'; end if;
  return jsonb_build_object(
    'counts', (select jsonb_object_agg(s, (select count(*) from platform.app_errors e where e.status = s and e.last_seen >= v_since)) from unnest(array['open', 'fixed', 'ignored']) s),
    'rows', coalesce((select jsonb_agg(to_jsonb(r) order by r.companies desc, r.people desc, r.last_seen desc) from (
      select e.id, e.kind, e.message, e.page, e.place, e.status, e.came_back, e.note, e.decided_at, e.first_seen, e.last_seen,
        coalesce(sum(h.n), 0) as times, count(distinct h.tenant_id) as companies, count(distinct h.person) as people,
        (select x.release from platform.app_error_hits x where x.error_id = e.id and x.release <> '' order by x.hour limit 1) as first_release,
        (select x.release from platform.app_error_hits x where x.error_id = e.id and x.release <> '' order by x.hour desc limit 1) as last_release,
        (select jsonb_agg(c.name order by c.name) from (select distinct t.name from platform.app_error_hits x join public.tenants t on t.id = x.tenant_id where x.error_id = e.id and x.hour >= v_since order by t.name limit 10) c) as company_names
      from platform.app_errors e left join platform.app_error_hits h on h.error_id = e.id and h.hour >= v_since
      where e.status = p_status and e.last_seen >= v_since group by e.id
      order by companies desc, people desc, e.last_seen desc limit 100) r), '[]'));
end $$;

create function public.platform_app_error_set(p_id uuid, p_status text, p_note text default null) returns void language plpgsql security definer set search_path to '' as $$
declare v_admin uuid := sysadmin.require_admin();
begin
  if p_status is null or p_status not in ('open', 'fixed', 'ignored') then raise exception 'Unknown list'; end if;
  update platform.app_errors set status = p_status, note = nullif(left(btrim(coalesce(p_note, '')), 500), ''), decided_at = now(), decided_by = v_admin, came_back = false, alerted_at = null where id = p_id;
  if not found then raise exception 'That error is no longer in the list'; end if;
  perform sysadmin.log('app_error_' || p_status, null, null, jsonb_build_object('error', p_id));
end $$;

create function platform.app_error_tidy() returns void language plpgsql security definer set search_path to '' as $$
begin
  delete from platform.app_error_hits where hour < now() - interval '90 days';
  delete from platform.app_errors where last_seen < now() - interval '90 days';
  delete from platform.app_releases r where r.first_seen < now() - interval '90 days' and not exists (select 1 from platform.app_error_hits h where h.release = r.release);
  delete from public.srv_rate_buckets where bucket like 'app_error:%' and window_start < now() - interval '1 day';
end $$;

revoke all on function platform.error_clean(text, int), platform.error_room(text, int), platform.error_may(uuid, boolean, boolean), platform.app_error_take(uuid, uuid, boolean, jsonb), platform.app_error_tidy() from public, anon, authenticated;
revoke all on function public.app_error_report(uuid, jsonb), public.srv_app_error_report(text, jsonb), public.platform_app_errors(text, int), public.platform_app_error_set(uuid, text, text) from public, anon, authenticated;
grant execute on function public.app_error_report(uuid, jsonb), public.srv_app_error_report(text, jsonb) to anon, authenticated;
update sysadmin.server_keys set scopes = scopes || array['public.srv_app_error_'] where retired_at is null and not 'public.srv_app_error_' = any (scopes);
grant execute on function public.platform_app_errors(text, int), public.platform_app_error_set(uuid, text, text) to authenticated;
select cron.schedule('platform-app-error-tidy', '35 4 * * *', 'select platform.app_error_tidy()');
