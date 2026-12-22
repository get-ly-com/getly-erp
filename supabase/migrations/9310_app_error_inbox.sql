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
alter table platform.app_errors enable row level security;
alter table platform.app_error_hits enable row level security;
revoke all on platform.app_errors, platform.app_error_hits from public, anon, authenticated;

-- Takes out what could identify someone. The app does this before sending; this is the second lock.
create function platform.error_clean(p text, p_max int) returns text language sql immutable set search_path to '' as $$
  select left(btrim(regexp_replace(regexp_replace(regexp_replace(regexp_replace(regexp_replace(regexp_replace(left(coalesce(p, ''), 2000),
    '[[:cntrl:]]+', ' ', 'g'),
    '[^\s@"''<>]+@[^\s@"''<>]+', '<email>', 'g'),
    'https?://\S+', '<link>', 'g'),
    '"[^"]*"|“[^”]*”|''[^'']{12,}''', '<text>', 'g'),
    '[A-Za-z0-9_-]{24,}(\.[A-Za-z0-9_-]+)*', '<id>', 'g'),
    '\d{3,}', '<n>', 'g')), p_max) $$;

-- Counts one use against a limit; true while under it
create function platform.error_room(p_bucket text, p_max int) returns boolean language plpgsql security definer set search_path to '' as $$
declare v int;
begin
  insert into public.srv_rate_buckets as b (bucket, window_start, hits) values ('app_error:' || p_bucket, now(), 1)
    on conflict (bucket) do update set window_start = case when b.window_start < now() - interval '1 hour' then now() else b.window_start end,
      hits = case when b.window_start < now() - interval '1 hour' then 1 else b.hits + 1 end returning hits into v;
  return v <= p_max;
end $$;

create function public.app_error_report(p_tenant uuid, p jsonb) returns void language plpgsql security definer set search_path to '' as $$
declare
  v_user uuid := auth.uid(); v_tenant uuid; v_kind text := p->>'kind'; v_message text; v_page text; v_place text; v_release text; v_print text;
  e platform.app_errors; v_new_release boolean; v_companies int;
begin
  if jsonb_typeof(p) is distinct from 'object' or length(p::text) > 4000 or v_kind is null or v_kind not in ('screen', 'script', 'server', 'call') then return; end if;
  if not platform.error_room(coalesce('u:' || v_user, 'signed-out'), case when v_user is null then 300 else 40 end) then return; end if;
  if v_user is not null and exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = v_user) and access.signin_ok(p_tenant) then v_tenant := p_tenant; end if;
  v_message := coalesce(nullif(platform.error_clean(p->>'message', 300), ''), 'No message');
  v_page := left(regexp_replace(split_part(coalesce(p->>'page', ''), '?', 1), '[^A-Za-z0-9/_.\[\]-]', '', 'g'), 160);
  v_place := platform.error_clean(p->>'place', 300);
  v_release := left(regexp_replace(coalesce(p->>'release', ''), '[^A-Za-z0-9_.-]', '', 'g'), 40);
  v_print := md5(concat_ws('|', v_kind, v_page, lower(v_message)));

  select * into e from platform.app_errors where fingerprint = v_print for update;
  if not found then
    if not platform.error_room(case when v_user is null then 'new-signed-out' else 'new' end, case when v_user is null then 20 else 100 end) then return; end if;
    insert into platform.app_errors (fingerprint, kind, message, page, place) values (v_print, v_kind, v_message, v_page, v_place)
      on conflict (fingerprint) do update set last_seen = now() returning * into e;
  end if;
  v_new_release := not exists (select 1 from platform.app_error_hits h where h.error_id = e.id and h.release = v_release);
  -- Marked fixed, but seen again in a release that did not exist when it was fixed
  if e.status = 'fixed' and v_new_release and v_release <> '' then
    update platform.app_errors set status = 'open', came_back = true, alerted_at = null where id = e.id returning * into e;
  end if;
  update platform.app_errors set last_seen = now(), place = coalesce(nullif(v_place, ''), place) where id = e.id;
  insert into platform.app_error_hits as h (error_id, hour, release, tenant_id, person) values (e.id, date_trunc('hour', now()), v_release, v_tenant, v_user)
    on conflict (error_id, hour, release, tenant_id, person) do update set n = h.n + 1;

  if e.status = 'open' and e.alerted_at is null and v_tenant is not null then
    select count(distinct tenant_id) into v_companies from platform.app_error_hits where error_id = e.id and hour > now() - interval '2 hours';
    if v_companies >= 3 then
      update platform.app_errors set alerted_at = now() where id = e.id;
      perform platform.tell_admins('An error is reaching several companies', v_companies || ' companies saw it in the last two hours' || coalesce(' on ' || nullif(v_page, ''), '') || ': ' || v_message,
        '/dashboard/platform/problems?tab=errors', 'app-error:' || e.id || ':' || extract(epoch from now())::bigint, false);
    end if;
  end if;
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
  delete from public.srv_rate_buckets where bucket like 'app_error:%' and window_start < now() - interval '1 day';
end $$;

revoke all on function platform.error_clean(text, int), platform.error_room(text, int), platform.app_error_tidy() from public, anon, authenticated;
revoke all on function public.app_error_report(uuid, jsonb), public.platform_app_errors(text, int), public.platform_app_error_set(uuid, text, text) from public, anon, authenticated;
grant execute on function public.app_error_report(uuid, jsonb) to anon, authenticated;
grant execute on function public.platform_app_errors(text, int), public.platform_app_error_set(uuid, text, text) to authenticated;
select cron.schedule('platform-app-error-tidy', '35 4 * * *', 'select platform.app_error_tidy()');
