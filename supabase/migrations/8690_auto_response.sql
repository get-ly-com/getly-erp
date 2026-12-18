-- 8690: Automatic responses. When threat watch (8600) raises an alert, the company's owner decides what happens
-- on its own, per alert type and severity:
--   notify          tell owners and admins (in-app notice; owners also get an email when the email key is set)
--   sign_out        sign the person out everywhere (ends their auth sessions)
--   two_step        ask for a 2-step code next time (cleared once they verify one)
--   pause           pause the account (blocked from signing in until an owner undoes it)
--   freeze_exports  stop the person's exports in this company (export guard, 8660)
--   remove_role     take back a role that was just given (role_grant alerts only)
--
-- Safety:
--   * No rules = nothing happens. Nothing is seeded.
--   * New rules start in trial mode: they only record what they would have done. An owner switches a rule to live.
--   * Owners are never acted on; their alerts only notify.
--   * The last admin (the only owner/admin left besides the person) is never acted on.
--   * Rate limit: at most N live actions (besides notices) per hour per company (default 10). Over it, actions
--     are skipped and recorded.
--   * Pause only when the person belongs to no other company, so one company can not lock someone out of another
--     (same idea as login rules, 8650). Otherwise it is skipped and recorded.
--   * Every action is recorded in security.auto_response_actions with an undo where one is possible
--     (sign-out can not be undone).
--   * It runs in the database when an alert row is inserted (trigger), never in the browser. A failure never
--     stops the alert from being saved.
--
-- Reuses: security.require_role (3100), security.threat_alerts and its 15-minute scan (8600), crm.notifications
-- (in-app notices, same as brain.autonomy_notify 3020), the Resend key in the vault + pg_net (as 6955),
-- auth.sessions (as 8650 grc.login_rules_srv_enforce), auth.users.banned_until (read by 3070 and 8670 as
-- "suspended"), access.member_roles and access.events (role_assigned detail.role_id), public.export_guard_check
-- (8660, wrapped below, not copied), and the /mfa page + AppShell two-step redirect.
-- New: settings, rules, actions log, holds (two_step / freeze_exports / pause), the engine and grc.auto_response_*.
--
-- PREVIEW ONLY. NOT APPLIED to the live database. Needs 3100, 8600 (and 8660 for export freezes).
-- Undo: supabase/rollback/8690_auto_response_down.sql

create schema if not exists security;
create schema if not exists grc;

-- ---------------------------------------------------------------------------------------------------- tables

create table if not exists security.auto_response_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  max_per_hour int not null default 10 check (max_per_hour between 1 and 100),
  switched_off boolean not null default false,
  updated_by uuid,
  updated_at timestamptz not null default now()
);

create table if not exists security.auto_response_rules (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  alert_rule text not null check (alert_rule in ('any', 'new_country', 'odd_hours', 'impossible_travel', 'failed_logins',
                                                  'bulk_export', 'mass_delete', 'role_grant', 'login_rule')),
  min_severity text not null default 'high' check (min_severity in ('low', 'medium', 'high')),
  actions text[] not null check (cardinality(actions) between 1 and 6
    and actions <@ array['notify', 'sign_out', 'two_step', 'pause', 'freeze_exports', 'remove_role']),
  mode text not null default 'trial' check (mode in ('trial', 'live')),
  enabled boolean not null default true,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_by uuid,
  updated_at timestamptz not null default now(),
  unique (tenant_id, alert_rule, min_severity)
);

