-- 9300: an early problem alarm for platform admins. Every few minutes a robot, in a test company of its own, opens the
-- sign-in page, signs in, makes an invoice, removes it, signs out, and asks the signing service about a made-up link the
-- way a browser on the app's address would. A step that fails in two runs in a row alerts the platform admins, and they
-- are told again when it works. Nothing runs until an admin sets the robot up on the Problems page.
-- The robot's password is made here, kept only in the vault, and opens nothing but its own test company.
-- Limit: this runs inside the database, so it cannot report that the database itself is down.
-- Undo: supabase/rollback/9300_admin_robot_down.sql

create table platform.robot_settings (
  id boolean primary key default true check (id),
  is_on boolean not null default false,
  every_minutes int not null default 10 check (every_minutes between 5 and 60),
  email_alerts boolean not null default true,
  run_now boolean not null default false,
  api_url text not null, anon_key text not null,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null, customer_id uuid not null,
  set_up_at timestamptz not null default now()
);
create table platform.robot_runs (
  id bigint generated always as identity primary key,
  started_at timestamptz not null default now(), finished_at timestamptz,
  state text not null default 'running' check (state in ('running', 'ok', 'failed')),
  invoice_id uuid
);
create index robot_runs_started on platform.robot_runs (started_at desc);
create table platform.robot_steps (
  run_id bigint not null references platform.robot_runs(id) on delete cascade,
  step text not null check (step in ('page', 'signing', 'sign_in', 'invoice', 'clean_up', 'sign_out')),
  state text not null default 'waiting' check (state in ('waiting', 'ok', 'failed', 'skipped')),
  request_id bigint, sent_at timestamptz not null default now(), ms int, detail text,
  primary key (run_id, step)
);
create table platform.robot_alerts (
  id bigint generated always as identity primary key,
  step text not null, opened_at timestamptz not null default now(), closed_at timestamptz, detail text
);
create unique index robot_alerts_one_open on platform.robot_alerts (step) where closed_at is null;
alter table platform.robot_settings enable row level security;
alter table platform.robot_runs enable row level security;
alter table platform.robot_steps enable row level security;
alter table platform.robot_alerts enable row level security;
revoke all on platform.robot_settings, platform.robot_runs, platform.robot_steps, platform.robot_alerts from public, anon, authenticated;

-- A bell alert to every platform admin, and an email when asked. Never stops the work that called it. The same as in 9330, which went live first.
create or replace function platform.tell_admins(p_title text, p_body text, p_link text, p_key text, p_email boolean default false) returns void
language plpgsql security definer set search_path to '' as $$
declare a record; v_desk uuid := core.sales_desk();
begin
  for a in select s.user_id, u.email from sysadmin.admins s join auth.users u on u.id = s.user_id loop
    begin
      insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
      select v_desk, a.user_id, left(p_title, 200), left(p_body, 2000), p_link, p_key, 'platform'
      from public.tenant_members m where m.tenant_id = v_desk and m.user_id = a.user_id
      on conflict (tenant_id, user_id, dedupe_key) where dedupe_key is not null do nothing;
      if p_email then perform docs.share_mail(v_desk, a.email, p_title, p_body || E'\n\n' || accounting.app_url() || p_link); end if;
    exception when others then raise warning 'tell_admins: %', sqlerrm;
    end;
  end loop;
end $$;

create function platform.robot_step_name(p_step text) returns text language sql immutable set search_path to '' as $$
  select case p_step when 'page' then 'Opening the sign-in page' when 'signing' then 'Opening a signing link' when 'sign_in' then 'Signing in'
    when 'invoice' then 'Making an invoice' when 'clean_up' then 'Removing the invoice' when 'sign_out' then 'Signing out' end $$;

