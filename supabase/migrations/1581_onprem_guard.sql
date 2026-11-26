-- 1581: on-premises guard. Customer boxes check in, report tamper events, and get short-lived licences.
-- Only the Get-ly server writes (it passes the server key, checked by einvoice.require_server); platform admins read and revoke. Customer business data never comes here.
create schema if not exists guard;
revoke all on schema guard from public, anon, authenticated;

create table if not exists guard.installs (
  id text primary key,
  customer text not null,
  watermark text not null,
  install_pub text not null,
  release_hash text not null,
  fingerprint text,
  status text not null default 'active' check (status in ('active', 'revoked', 'shredded')),
  checkin_minutes int not null default 60,
  grace_hours int not null default 72,
  first_seen timestamptz not null default now(),
  last_seen timestamptz not null default now(),
  last_ip text,
  silent_alerted boolean not null default false
);

create table if not exists guard.events (
  id bigserial primary key,
  install_id text not null references guard.installs(id) on delete cascade,
  layer int not null,
  kind text not null,
  severity text not null check (severity in ('info', 'warn', 'high', 'critical')),
  detail jsonb not null default '{}'::jsonb,
  ip text,
  at timestamptz not null default now()
);
create index if not exists guard_events_install_at on guard.events (install_id, at desc);
create index if not exists guard_events_at on guard.events (at desc);

create table if not exists guard.nonces (nonce text primary key, at timestamptz not null default now());

alter table guard.installs enable row level security;
alter table guard.events enable row level security;
alter table guard.nonces enable row level security;

-- Email every platform admin, at most once per install and kind every 30 minutes
create or replace function guard.alert(p_install text, p_kind text, p_severity text, p_text text)
returns void language plpgsql security definer set search_path = '' as $$
declare api_key text; sender text; recipients jsonb;
begin
  if exists (select 1 from guard.events e where e.install_id = p_install and e.kind = p_kind
             and e.at > now() - interval '30 minutes' and e.detail ? 'emailed') then return; end if;
  select decrypted_secret into api_key from vault.decrypted_secrets where name = 'resend_api_key' limit 1;
  select decrypted_secret into sender from vault.decrypted_secrets where name = 'reminder_email_from' limit 1;
  select jsonb_agg(u.email) into recipients from sysadmin.admins a join auth.users u on u.id = a.user_id where u.email is not null;
  if api_key is null or sender is null or recipients is null then return; end if;
  perform net.http_post(url := 'https://api.resend.com/emails',
    body := jsonb_build_object('from', 'Get-ly Guard <' || sender || '>', 'to', recipients,
      'subject', '[Get-ly Guard] ' || upper(p_severity) || ': ' || p_kind || ' on ' || p_install, 'text', p_text),
    headers := jsonb_build_object('Authorization', 'Bearer ' || api_key, 'Content-Type', 'application/json'), timeout_milliseconds := 8000);
  update guard.events set detail = detail || '{"emailed":true}'::jsonb
   where id = (select max(id) from guard.events where install_id = p_install and kind = p_kind);
end $$;

create or replace function guard.record(p_install text, p_layer int, p_kind text, p_severity text, p_detail jsonb, p_ip text)
returns void language plpgsql security definer set search_path = '' as $$
declare c text;
begin
  select customer into c from guard.installs where id = p_install;
  if c is null then return; end if;
  insert into guard.events (install_id, layer, kind, severity, detail, ip)
  values (p_install, p_layer, left(p_kind, 80), p_severity, coalesce(p_detail, '{}'::jsonb), p_ip);
  if p_kind = 'shred' then update guard.installs set status = 'shredded' where id = p_install; end if;
  if p_severity in ('high', 'critical') then
    perform guard.alert(p_install, p_kind, p_severity,
      'Customer: ' || c || E'\nInstall: ' || p_install || E'\nLayer: ' || p_layer || E'\nEvent: ' || p_kind ||
      E'\nFrom IP: ' || coalesce(p_ip, 'unknown') || E'\nDetail: ' || coalesce(p_detail::text, '{}') ||
      E'\n\nOpen Platform admin > Guard to see the full trail or revoke this install.');
  end if;
end $$;