create table if not exists security.auto_response_actions (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  alert_id bigint,
  rule_id bigint,
  action text not null,
  target_user uuid,
  target_email text,
  mode text not null check (mode in ('trial', 'live')),
  outcome text not null check (outcome in ('done', 'would_do', 'skipped', 'failed', 'undone')),
  reason text,
  undo jsonb,                       -- what undo needs; null = can not be undone
  undone_by uuid,
  undone_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists auto_response_actions_tenant_time on security.auto_response_actions (tenant_id, created_at desc);
create index if not exists auto_response_actions_alert on security.auto_response_actions (alert_id);

create table if not exists security.auto_response_holds (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null,
  kind text not null check (kind in ('two_step', 'freeze_exports', 'pause')),
  action_id bigint references security.auto_response_actions(id) on delete set null,
  created_at timestamptz not null default now(),
  lifted_at timestamptz,
  lifted_by uuid
);
create index if not exists auto_response_holds_active on security.auto_response_holds (tenant_id, user_id, kind) where lifted_at is null;

alter table security.auto_response_settings enable row level security;
alter table security.auto_response_rules enable row level security;
alter table security.auto_response_actions enable row level security;
alter table security.auto_response_holds enable row level security;
revoke all on security.auto_response_settings, security.auto_response_rules, security.auto_response_actions,
  security.auto_response_holds from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------- helpers

create or replace function security.auto_response_sev_rank(p text) returns int
language sql immutable set search_path to '' as $$
  select case p when 'high' then 3 when 'medium' then 2 when 'low' then 1 else 0 end;
$$;

create or replace function security.auto_response_hold_active(p_tenant uuid, p_user uuid, p_kind text) returns boolean
language sql stable security definer set search_path to '' as $$
  select exists (select 1 from security.auto_response_holds h
                  where h.tenant_id = p_tenant and h.user_id = p_user and h.kind = p_kind and h.lifted_at is null);
$$;

-- In-app notice to owners and admins, email to owners (only when the Resend key is in the vault and pg_net is on).
create or replace function security.auto_response_tell(p_tenant uuid, p_title text, p_body text, p_dedupe text) returns void
language plpgsql security definer set search_path to '' as $$
declare v_key text; v_to text[];
begin
  insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
  select p_tenant, m.user_id, left(p_title, 200), left(p_body, 1000), '/dashboard/security/auto-response', left(p_dedupe, 200), 'security'
    from public.tenant_members m where m.tenant_id = p_tenant and m.role in ('owner', 'admin')
  on conflict do nothing;
  begin
    if to_regclass('vault.decrypted_secrets') is null or not exists (select 1 from pg_extension where extname = 'pg_net') then return; end if;
    execute 'select decrypted_secret from vault.decrypted_secrets where name = ''resend_api_key'' limit 1' into v_key;
    if coalesce(v_key, '') = '' then return; end if;
    select array_agg(u.email::text) into v_to from public.tenant_members m join auth.users u on u.id = m.user_id
     where m.tenant_id = p_tenant and m.role = 'owner' and u.email is not null;
    if v_to is null then return; end if;
    execute 'select net.http_post(url := $1, body := $2, headers := $3, timeout_milliseconds := 8000)'
      using 'https://api.resend.com/emails',
            jsonb_build_object('from', '"ErpJoy Security" <support@erpjoy.com>', 'to', to_jsonb(v_to),
              'subject', left(p_title, 150), 'text', p_body || E'\n\nSee and undo: https://app.erpjoy.com/dashboard/security/auto-response'),
            jsonb_build_object('Authorization', 'Bearer ' || v_key, 'Content-Type', 'application/json');
  exception when others then
    raise warning 'auto response email failed: %', sqlerrm;
  end;
end $$;

-- The role that a role_grant alert says was given: {kind: member_role, user, role_id} or {kind: member, user, from, to}.
create or replace function security.auto_response_granted(p_alert security.threat_alerts) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare ev jsonb := p_alert.evidence -> 0; v_event access.events; v_log record;
begin
  if p_alert.rule <> 'role_grant' or ev is null then return null; end if;
  if ev ->> 'source' = 'access.events' then
    select * into v_event from access.events e where e.id = (ev ->> 'id')::bigint and e.tenant_id = p_alert.tenant_id;
    if v_event.kind = 'role_assigned' and v_event.target_user is not null and v_event.detail ? 'role_id' then
      return jsonb_build_object('kind', 'member_role', 'user', v_event.target_user, 'role_id', v_event.detail ->> 'role_id');
    end if;
  elsif ev ->> 'source' = 'accounting.audit_log' then
    select al.changes, al.row_id, al.action into v_log from accounting.audit_log al
     where al.id::text = ev ->> 'id' and al.tenant_id = p_alert.tenant_id;
    if v_log.changes is not null then
      return jsonb_build_object('kind', 'member', 'user', coalesce(v_log.changes ->> 'user_id', v_log.row_id),
        'from', coalesce(v_log.changes -> 'role' ->> 'from', 'viewer'),
        'to', coalesce(v_log.changes -> 'role' ->> 'to', v_log.changes ->> 'role'));
    end if;
  end if;
  return null;
end $$;

-- Why this person must not be acted on, or null.
create or replace function security.auto_response_protected(p_tenant uuid, p_user uuid) returns text
language plpgsql stable security definer set search_path to '' as $$
declare v_role text;
begin
  if p_user is null then return 'The alert does not name a person in this company.'; end if;
  select tm.role into v_role from public.tenant_members tm where tm.tenant_id = p_tenant and tm.user_id = p_user;
  if v_role is null then return 'This person is not a member of the company.'; end if;
  if v_role = 'owner' then return 'Owners are never acted on automatically. Owners were told instead.'; end if;
  if v_role = 'admin' and not exists (
       select 1 from public.tenant_members tm join auth.users u on u.id = tm.user_id
        where tm.tenant_id = p_tenant and tm.user_id <> p_user and tm.role in ('owner', 'admin')
          and (u.banned_until is null or u.banned_until < now())) then
    return 'This is the last admin of the company, so nothing was done to them.';
  end if;
  return null;
end $$;

-- ---------------------------------------------------------------------------------------------------- one action

-- Runs one live action. Returns {outcome, reason, undo}.
create or replace function security.auto_response_do(p_alert security.threat_alerts, p_action text, p_user uuid) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare v_n int; v_g jsonb; v_target uuid; v_row access.member_roles; v_ban timestamptz; v_why text;
begin
  if p_action = 'sign_out' then
    delete from auth.sessions where user_id = p_user;
    get diagnostics v_n = row_count;
    return jsonb_build_object('outcome', 'done', 'reason', 'Signed out of ' || v_n || ' session(s). This can not be undone; they can sign in again.');
  elsif p_action = 'two_step' then
    if security.auto_response_hold_active(p_alert.tenant_id, p_user, 'two_step') then
      return jsonb_build_object('outcome', 'skipped', 'reason', 'A 2-step check was already waiting for this person.');
    end if;
    return jsonb_build_object('outcome', 'done', 'reason', 'They must enter a 2-step code before using the company again.',
      'hold', 'two_step', 'undo', jsonb_build_object('kind', 'hold'));
  elsif p_action = 'freeze_exports' then
    if security.auto_response_hold_active(p_alert.tenant_id, p_user, 'freeze_exports') then
      return jsonb_build_object('outcome', 'skipped', 'reason', 'Exports were already frozen for this person.');
    end if;
    return jsonb_build_object('outcome', 'done', 'reason', 'Their exports in this company are stopped until an owner undoes it.',
      'hold', 'freeze_exports', 'undo', jsonb_build_object('kind', 'hold'));
  elsif p_action = 'pause' then
    if exists (select 1 from public.tenant_members tm where tm.user_id = p_user and tm.tenant_id <> p_alert.tenant_id) then
      return jsonb_build_object('outcome', 'skipped', 'reason', 'Not paused: this person also belongs to another company, and one company can not lock them out of another.');
    end if;
    select u.banned_until into v_ban from auth.users u where u.id = p_user;
    if v_ban is not null and v_ban > now() then
      return jsonb_build_object('outcome', 'skipped', 'reason', 'The account was already paused.');
    end if;
    update auth.users set banned_until = '2999-12-31 00:00:00+00'::timestamptz where id = p_user;
    delete from auth.sessions where user_id = p_user;
    return jsonb_build_object('outcome', 'done', 'reason', 'Account paused and signed out. An owner can undo this.',
      'hold', 'pause', 'undo', jsonb_build_object('kind', 'pause', 'banned_until', v_ban));
  elsif p_action = 'remove_role' then
    v_g := security.auto_response_granted(p_alert);
    if v_g is null then
      return jsonb_build_object('outcome', 'skipped', 'reason', 'Only for "access raised" alerts where the role that was given is known.');
    end if;
    v_target := (v_g ->> 'user')::uuid;
    v_why := security.auto_response_protected(p_alert.tenant_id, v_target);
    if v_why is not null then return jsonb_build_object('outcome', 'skipped', 'reason', v_why); end if;
    -- An owner put this role back by hand in the last day: leave it.
    if exists (select 1 from security.auto_response_actions a
                where a.tenant_id = p_alert.tenant_id and a.action = 'remove_role' and a.outcome = 'undone'
                  and a.target_user = v_target and a.undone_at > now() - interval '1 day') then
      return jsonb_build_object('outcome', 'skipped', 'reason', 'An owner gave this role back in the last day, so it was left alone.');
    end if;
    if v_g ->> 'kind' = 'member_role' then
      delete from access.member_roles mr
       where mr.tenant_id = p_alert.tenant_id and mr.user_id = v_target and mr.role_id = (v_g ->> 'role_id')::uuid
      returning * into v_row;
      if v_row.user_id is null then return jsonb_build_object('outcome', 'skipped', 'reason', 'That role had already been removed.'); end if;
      return jsonb_build_object('outcome', 'done', 'reason', 'The role that was just given was taken back.', 'target', v_target,
        'undo', jsonb_build_object('kind', 'member_role', 'row', to_jsonb(v_row)));
    else
      if (v_g ->> 'from') not in ('admin', 'accountant', 'viewer') or (v_g ->> 'from') = (v_g ->> 'to') then
        return jsonb_build_object('outcome', 'skipped', 'reason', 'The earlier role is not known, so nothing was changed.');
      end if;
      update public.tenant_members set role = v_g ->> 'from'
       where tenant_id = p_alert.tenant_id and user_id = v_target and role = v_g ->> 'to';
      get diagnostics v_n = row_count;
      if v_n = 0 then return jsonb_build_object('outcome', 'skipped', 'reason', 'Their role had already changed again.'); end if;
      return jsonb_build_object('outcome', 'done', 'reason', 'Put back from ' || (v_g ->> 'to') || ' to ' || (v_g ->> 'from') || '.', 'target', v_target,
        'undo', jsonb_build_object('kind', 'member', 'role', v_g ->> 'to', 'was', v_g ->> 'from'));
    end if;
  end if;
  return jsonb_build_object('outcome', 'skipped', 'reason', 'Unknown action.');
end $$;

-- ---------------------------------------------------------------------------------------------------- engine

-- Applies the company's rules to one alert. p_force_trial = only record (used by "Try on this alert").
create or replace function security.auto_response_handle(p_alert security.threat_alerts, p_force_trial boolean default false)
returns int language plpgsql security definer set search_path to '' as $$
declare
  v_set security.auto_response_settings;
  v_action text; v_rule_id bigint; v_mode text;
  v_user uuid := p_alert.user_id; v_email text := p_alert.email;
  v_protect text; v_used int; v_res jsonb; v_id bigint; v_target uuid;
  v_count int := 0; v_summary text := ''; v_live_any boolean := false; v_notify boolean := false; v_notify_mode text;
begin
  select * into v_set from security.auto_response_settings where tenant_id = p_alert.tenant_id;
  if coalesce(v_set.switched_off, false) and not p_force_trial then return 0; end if;
  v_protect := security.auto_response_protected(p_alert.tenant_id, v_user);

  -- One entry per action across the matching rules; a live rule wins over a trial one.
  for v_action, v_rule_id, v_mode in
    select distinct on (a.action) a.action, r.id, case when p_force_trial then 'trial' else r.mode end
      from security.auto_response_rules r cross join lateral unnest(r.actions) a(action)
     where r.tenant_id = p_alert.tenant_id and r.enabled
       and r.alert_rule in ('any', p_alert.rule)
       and security.auto_response_sev_rank(p_alert.severity) >= security.auto_response_sev_rank(r.min_severity)
     order by a.action, (r.mode = 'live') desc, r.id
  loop
    if v_action = 'notify' then v_notify := true; v_notify_mode := v_mode; continue; end if;
    v_target := v_user;
    v_res := null;
    if v_protect is not null and v_action <> 'remove_role' then
      v_res := jsonb_build_object('outcome', 'skipped', 'reason', v_protect);
    elsif v_mode = 'trial' then
      v_res := jsonb_build_object('outcome', 'would_do', 'reason', 'Trial mode: recorded only, nothing was changed.');
      if v_action = 'remove_role' then v_target := coalesce((security.auto_response_granted(p_alert) ->> 'user')::uuid, v_user); end if;
    else
      select count(*) into v_used from security.auto_response_actions a
       where a.tenant_id = p_alert.tenant_id and a.mode = 'live' and a.outcome in ('done', 'undone')
         and a.action <> 'notify' and a.created_at > now() - interval '1 hour';
      if v_used >= coalesce(v_set.max_per_hour, 10) then
        v_res := jsonb_build_object('outcome', 'skipped', 'reason',
          'Limit reached: ' || coalesce(v_set.max_per_hour, 10) || ' automatic actions in the last hour. An owner should look now.');
      else
        begin
          v_res := security.auto_response_do(p_alert, v_action, v_user);
        exception when others then
          v_res := jsonb_build_object('outcome', 'failed', 'reason', 'Could not do it: ' || left(sqlerrm, 300));
        end;
      end if;
      v_live_any := true;
    end if;
    v_target := coalesce((v_res ->> 'target')::uuid, v_target);

    insert into security.auto_response_actions (tenant_id, alert_id, rule_id, action, target_user, target_email, mode, outcome, reason, undo)
    values (p_alert.tenant_id, p_alert.id, v_rule_id, v_action, v_target,
            coalesce((select u.email::text from auth.users u where u.id = v_target), v_email),
            v_mode, v_res ->> 'outcome', v_res ->> 'reason', case when v_res ->> 'outcome' = 'done' then v_res -> 'undo' end)
    returning id into v_id;
    if v_res ->> 'outcome' = 'done' and v_res ? 'hold' then
      insert into security.auto_response_holds (tenant_id, user_id, kind, action_id) values (p_alert.tenant_id, v_target, v_res ->> 'hold', v_id);
    end if;
    v_summary := v_summary || E'\n- ' || replace(v_action, '_', ' ') || ': ' || (v_res ->> 'outcome') || '. ' || coalesce(v_res ->> 'reason', '');
    v_count := v_count + 1;
  end loop;

  -- Owners always hear about live actions, even without a notify rule.
  if v_notify or v_live_any then
    v_mode := case when v_notify and v_notify_mode = 'trial' and not v_live_any then 'trial' else 'live' end;
    if v_mode = 'live' then
      perform security.auto_response_tell(p_alert.tenant_id, 'Security alert: ' || p_alert.title,
        coalesce(v_email, 'Someone') || ': ' || p_alert.what || E'\nWhy: ' || p_alert.why
          || case when v_summary <> '' then E'\nWhat happened automatically:' || v_summary else '' end,
        'auto_response:' || p_alert.id);
    end if;
    insert into security.auto_response_actions (tenant_id, alert_id, rule_id, action, target_user, target_email, mode, outcome, reason)
    values (p_alert.tenant_id, p_alert.id, null, 'notify', v_user, v_email, v_mode,
            case when v_mode = 'live' then 'done' else 'would_do' end,
            case when v_mode = 'live' then 'Owners and admins were told.' else 'Trial mode: owners and admins would be told.' end);
    v_count := v_count + 1;
  end if;
  return v_count;
end $$;

create or replace function security.auto_response_on_alert() returns trigger
language plpgsql security definer set search_path to '' as $$
begin
  if not exists (select 1 from security.auto_response_rules r where r.tenant_id = new.tenant_id and r.enabled) then return null; end if;
  begin
    perform security.auto_response_handle(new, false);
  exception when others then
    raise warning 'auto response failed for alert %: %', new.id, sqlerrm;
  end;
  return null;
end $$;

drop trigger if exists auto_response_on_alert on security.threat_alerts;
create trigger auto_response_on_alert after insert on security.threat_alerts
  for each row execute function security.auto_response_on_alert();

revoke all on function security.auto_response_sev_rank(text), security.auto_response_hold_active(uuid, uuid, text),
  security.auto_response_tell(uuid, text, text, text), security.auto_response_granted(security.threat_alerts),
  security.auto_response_protected(uuid, uuid), security.auto_response_do(security.threat_alerts, text, uuid),
  security.auto_response_handle(security.threat_alerts, boolean), security.auto_response_on_alert()
  from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------- enforcement

-- Two-step hold: AppShell asks this on each load and sends the person to /mfa. Once their sign-in is
-- two-step verified (aal2), the hold is cleared.
create or replace function public.my_two_step_hold(p_tenant uuid) returns boolean
language plpgsql security definer set search_path to '' as $$
begin
  if auth.uid() is null then return false; end if;
  if not security.auto_response_hold_active(p_tenant, auth.uid(), 'two_step') then return false; end if;
  if coalesce((select auth.jwt()) ->> 'aal', 'aal1') = 'aal2' then
    update security.auto_response_holds set lifted_at = now(), lifted_by = auth.uid()
     where tenant_id = p_tenant and user_id = auth.uid() and kind = 'two_step' and lifted_at is null;
    return false;
  end if;
  return true;
end $$;
revoke all on function public.my_two_step_hold(uuid) from public, anon;
grant execute on function public.my_two_step_hold(uuid) to authenticated;

-- Export freeze: wrap the export guard check (8660) instead of copying it. The original is moved to
-- security.export_guard_check_base and still does all the work; a frozen person is stopped first.
do $$
begin
  if to_regprocedure('public.export_guard_check(uuid, text, text, integer, text[], jsonb)') is not null
     and to_regprocedure('security.export_guard_check_base(uuid, text, text, integer, text[], jsonb)') is null then
    alter function public.export_guard_check(uuid, text, text, integer, text[], jsonb) rename to export_guard_check_base;
    alter function public.export_guard_check_base(uuid, text, text, integer, text[], jsonb) set schema security;
    revoke all on function security.export_guard_check_base(uuid, text, text, integer, text[], jsonb) from public, anon, authenticated;
  end if;
  if to_regprocedure('security.export_guard_check_base(uuid, text, text, integer, text[], jsonb)') is not null then
    execute $f$
      create or replace function public.export_guard_check(p_tenant uuid, p_source text, p_format text, p_rows int,
        p_columns text[] default '{}', p_sensitive jsonb default '{}'::jsonb)
      returns jsonb language plpgsql security definer set search_path to '' as $b$
      declare v_role text := security.require_role(p_tenant); v_log bigint;
      begin
        if security.auto_response_hold_active(p_tenant, auth.uid(), 'freeze_exports') then
          insert into security.export_log (tenant_id, user_id, email, role, source, format, row_count, outcome, reason)
          values (p_tenant, auth.uid(), (select u.email from auth.users u where u.id = auth.uid()), v_role,
                  left(coalesce(nullif(trim(p_source), ''), 'export'), 200), security.export_clean_format(p_format),
                  greatest(coalesce(p_rows, 0), 0), 'blocked', 'Exports are frozen for this person after a security alert.')
          returning id into v_log;
          return jsonb_build_object('decision', 'block', 'mask', '[]'::jsonb, 'watermark', false, 'request_id', null,
            'reason', 'Your exports are paused after a security alert. Ask an owner to check it and lift the pause.');
        end if;
        return security.export_guard_check_base(p_tenant, p_source, p_format, p_rows, p_columns, p_sensitive);
      end $b$;
    $f$;
    revoke all on function public.export_guard_check(uuid, text, text, integer, text[], jsonb) from public, anon;
    grant execute on function public.export_guard_check(uuid, text, text, integer, text[], jsonb) to authenticated;
  end if;
end $$;

-- ---------------------------------------------------------------------------------------------------- page

create or replace function grc.auto_response_overview(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v_role text := security.require_role(p_tenant, array['owner', 'admin', 'compliance_officer']);
begin
  return jsonb_build_object(
    'can_edit', v_role = 'owner',
    'settings', (select jsonb_build_object('max_per_hour', coalesce(s.max_per_hour, 10), 'switched_off', coalesce(s.switched_off, false))
                   from (select 1) one left join security.auto_response_settings s on s.tenant_id = p_tenant),
    'rules', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'alert_rule', r.alert_rule, 'min_severity', r.min_severity,
                         'actions', to_jsonb(r.actions), 'mode', r.mode, 'enabled', r.enabled, 'updated_at', r.updated_at) order by r.id)
                         from security.auto_response_rules r where r.tenant_id = p_tenant), '[]'::jsonb),
    'actions', coalesce((select jsonb_agg(to_jsonb(x) order by x.created_at desc) from (
                 select a.id, a.alert_id, a.action, a.target_email, a.mode, a.outcome, a.reason, a.created_at,
                        (a.undo is not null and a.outcome = 'done') as can_undo, a.undone_at,
                        (select u.email::text from auth.users u where u.id = a.undone_by) as undone_by,
                        t.title as alert_title, t.rule as alert_rule, t.severity
                   from security.auto_response_actions a left join security.threat_alerts t on t.id = a.alert_id
                  where a.tenant_id = p_tenant order by a.created_at desc limit 200) x), '[]'::jsonb),
    'holds', coalesce((select jsonb_agg(jsonb_build_object('id', h.id, 'kind', h.kind, 'email', u.email, 'since', h.created_at, 'action_id', h.action_id))
                         from security.auto_response_holds h left join auth.users u on u.id = h.user_id
                        where h.tenant_id = p_tenant and h.lifted_at is null), '[]'::jsonb),
    'recent_alerts', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'title', t.title, 'rule', t.rule, 'severity', t.severity,
                         'email', t.email, 'at', t.happened_at) order by t.happened_at desc)
                         from (select * from security.threat_alerts where tenant_id = p_tenant order by happened_at desc limit 30) t), '[]'::jsonb),
    'used_last_hour', (select count(*) from security.auto_response_actions a where a.tenant_id = p_tenant and a.mode = 'live'
                         and a.outcome in ('done', 'undone') and a.action <> 'notify' and a.created_at > now() - interval '1 hour')
  );