-- What a step's answer means. Pure, so the rules can be tested on their own.
create function platform.robot_judge(p_step text, p_status int, p_content text, p_headers jsonb, p_app text) returns text
language plpgsql immutable set search_path to '' as $$
declare j jsonb; v_allow text;
begin
  if p_status is null then return 'No answer'; end if;
  begin j := p_content::jsonb; exception when others then j := null; end;
  if jsonb_typeof(j) is distinct from 'object' then j := '{}'; end if;
  case p_step
    when 'page' then
      if p_status = 200 and p_content ilike '%erpjoy%' then return null; end if;
    when 'signing' then
      select value into v_allow from jsonb_each_text(coalesce(p_headers, '{}')) where lower(key) = 'access-control-allow-origin' limit 1;
      if p_status = 404 and j ? 'error' then
        if v_allow in ('*', p_app) then return null; end if;
        return 'The signing service refuses pages on ' || p_app || ', so customers cannot sign';
      end if;
    when 'sign_in' then
      if p_status = 200 and length(j->>'access_token') > 20 then return null; end if;
    when 'invoice' then
      if p_status = 201 and (j->>'id') ~ '^[0-9a-f-]{36}$' then return null; end if;
    when 'clean_up' then
      if p_status = 200 then return null; end if;
    when 'sign_out' then
      if p_status in (200, 204) then return null; end if;
  end case;
  return left('Answered ' || p_status || coalesce(': ' || nullif(coalesce(j->>'error', j->>'msg', j->>'message'), ''), ''), 300);
end $$;

create function platform.robot_send(p_run bigint, p_step text) returns void language plpgsql security definer set search_path to '' as $$
declare s platform.robot_settings; v_app text := accounting.app_url(); v_token text; v_req bigint; v_invoice uuid; h jsonb := '{"User-Agent": "ErpJoy robot"}';
begin
  select * into s from platform.robot_settings;
  if p_step in ('invoice', 'clean_up', 'sign_out') then
    begin
      select r.content::jsonb->>'access_token' into v_token from platform.robot_steps t join net._http_response r on r.id = t.request_id where t.run_id = p_run and t.step = 'sign_in';
    exception when others then v_token := null;
    end;
    h := h || jsonb_build_object('Authorization', 'Bearer ' || coalesce(v_token, 'none'));
  end if;
  case p_step
    when 'page' then v_req := net.http_get(url := v_app || '/login', params := '{}', headers := h, timeout_milliseconds := 20000);
    when 'signing' then
      v_req := net.http_post(url := s.api_url || '/functions/v1/esign', body := jsonb_build_object('action', 'open', 'token', repeat('0', 64)), params := '{}',
        headers := h || jsonb_build_object('Origin', v_app, 'Content-Type', 'application/json', 'apikey', s.anon_key, 'Authorization', 'Bearer ' || s.anon_key), timeout_milliseconds := 20000);
    when 'sign_in' then
      v_req := net.http_post(url := s.api_url || '/auth/v1/token', params := '{"grant_type": "password"}',
        body := jsonb_build_object('email', (select email from auth.users where id = s.user_id), 'password', (select decrypted_secret from vault.decrypted_secrets where name = 'platform_robot_password')),
        headers := h || jsonb_build_object('apikey', s.anon_key, 'Content-Type', 'application/json'), timeout_milliseconds := 20000);
    when 'invoice' then
      v_req := net.http_post(url := v_app || '/api/invoices', params := '{}', headers := h || jsonb_build_object('X-Company', s.tenant_id, 'Content-Type', 'application/json'), timeout_milliseconds := 20000,
        body := jsonb_build_object('customer_id', s.customer_id, 'description', 'Robot check, removed straight away', 'line_items', jsonb_build_array(jsonb_build_object('description', 'Robot check', 'quantity', 1, 'unit_price', 1))));
    when 'clean_up' then
      select invoice_id into v_invoice from platform.robot_runs where id = p_run;
      v_req := net.http_delete(url := v_app || '/api/invoices/' || v_invoice, params := '{}', headers := h || jsonb_build_object('X-Company', s.tenant_id), timeout_milliseconds := 20000);
    when 'sign_out' then
      v_req := net.http_post(url := s.api_url || '/auth/v1/logout', params := '{"scope": "local"}', body := '{}', headers := h || jsonb_build_object('apikey', s.anon_key, 'Content-Type', 'application/json'), timeout_milliseconds := 20000);
  end case;
  insert into platform.robot_steps (run_id, step, request_id, sent_at) values (p_run, p_step, v_req, clock_timestamp());
end $$;

