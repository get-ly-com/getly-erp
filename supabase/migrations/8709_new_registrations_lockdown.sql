-- 8709: lock down the new-registrations engine (8707).
-- Security review 2026-12-20, finding 5: 8707 made four tables, three views and three functions in cold_email
-- with no row-level security, no grants and no fixed search_path. They hold founder names and emails.
--
-- After this:
--   * The tables have RLS on and no policies, and anon/authenticated get nothing on the tables, views or functions.
--   * The views run with the caller's rights (security_invoker), so they cannot be used to read past RLS.
--   * The functions are SECURITY DEFINER with search_path fixed, run only by the registration-detector's own key
--     (SERVER_KEY_REGISTRATIONS, service 'registrations') through public.svc_call. No service-role key (migration 3214).
-- Safe to run more than once.

-- Tables: RLS on, no policies, nothing granted to app roles
do $$
declare t text;
begin
  foreach t in array array['new_registrations', 'registration_email_templates', 'registration_sources', 'registration_daily_stats'] loop
    if to_regclass('cold_email.' || t) is not null then
      execute format('alter table cold_email.%I enable row level security', t);
      execute format('revoke all on cold_email.%I from public, anon, authenticated', t);
    end if;
  end loop;
end $$;

-- Views: caller's rights, nothing granted to app roles
do $$
declare v text;
begin
  foreach v in array array['v_registration_metrics', 'v_registration_by_country', 'v_registration_by_industry'] loop
    if to_regclass('cold_email.' || v) is not null then
      execute format('alter view cold_email.%I set (security_invoker = true)', v);
      execute format('revoke all on cold_email.%I from public, anon, authenticated', v);
    end if;
  end loop;
end $$;

-- 8707's functions: fixed search_path, definer rights, callable only through svc_call
alter function cold_email.store_new_registration(text, text, text, text, text, text, text, date, text, text, numeric)
  security definer set search_path = cold_email, pg_temp;
alter function cold_email.on_registration_email_event(uuid, text, text)
  security definer set search_path = cold_email, pg_temp;
alter function cold_email.update_registration_status()
  set search_path = cold_email, pg_temp;

-- Active sources for the detector (replaces its direct table read)
create or replace function cold_email.registration_sources_active()
returns jsonb
language sql stable security definer set search_path = cold_email, pg_temp
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s.id, 'source_name', s.source_name, 'country_codes', s.country_codes,
    'poll_interval_minutes', s.poll_interval_minutes, 'batch_size', s.batch_size,
    'field_mapping', s.field_mapping, 'filter_rules', s.filter_rules
  )), '[]'::jsonb)
  from cold_email.registration_sources s
  where s.status = 'active'
$$;

-- Record a sent email (replaces the detector's direct table update)
create or replace function cold_email.mark_registration_email_sent(p_registration_id uuid, p_email_id text, p_subject text)
returns void
language plpgsql security definer set search_path = cold_email, pg_temp
as $$
begin
  update cold_email.new_registrations
  set email_id = left(p_email_id, 200),
      email_sent_at = now(),
      email_status = 'sent',
      email_subject = left(p_subject, 300),
      updated_at = now()
  where id = p_registration_id;
end;
$$;

-- Nobody but the definer path runs these directly
revoke all on function cold_email.store_new_registration(text, text, text, text, text, text, text, date, text, text, numeric) from public, anon, authenticated;
revoke all on function cold_email.on_registration_email_event(uuid, text, text) from public, anon, authenticated;
revoke all on function cold_email.update_registration_status() from public, anon, authenticated;
revoke all on function cold_email.registration_sources_active() from public, anon, authenticated;
revoke all on function cold_email.mark_registration_email_sent(uuid, text, text) from public, anon, authenticated;

-- Let the detector's key run exactly these four through public.svc_call
do $$
begin
  if to_regclass('sysadmin.server_key_functions') is not null then
    insert into sysadmin.server_key_functions (service, fn)
    select 'registrations', f from unnest(array[
      'cold_email.registration_sources_active', 'cold_email.store_new_registration',
      'cold_email.mark_registration_email_sent', 'cold_email.on_registration_email_event'
    ]) f
    where not exists (select 1 from sysadmin.server_key_functions k where k.service = 'registrations' and k.fn = f);
  else
    raise warning '8709: sysadmin.server_key_functions not found; the registration detector cannot reach the database';
  end if;
end $$;