end $$;

-- p_rule: {alert_rule, min_severity, actions[], mode, enabled}. New rules always start in trial mode.
create or replace function grc.auto_response_rule_save(p_tenant uuid, p_id bigint, p_rule jsonb) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare
  v_actions text[] := array(select distinct jsonb_array_elements_text(coalesce(p_rule -> 'actions', '[]'::jsonb)));
  v_alert text := coalesce(p_rule ->> 'alert_rule', 'any');
  v_sev text := coalesce(p_rule ->> 'min_severity', 'high');
  v_mode text := coalesce(p_rule ->> 'mode', 'trial');
  v_id bigint;
begin
  perform security.require_role(p_tenant, array['owner']);
  if cardinality(v_actions) = 0 then raise exception 'Pick at least one thing to do'; end if;
  if 'remove_role' = any (v_actions) and v_alert not in ('role_grant', 'any') then
    raise exception 'Taking back a role only works for "access raised" alerts';
  end if;
  if v_mode not in ('trial', 'live') then raise exception 'Mode must be trial or live'; end if;
  if p_id is null then
    insert into security.auto_response_rules (tenant_id, alert_rule, min_severity, actions, mode, enabled, created_by, updated_by)
    values (p_tenant, v_alert, v_sev, v_actions, 'trial', coalesce((p_rule ->> 'enabled')::boolean, true), auth.uid(), auth.uid())
    returning id into v_id;
  else
    update security.auto_response_rules set alert_rule = v_alert, min_severity = v_sev, actions = v_actions, mode = v_mode,
           enabled = coalesce((p_rule ->> 'enabled')::boolean, enabled), updated_by = auth.uid(), updated_at = now()
     where id = p_id and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'Rule not found'; end if;
  end if;
  return jsonb_build_object('id', v_id);