-- Two runs in a row must fail before anyone is told, so one slow answer does not wake people up
create function platform.robot_finish(p_run bigint) returns void language plpgsql security definer set search_path to '' as $$
declare t record; v_prev bigint; v_opened timestamptz; v_email boolean;
begin
  update platform.robot_runs set finished_at = now(),
    state = case when exists (select 1 from platform.robot_steps where run_id = p_run and state = 'failed') then 'failed' else 'ok' end where id = p_run;
  -- The answer to the sign-in holds a key to the robot's account; it is not needed any more
  update net._http_response set content = null where id = (select request_id from platform.robot_steps where run_id = p_run and step = 'sign_in');
  select id into v_prev from platform.robot_runs where id < p_run and state <> 'running' order by id desc limit 1;
  select email_alerts into v_email from platform.robot_settings;
  for t in select n.step, n.state, n.detail, (o.state = 'failed') as before from platform.robot_steps n left join platform.robot_steps o on o.run_id = v_prev and o.step = n.step where n.run_id = p_run loop
    if t.state = 'failed' and t.before then
      insert into platform.robot_alerts (step, detail) values (t.step, t.detail) on conflict (step) where closed_at is null do nothing;
      if found then
        perform platform.tell_admins('Not working: ' || lower(platform.robot_step_name(t.step)), 'The robot failed twice in a row. ' || coalesce(t.detail, 'No answer') || '. Customers may see the same problem.',
          '/dashboard/platform/problems', 'robot:' || t.step || ':' || p_run, v_email);
      end if;
    elsif t.state = 'ok' then
      update platform.robot_alerts set closed_at = now() where step = t.step and closed_at is null returning opened_at into v_opened;
      if found then
        perform platform.tell_admins('Working again: ' || lower(platform.robot_step_name(t.step)), 'It was not working for about ' || greatest(1, round(extract(epoch from now() - v_opened) / 60))::int || ' minutes.',
          '/dashboard/platform/problems', 'robot-ok:' || t.step || ':' || p_run, v_email);
      end if;
    end if;
  end loop;
end $$;

create function platform.robot_start() returns void language plpgsql security definer set search_path to '' as $$
declare v_run bigint;
begin
  insert into platform.robot_runs default values returning id into v_run;
  update platform.robot_settings set run_now = false where id;
  perform platform.robot_send(v_run, x) from unnest(array['page', 'signing', 'sign_in']) x;
end $$;

-- Once a minute: read the answers that came, then send the next step
create function platform.robot_tick() returns text language plpgsql security definer set search_path to '' as $$
declare s platform.robot_settings; r platform.robot_runs; t record; v_bad text; v_last platform.robot_runs; v_streak boolean; st jsonb;
begin
  select * into s from platform.robot_settings;
  if not found or not pg_try_advisory_xact_lock(hashtext('platform.robot_tick')) then return 'off'; end if;
  select * into r from platform.robot_runs where state = 'running' order by id desc limit 1;
  if not found then
    if not s.is_on and not s.run_now then return 'off'; end if;
    select * into v_last from platform.robot_runs order by id desc limit 1;
    -- After a first failure, look again at once instead of waiting
    v_streak := v_last.state = 'failed' and coalesce((select state <> 'failed' from platform.robot_runs where id < v_last.id order by id desc limit 1), true);
    if v_last.id is null or s.run_now or v_streak or v_last.started_at <= now() - make_interval(mins => s.every_minutes) then
      perform platform.robot_start(); return 'started';
    end if;
    return 'waiting';
  end if;

  for t in select p.step, p.sent_at, h.id as answer, h.status_code, h.content, h.headers, h.timed_out, h.error_msg, h.created
      from platform.robot_steps p left join net._http_response h on h.id = p.request_id where p.run_id = r.id and p.state = 'waiting' loop
    if t.answer is null and t.sent_at > now() - interval '2 minutes' then continue; end if;
    v_bad := case when t.timed_out then 'No answer within 20 seconds' when t.answer is not null and t.status_code is null then left(coalesce(t.error_msg, 'No answer'), 200)
      else platform.robot_judge(t.step, t.status_code, t.content, t.headers, accounting.app_url()) end;
    update platform.robot_steps set state = case when v_bad is null then 'ok' else 'failed' end, detail = v_bad,
      ms = case when t.created is not null then greatest(0, round(extract(epoch from t.created - t.sent_at) * 1000))::int end where run_id = r.id and step = t.step;
    if t.step = 'invoice' and v_bad is null then update platform.robot_runs set invoice_id = (t.content::jsonb->>'id')::uuid where id = r.id; end if;
  end loop;

  select jsonb_object_agg(step, state) into st from platform.robot_steps where run_id = r.id;
  if st->>'sign_in' = 'failed' and not st ? 'invoice' then
    insert into platform.robot_steps (run_id, step, state) select r.id, x, 'skipped' from unnest(array['invoice', 'clean_up', 'sign_out']) x;
  elsif st->>'sign_in' = 'ok' and not st ? 'invoice' then perform platform.robot_send(r.id, 'invoice');
  elsif st->>'invoice' = 'ok' and not st ? 'clean_up' then perform platform.robot_send(r.id, 'clean_up');
  elsif st->>'invoice' = 'failed' and not st ? 'clean_up' then
    insert into platform.robot_steps (run_id, step, state) values (r.id, 'clean_up', 'skipped'); perform platform.robot_send(r.id, 'sign_out');
  elsif st->>'clean_up' in ('ok', 'failed') and not st ? 'sign_out' then perform platform.robot_send(r.id, 'sign_out');
  end if;
  if not exists (select 1 from platform.robot_steps where run_id = r.id and state = 'waiting') and (select count(*) from platform.robot_steps where run_id = r.id) = 6 then
    perform platform.robot_finish(r.id); return 'finished';
  end if;
  return 'running';
