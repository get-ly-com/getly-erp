-- 8670: Security score. One number from 0 to 100 per company, with a short checklist of plain-English findings.
-- Shown on Security > Security score (frontend/pages/dashboard/security/score.tsx) to owners and admins.
--
-- Each check has a weight. Score = weight of passed checks / weight of checks that apply x 100, rounded.
-- A check that does not apply (for example single sign-on when it is not set up, or a feature that is not
-- installed in this database) is shown as "Not scored" and left out of the sum.
--
--   key              weight  passes when
--   mfa_admins         25    every owner and admin has a verified two-step sign-in factor (auth.mfa_factors)
--   open_threats       15    no open high-severity threat watch alert (security.threat_alerts, 8600)
--   admin_count        10    at most 3 owners/admins, or at most 1 in 5 members
--   stale_staff        10    nobody who joined 90+ days ago has gone 90+ days without signing in
--   ai_guard           10    AI guard on and set to stop unsafe requests (security.ai_guard_settings, 8610;
--                            no row = the 8610 defaults, which are on + stop)
--   api_keys           10    no active API key unused for 90 days or older than a year (integrations.api_keys)
--   mass_exports       10    in the last 7 days no export of 5,000+ rows and nobody made 5+ exports
--                            (accounting.data_exports)
--   sso                 5    single sign-on is registered and its domains are verified (only when set up)
--   login_rules         5    at least one sign-in rule is on (security.login_rules, 8650; only if installed)
--   export_limits       5    export limits are set (security.export_rules, 8660; only if installed)
--
-- Every table outside auth/public is reached by guarded dynamic SQL, so the function works whether or not
-- 8600, 8610, 8650 and 8660 are applied.
-- New: security.score_history (one row per company per day, for the trend), security.score_compute,
-- security.score_snapshot_all (daily pg_cron job 'security-score-daily'), public.security_score (the page).
--
-- NOT APPLIED. Live database apply needs the founder's yes. Additive only. Undo: supabase/rollback/8670_security_score_down.sql

create schema if not exists security;

create table if not exists security.score_history (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  day date not null,
  score int not null check (score between 0 and 100),
  passed int not null default 0,
  failed int not null default 0,
  checks jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now(),
  primary key (tenant_id, day)
);

alter table security.score_history enable row level security;
revoke all on security.score_history from public, anon, authenticated;

-- Owners and admins may read their company's history directly; writes only through the functions below.
drop policy if exists score_history_managers_read on security.score_history;
create policy score_history_managers_read on security.score_history for select to authenticated
  using (tenant_id in (select tm.tenant_id from public.tenant_members tm
                        where tm.user_id = (select auth.uid()) and tm.role in ('owner', 'admin')));
grant select on security.score_history to authenticated;

-- ---------------------------------------------------------------------------------------------------- helpers

-- One checklist line. p_status: 'pass', 'fail' or 'skip' (not scored).
create or replace function security.score_item(p_key text, p_weight int, p_status text, p_title text,
  p_detail text, p_why text, p_fix_label text, p_fix_link text)
returns jsonb
language sql
immutable
set search_path to ''
as $$
  select jsonb_build_object('key', p_key, 'weight', p_weight, 'status', p_status, 'title', p_title,
    'detail', p_detail, 'why', p_why, 'fix_label', p_fix_label, 'fix_link', p_fix_link);
$$;