exception when unique_violation then
  raise exception 'There is already a rule for this alert and severity. Change that one instead.';
end $$;

create or replace function grc.auto_response_rule_delete(p_tenant uuid, p_id bigint) returns jsonb
language plpgsql security definer set search_path to '' as $$
begin
  perform security.require_role(p_tenant, array['owner']);
  delete from security.auto_response_rules where id = p_id and tenant_id = p_tenant;
  return jsonb_build_object('deleted', found);
end $$;

create or replace function grc.auto_response_settings_save(p_tenant uuid, p_max_per_hour int, p_switched_off boolean) returns jsonb
language plpgsql security definer set search_path to '' as $$
begin
  perform security.require_role(p_tenant, array['owner']);
  if p_max_per_hour is null or p_max_per_hour not between 1 and 100 then raise exception 'The hourly limit must be between 1 and 100'; end if;
  insert into security.auto_response_settings (tenant_id, max_per_hour, switched_off, updated_by)
  values (p_tenant, p_max_per_hour, coalesce(p_switched_off, false), auth.uid())
  on conflict (tenant_id) do update set max_per_hour = excluded.max_per_hour, switched_off = excluded.switched_off,
    updated_by = excluded.updated_by, updated_at = now();
  return jsonb_build_object('max_per_hour', p_max_per_hour, 'switched_off', coalesce(p_switched_off, false));