end $$;

-- Daily tidy: old runs, and any invoice a broken run left behind in the robot's own company
create function platform.robot_tidy() returns void language plpgsql security definer set search_path to '' as $$
begin
  delete from platform.robot_runs where started_at < now() - interval '30 days';
  delete from platform.robot_alerts where closed_at < now() - interval '1 year';
  delete from accounting.invoices i using platform.robot_settings s where i.tenant_id = s.tenant_id and i.status = 'draft' and i.created_at < (now() at time zone 'utc') - interval '1 hour';
  delete from core.recycle_bin b using platform.robot_settings s where b.tenant_id = s.tenant_id;
end $$;

create function platform.robot_password() returns text language plpgsql security definer set search_path to '' as $$
declare v_pw text := encode(extensions.gen_random_bytes(24), 'hex'); v_id uuid;
begin
  select id into v_id from vault.secrets where name = 'platform_robot_password';
  if v_id is null then perform vault.create_secret(v_pw, 'platform_robot_password', 'Sign-in of the ErpJoy robot (9300)');
  else perform vault.update_secret(v_id, v_pw); end if;
  return v_pw;
end $$;

create function platform.robot_make(p_admin uuid, p_api_url text, p_anon_key text) returns void language plpgsql security definer set search_path to '' as $$
declare v_user uuid := gen_random_uuid(); v_tenant uuid; v_customer uuid; v_mail text;
begin
  v_mail := 'robot-' || left(v_user::text, 8) || '@robot.erpjoy.invalid';
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
      confirmation_token, recovery_token, email_change_token_new, email_change, email_change_token_current, reauthentication_token)
    values ('00000000-0000-0000-0000-000000000000', v_user, 'authenticated', 'authenticated', v_mail, extensions.crypt(platform.robot_password(), extensions.gen_salt('bf')), now(),
      '{"provider": "email", "providers": ["email"], "robot": true}', '{}', now(), now(), '', '', '', '', '', '');
  insert into auth.identities (provider_id, user_id, identity_data, provider, created_at, updated_at)
    values (v_user::text, v_user, jsonb_build_object('sub', v_user, 'email', v_mail, 'email_verified', true), 'email', now(), now());
  insert into public.tenants (name) values ('ErpJoy robot') returning id into v_tenant;
  insert into platform.company_env (tenant_id, environment, reason, set_by, set_at) values (v_tenant, 'test', 'The robot that checks ErpJoy works', p_admin, now())
    on conflict (tenant_id) do update set environment = 'test', reason = excluded.reason, set_by = excluded.set_by, set_at = now();
  insert into sysadmin.tenant_plans (tenant_id, plan, reason, set_by, set_at) values (v_tenant, 'paid', 'ErpJoy robot, never billed', p_admin, now())
    on conflict (tenant_id) do update set plan = 'paid', reason = excluded.reason;
  -- Accountant: enough to make an invoice, and not a role that can manage the company
  insert into public.tenant_members (tenant_id, user_id, role) values (v_tenant, v_user, 'accountant');
  insert into accounting.customers (tenant_id, name) values (v_tenant, 'Robot customer') returning id into v_customer;
  insert into platform.robot_settings (is_on, run_now, api_url, anon_key, tenant_id, user_id, customer_id) values (true, true, p_api_url, p_anon_key, v_tenant, v_user, v_customer);
end $$;