create or replace function public.guard_event(p_key text, p_install text, p_layer int, p_kind text, p_severity text, p_detail jsonb, p_ip text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform einvoice.require_server(p_key, null);
  perform guard.record(p_install, p_layer, p_kind, p_severity, p_detail, p_ip);
end $$;

-- Called on every check-in after the server has verified the signed release manifest and the box's signature
create or replace function public.guard_checkin(p_key text, p_install text, p_customer text, p_watermark text, p_pub text,
  p_release text, p_fp text, p_ip text, p_nonce text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r guard.installs;
begin
  perform einvoice.require_server(p_key, null);
  delete from guard.nonces where at < now() - interval '1 hour';
  insert into guard.nonces (nonce) values (p_nonce) on conflict do nothing;
  if not found then return jsonb_build_object('ok', false, 'reason', 'replay'); end if;

  select * into r from guard.installs where id = p_install;
  if r.id is null then
    insert into guard.installs (id, customer, watermark, install_pub, release_hash, fingerprint, last_ip)
    values (p_install, p_customer, p_watermark, p_pub, p_release, p_fp, p_ip) returning * into r;
    insert into guard.events (install_id, layer, kind, severity, detail, ip)
    values (p_install, 6, 'first_checkin', 'info', jsonb_build_object('fingerprint', p_fp), p_ip);
  end if;

  if r.install_pub <> p_pub or r.watermark <> p_watermark then
    perform guard.record(p_install, 7, 'identity_mismatch', 'critical', jsonb_build_object('release', p_release), p_ip);
    return jsonb_build_object('ok', false, 'reason', 'identity');
  end if;
  if r.fingerprint is not null and r.fingerprint <> p_fp then
    perform guard.record(p_install, 9, 'machine_changed', 'critical', jsonb_build_object('expected', r.fingerprint, 'got', p_fp), p_ip);
    return jsonb_build_object('ok', false, 'reason', 'machine');
  end if;

  update guard.installs set last_seen = now(), last_ip = p_ip, release_hash = p_release, silent_alerted = false
   where id = p_install;
  if r.silent_alerted then
    insert into guard.events (install_id, layer, kind, severity, detail, ip) values (p_install, 10, 'back_online', 'info', '{}', p_ip);
  end if;
  return jsonb_build_object('ok', r.status = 'active', 'status', r.status, 'reason', case when r.status = 'active' then null else r.status end,
    'checkin_minutes', r.checkin_minutes, 'grace_hours', r.grace_hours);
end $$;

create or replace function public.guard_install_pub(p_key text, p_install text)
returns text language plpgsql stable security definer set search_path = '' as $$
begin
  perform einvoice.require_server(p_key, null);
  return (select install_pub from guard.installs where id = p_install);
end $$;

-- Silence is an alert: a box that misses two check-ins in a row
create or replace function guard.sweep()
returns void language plpgsql security definer set search_path = '' as $$
declare r record;
begin
  for r in select id, last_seen from guard.installs
    where status = 'active' and not silent_alerted and last_seen < now() - make_interval(mins => checkin_minutes * 2)
  loop
    update guard.installs set silent_alerted = true where id = r.id;
    perform guard.record(r.id, 10, 'silent', 'high', jsonb_build_object('last_seen', r.last_seen), null);
  end loop;
end $$;

-- Platform admin panel
create or replace function public.platform_guard_installs()
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform sysadmin.require_admin();
  return coalesce((select jsonb_agg(to_jsonb(i) - 'install_pub' || jsonb_build_object(
      'alerts_24h', (select count(*) from guard.events e where e.install_id = i.id and e.severity in ('high','critical') and e.at > now() - interval '24 hours')
    ) order by i.last_seen desc) from guard.installs i), '[]'::jsonb);
end $$;

create or replace function public.platform_guard_events(p_install text default null, p_limit int default 200)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform sysadmin.require_admin();
  return coalesce((select jsonb_agg(to_jsonb(e) order by e.at desc) from (
    select * from guard.events where p_install is null or install_id = p_install order by at desc limit least(greatest(p_limit, 1), 1000)) e), '[]'::jsonb);
end $$;

create or replace function public.platform_guard_set_status(p_install text, p_status text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform sysadmin.require_admin();
  if p_status not in ('active', 'revoked') then raise exception 'Status must be active or revoked'; end if;
  update guard.installs set status = p_status where id = p_install;
  if not found then raise exception 'Not found'; end if;
  insert into guard.events (install_id, layer, kind, severity, detail)
  values (p_install, 18, case when p_status = 'revoked' then 'revoked_by_admin' else 'restored_by_admin' end, 'warn', jsonb_build_object('by', auth.uid()));
  perform sysadmin.log('guard_install_' || p_status, null, null, jsonb_build_object('install', p_install));
end $$;

revoke execute on function guard.alert(text, text, text, text), guard.sweep(), guard.record(text, int, text, text, jsonb, text) from public, anon, authenticated;
-- Server-key functions: callable with the anon key, but every call must carry the server key
grant execute on function public.guard_event(text, text, int, text, text, jsonb, text),
  public.guard_checkin(text, text, text, text, text, text, text, text, text), public.guard_install_pub(text, text) to anon, authenticated;
revoke execute on function public.platform_guard_installs(), public.platform_guard_events(text, int), public.platform_guard_set_status(text, text) from public, anon;
grant execute on function public.platform_guard_installs(), public.platform_guard_events(text, int), public.platform_guard_set_status(text, text) to authenticated;

select cron.unschedule('guard-sweep') where exists (select 1 from cron.job where jobname = 'guard-sweep');
select cron.schedule('guard-sweep', '*/15 * * * *', 'select guard.sweep()');