end $$;

create or replace function grc.auto_response_undo(p_tenant uuid, p_action bigint) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare a security.auto_response_actions; v_row access.member_roles;
begin
  perform security.require_role(p_tenant, array['owner']);
  select * into a from security.auto_response_actions where id = p_action and tenant_id = p_tenant for update;
  if a.id is null then raise exception 'Not found'; end if;
  if a.outcome <> 'done' or a.undo is null then raise exception 'This one can not be undone'; end if;
  if a.undo ->> 'kind' = 'pause' then
    update auth.users set banned_until = nullif(a.undo ->> 'banned_until', '')::timestamptz where id = a.target_user;
  elsif a.undo ->> 'kind' = 'member_role' then
    v_row := jsonb_populate_record(null::access.member_roles, a.undo -> 'row');
    insert into access.member_roles select v_row.* on conflict do nothing;
  elsif a.undo ->> 'kind' = 'member' then
    update public.tenant_members set role = a.undo ->> 'role'
     where tenant_id = p_tenant and user_id = a.target_user and role = a.undo ->> 'was';
    if not found then raise exception 'Their role has changed since, so it was not put back. Change it on the Access page.'; end if;
  end if;
  update security.auto_response_holds set lifted_at = now(), lifted_by = auth.uid() where action_id = a.id and lifted_at is null;
  update security.auto_response_actions set outcome = 'undone', undone_by = auth.uid(), undone_at = now() where id = a.id;
  return jsonb_build_object('undone', true);
end $$;

-- "What would my rules do with this alert?" Records trial results only; never changes anything.
create or replace function grc.auto_response_try(p_tenant uuid, p_alert bigint) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare v_alert security.threat_alerts; v_n int;
begin
  perform security.require_role(p_tenant, array['owner']);
  select * into v_alert from security.threat_alerts where id = p_alert and tenant_id = p_tenant;
  if v_alert.id is null then raise exception 'Alert not found'; end if;
  v_n := security.auto_response_handle(v_alert, true);
  return jsonb_build_object('recorded', v_n);
end $$;

revoke all on function grc.auto_response_overview(uuid), grc.auto_response_rule_save(uuid, bigint, jsonb),
  grc.auto_response_rule_delete(uuid, bigint), grc.auto_response_settings_save(uuid, int, boolean),
  grc.auto_response_undo(uuid, bigint), grc.auto_response_try(uuid, bigint) from public, anon;
grant execute on function grc.auto_response_overview(uuid), grc.auto_response_rule_save(uuid, bigint, jsonb),
  grc.auto_response_rule_delete(uuid, bigint), grc.auto_response_settings_save(uuid, int, boolean),
  grc.auto_response_undo(uuid, bigint), grc.auto_response_try(uuid, bigint) to authenticated;