create function public.platform_robot() returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s platform.robot_settings;
begin
  perform sysadmin.require_admin();
  select * into s from platform.robot_settings;
  if not found then return jsonb_build_object('set_up', false); end if;
  return jsonb_build_object('set_up', true, 'is_on', s.is_on, 'every_minutes', s.every_minutes, 'email_alerts', s.email_alerts,
    'running', s.run_now or exists (select 1 from platform.robot_runs where state = 'running'),
    'steps', (select jsonb_agg(jsonb_build_object('step', x.k, 'name', platform.robot_step_name(x.k),
        'last', (select jsonb_build_object('state', t.state, 'ms', t.ms, 'detail', t.detail, 'at', t.sent_at) from platform.robot_steps t where t.step = x.k and t.state <> 'waiting' order by t.run_id desc limit 1),
        'day', (select jsonb_build_object('ok', count(*) filter (where t.state = 'ok'), 'failed', count(*) filter (where t.state = 'failed'), 'ms', round(avg(t.ms) filter (where t.state = 'ok')))
                from platform.robot_steps t join platform.robot_runs r on r.id = t.run_id where t.step = x.k and r.started_at > now() - interval '24 hours')) order by x.n)
      from unnest(array['page', 'sign_in', 'invoice', 'clean_up', 'sign_out', 'signing']) with ordinality x(k, n)),
    'last_run', (select jsonb_build_object('state', state, 'at', started_at) from platform.robot_runs where state <> 'running' order by id desc limit 1),
    'alerts', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'name', platform.robot_step_name(a.step), 'opened_at', a.opened_at, 'closed_at', a.closed_at, 'detail', a.detail) order by a.closed_at is not null, a.opened_at desc)
      from (select * from platform.robot_alerts order by closed_at is not null, opened_at desc limit 20) a), '[]'));
end $$;

-- The first call makes the robot and switches it on; later calls give it a new password
create function public.platform_robot_setup(p_api_url text, p_anon_key text) returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_admin uuid := sysadmin.require_admin(); s platform.robot_settings;
begin
  if coalesce(p_api_url, '') !~ '^https://[a-z0-9]{20}\.supabase\.co$' then raise exception 'That is not the address of our database service'; end if;
  if length(coalesce(p_anon_key, '')) not between 20 and 2000 or p_anon_key ~ '\s' then raise exception 'The public key is missing'; end if;
  perform pg_advisory_xact_lock(hashtext('platform.robot_setup'));
  select * into s from platform.robot_settings;
  if not found then perform platform.robot_make(v_admin, p_api_url, p_anon_key);
  else
    update auth.users set encrypted_password = extensions.crypt(platform.robot_password(), extensions.gen_salt('bf')), updated_at = now() where id = s.user_id;
    update platform.robot_settings set api_url = p_api_url, anon_key = p_anon_key, is_on = true, run_now = true where id;
  end if;
  perform sysadmin.log('robot_setup', null, (select tenant_id from platform.robot_settings), '{}');
  return public.platform_robot();
end $$;

create function public.platform_robot_save(p_on boolean, p_every int, p_email boolean) returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  perform sysadmin.require_admin();
  if p_on is null or p_email is null or p_every is null or p_every not between 5 and 60 then raise exception 'Choose between 5 and 60 minutes'; end if;
  update platform.robot_settings set is_on = p_on, every_minutes = p_every, email_alerts = p_email where id;
  if not found then raise exception 'Set up the robot first'; end if;
  perform sysadmin.log('robot_settings', null, null, jsonb_build_object('on', p_on, 'every_minutes', p_every, 'email', p_email));
  return public.platform_robot();
end $$;

create function public.platform_robot_run() returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  perform sysadmin.require_admin();
  update platform.robot_settings set run_now = true where id;
  if not found then raise exception 'Set up the robot first'; end if;
  return public.platform_robot();
end $$;

do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig, n.nspname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'platform' and p.proname in ('tell_admins', 'robot_step_name', 'robot_judge', 'robot_send', 'robot_finish', 'robot_start', 'robot_tick', 'robot_tidy', 'robot_password', 'robot_make'))
      or (n.nspname = 'public' and p.proname in ('platform_robot', 'platform_robot_setup', 'platform_robot_save', 'platform_robot_run')) loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.nspname = 'public' then execute format('grant execute on function %s to authenticated', f.sig); end if;
  end loop;
end $$;

insert into sysadmin.minute_batch (jobname, command, position) values ('platform-robot', 'select platform.robot_tick()', 120);
select cron.schedule('platform-robot-tidy', '25 4 * * *', 'select platform.robot_tidy()');