-- People checks: two-step sign-in, number of admins, people who no longer sign in.
create or replace function security.score_people_checks(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_items jsonb := '[]'::jsonb;
  v_no_mfa int; v_admins int; v_members int; v_stale int;
begin
  select count(*) into v_no_mfa
    from public.tenant_members m
   where m.tenant_id = p_tenant and m.role in ('owner', 'admin')
     and not exists (select 1 from auth.mfa_factors f where f.user_id = m.user_id and f.status = 'verified');
  v_items := v_items || security.score_item('mfa_admins', 25, case when v_no_mfa = 0 then 'pass' else 'fail' end,
    'Owners and admins use two-step sign-in',
    case when v_no_mfa = 0 then 'Every owner and admin has an authenticator app set up.'
         else v_no_mfa || ' owner or admin account(s) sign in with a password only.' end,
    'A stolen password is enough to open an account with full control. A code from a phone stops that.',
    'Set up two-step sign-in', '/dashboard/security');

  select count(*) filter (where m.role in ('owner', 'admin')), count(*) into v_admins, v_members
    from public.tenant_members m where m.tenant_id = p_tenant;
  v_items := v_items || security.score_item('admin_count', 10,
    case when v_admins <= 3 or v_admins * 5 <= v_members then 'pass' else 'fail' end,
    'Only a few people have full control',
    v_admins || ' of ' || v_members || ' member(s) are owners or admins.',
    'Each owner or admin can change anything, so each one is a way in. Most companies need two or three.',
    'Review roles', '/dashboard/team');

  select count(*) into v_stale
    from public.tenant_members m join auth.users u on u.id = m.user_id
   where m.tenant_id = p_tenant
     and coalesce(m.created_at::timestamptz, now()) < now() - interval '90 days'
     and (u.last_sign_in_at is null or u.last_sign_in_at < now() - interval '90 days')
     and (u.banned_until is null or u.banned_until < now());
  v_items := v_items || security.score_item('stale_staff', 10, case when v_stale = 0 then 'pass' else 'fail' end,
    'No unused accounts',
    case when v_stale = 0 then 'Everyone has signed in within the last 90 days.'
         else v_stale || ' member(s) have not signed in for 90 days or more but can still get in.' end,
    'Accounts nobody uses are often people who left. Nobody would notice if someone else signed in with them.',
    'Remove people who left', '/dashboard/team');
  return v_items;
end;
$function$;

-- Threat watch, AI guard, API keys and exports.
create or replace function security.score_activity_checks(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_items jsonb := '[]'::jsonb;
  v_n int; v_big int; v_busy int; v_on boolean; v_block boolean;
  c_export_rows constant int := 5000;
  c_exports_per_person constant int := 5;
begin
  if to_regclass('security.threat_alerts') is null then
    v_items := v_items || security.score_item('open_threats', 15, 'skip', 'No open serious threat alerts',
      'Threat watch is not installed yet.', 'Threat watch flags risky sign-ins, big exports and mass deletes.', 'Open threat watch', '/dashboard/security/anomalies');
  else
    execute 'select count(*) from security.threat_alerts where tenant_id = $1 and status = ''open'' and severity = ''high'''
      into v_n using p_tenant;
    v_items := v_items || security.score_item('open_threats', 15, case when v_n = 0 then 'pass' else 'fail' end,
      'No open serious threat alerts',
      case when v_n = 0 then 'No serious alert is waiting.' else v_n || ' serious alert(s) have not been looked at.' end,
      'A serious alert can mean someone is inside an account who should not be. Each one needs a look.',
      'Review alerts', '/dashboard/security/anomalies');
  end if;

  if to_regclass('security.ai_guard_settings') is null then
    v_items := v_items || security.score_item('ai_guard', 10, 'skip', 'AI guard stops unsafe requests',
      'AI guard is not installed yet.', 'AI guard checks what is sent to the AI.', 'Open AI guard', '/dashboard/security/ai-guard');
  else
    execute 'select enabled, block_injection from security.ai_guard_settings where tenant_id = $1' into v_on, v_block using p_tenant;
    v_on := coalesce(v_on, true); v_block := coalesce(v_block, true);
    v_items := v_items || security.score_item('ai_guard', 10, case when v_on and v_block then 'pass' else 'fail' end,
      'AI guard stops unsafe requests',
      case when not v_on then 'AI guard is off.' when not v_block then 'AI guard only flags unsafe requests; it lets them through.'
           else 'AI guard is on and stops unsafe requests.' end,
      'Text in an email or document can try to trick the AI into leaking data. Stopping it is safer than flagging it.',
      'Change AI guard', '/dashboard/security/ai-guard');
  end if;

  select count(*) into v_n from integrations.api_keys k
   where k.tenant_id = p_tenant and k.revoked_at is null and (k.expires_at is null or k.expires_at > now())
     and (coalesce(k.last_used_at, k.created_at::timestamptz) < now() - interval '90 days'
          or k.created_at::timestamptz < now() - interval '365 days');
  v_items := v_items || security.score_item('api_keys', 10, case when v_n = 0 then 'pass' else 'fail' end,
    'No forgotten API keys',
    case when v_n = 0 then 'Every active API key is in use and less than a year old.'
         else v_n || ' active key(s) are unused for 90 days or older than a year.' end,
    'A key that nobody uses still opens your data. Old keys are more likely to have been copied somewhere.',
    'Switch off old keys', '/dashboard/access');

  select count(*) filter (where e.row_count >= c_export_rows) into v_big
    from accounting.data_exports e where e.tenant_id = p_tenant and e.created_at > now() - interval '7 days';
  select count(*) into v_busy from (
    select 1 from accounting.data_exports e where e.tenant_id = p_tenant and e.created_at > now() - interval '7 days'
     group by coalesce(e.user_id::text, e.user_email, '') having count(*) >= c_exports_per_person) s;
  v_items := v_items || security.score_item('mass_exports', 10, case when v_big = 0 and v_busy = 0 then 'pass' else 'fail' end,
    'No big data downloads this week',
    case when v_big = 0 and v_busy = 0 then 'No large or repeated exports in the last 7 days.'
         else v_big || ' export(s) of ' || c_export_rows || '+ rows and ' || v_busy || ' person(s) with '
              || c_exports_per_person || '+ exports in the last 7 days.' end,
    'Taking a full copy of company data is the most common way data leaves with someone who is about to quit.',
    'See who exported', '/dashboard/security/anomalies');
  return v_items;
end;
$function$;

-- Setup checks: single sign-on, sign-in rules (8650) and export limits (8660), each only when it applies.
create or replace function security.score_setup_checks(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_items jsonb := '[]'::jsonb;
  v_sso record; v_unverified int := 0; v_n int;
begin
  select s.status, s.domains, s.last_error into v_sso from integrations.sso_configs s where s.tenant_id = p_tenant;
  if not found then
    v_items := v_items || security.score_item('sso', 5, 'skip', 'Single sign-on is working',
      'Not set up. That is fine for most small companies.', 'Single sign-on lets people use their work account, so leavers lose access in one place.',
      'Set up single sign-on', '/dashboard/integrations/sso');
  else
    if to_regprocedure('integrations.sso_domain_verified(uuid,text)') is not null then
      execute 'select count(*) from unnest($2::text[]) d where not coalesce(integrations.sso_domain_verified($1, d), false)'
        into v_unverified using p_tenant, v_sso.domains;
    end if;
    v_items := v_items || security.score_item('sso', 5,
      case when v_sso.status = 'registered' and v_unverified = 0 then 'pass' else 'fail' end,
      'Single sign-on is working',
      case when v_sso.status <> 'registered' then 'Single sign-on is started but not finished (' || v_sso.status || ').'
           when v_unverified > 0 then v_unverified || ' email domain(s) are not verified yet.'
           else 'Single sign-on is set up and its domains are verified.' end,
      'A half-finished setup can let someone claim your email domain, or leave people signing in with old passwords.',
      'Finish single sign-on', '/dashboard/integrations/sso');
  end if;

  if to_regclass('security.login_rules') is not null then
    execute 'select count(*) from security.login_rules where tenant_id = $1 and enabled' into v_n using p_tenant;
    v_items := v_items || security.score_item('login_rules', 5, case when v_n > 0 then 'pass' else 'fail' end,
      'Sign-in rules are on',
      case when v_n > 0 then v_n || ' sign-in rule(s) are on.' else 'No sign-in rules. Anyone can sign in from any country at any hour.' end,
      'Limiting where and when people can sign in stops most password attacks from abroad.',
      'Add a sign-in rule', '/dashboard/security/login-rules');
  end if;

  if to_regclass('security.export_rules') is not null then
    execute 'select count(*) from security.export_rules where tenant_id = $1 and (max_rows_per_export is not null or max_rows_per_day is not null)'
      into v_n using p_tenant;
    v_items := v_items || security.score_item('export_limits', 5, case when v_n > 0 then 'pass' else 'fail' end,
      'Export limits are set',
      case when v_n > 0 then 'Large exports need approval or are stopped.' else 'Anyone allowed to export can download everything at once.' end,
      'A limit means a full copy of your data cannot leave without someone noticing.',
      'Set export limits', '/dashboard/security/export-guard');
  end if;
  return v_items;
end;
$function$;

-- ---------------------------------------------------------------------------------------------------- score

-- Internal: the score and checklist for one company right now. No client may call it.
create or replace function security.score_compute(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_checks jsonb;
  v_total int; v_got int; v_passed int; v_failed int;
begin
  v_checks := security.score_people_checks(p_tenant) || security.score_activity_checks(p_tenant)
              || security.score_setup_checks(p_tenant);
  select coalesce(sum((c ->> 'weight')::int) filter (where c ->> 'status' <> 'skip'), 0),
         coalesce(sum((c ->> 'weight')::int) filter (where c ->> 'status' = 'pass'), 0),
         count(*) filter (where c ->> 'status' = 'pass'),
         count(*) filter (where c ->> 'status' = 'fail')
    into v_total, v_got, v_passed, v_failed
    from jsonb_array_elements(v_checks) c;
  return jsonb_build_object(
    'score', case when v_total = 0 then 100 else round(100.0 * v_got / v_total)::int end,
    'passed', v_passed, 'failed', v_failed, 'checked_at', now(), 'checks', v_checks);
end;
$function$;

-- Internal: store today's score for one company (one row per day; a later run the same day replaces it).
create or replace function security.score_snapshot(p_tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v jsonb := security.score_compute(p_tenant);
begin
  insert into security.score_history (tenant_id, day, score, passed, failed, checks)
  values (p_tenant, current_date, (v ->> 'score')::int, (v ->> 'passed')::int, (v ->> 'failed')::int, v -> 'checks')
  on conflict (tenant_id, day) do update
    set score = excluded.score, passed = excluded.passed, failed = excluded.failed,
        checks = excluded.checks, created_at = now();
  return v;
end;
$function$;

-- Daily job: every company with at least one owner. One company failing does not stop the rest.
create or replace function security.score_snapshot_all()
returns integer
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_tenant uuid;
  v_done int := 0;
begin
  for v_tenant in select distinct tm.tenant_id from public.tenant_members tm where tm.role = 'owner' loop
    begin
      perform security.score_snapshot(v_tenant);
      v_done := v_done + 1;
    exception when others then
      raise warning 'security score failed for %: %', v_tenant, sqlerrm;
    end;
  end loop;
  return v_done;
end;
$function$;

-- The page: score, checklist and the last 90 days. Owners, admins and compliance officers (same as 8600).
-- Opening the page also stores today's score, so the trend starts on first view.
create or replace function public.security_score(p_tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v jsonb;
begin
  perform security.require_role(p_tenant, array['owner', 'admin', 'compliance_officer']);
  v := security.score_snapshot(p_tenant);
  return v || jsonb_build_object('trend', coalesce((
    select jsonb_agg(jsonb_build_object('day', h.day, 'score', h.score) order by h.day)
      from security.score_history h
     where h.tenant_id = p_tenant and h.day > current_date - 90), '[]'::jsonb));
end;
$function$;

revoke all on function security.score_item(text, int, text, text, text, text, text, text),
  security.score_people_checks(uuid), security.score_activity_checks(uuid), security.score_setup_checks(uuid),
  security.score_compute(uuid), security.score_snapshot(uuid), security.score_snapshot_all(),
  public.security_score(uuid)
  from public, anon, authenticated;
grant execute on function public.security_score(uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------- schedule

-- Daily at 03:17 UTC. Guarded: only where pg_cron is installed and the job is not already there.
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    if not exists (select 1 from cron.job where jobname = 'security-score-daily') then
      perform cron.schedule('security-score-daily', '17 3 * * *', 'select security.score_snapshot_all()');
    end if;
  end if;
end $$;

notify pgrst, 'reload schema';
