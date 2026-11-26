-- 1580: close cross-company gaps found by the live outsider test (2026-11-25). Applied to production.
-- 1) access.check let a signed-in person who is NOT in the company through when p_base_ok was true.
do $$
declare d text; g text := ' IF auth.uid() IS NOT NULL AND access.base_role(p_tenant, auth.uid()) IS NULL THEN RAISE EXCEPTION ''Not found'' USING ERRCODE = ''42501''; END IF; ';
begin
  select pg_get_functiondef('access.check(uuid,boolean,boolean,text)'::regprocedure) into d;
  if d !~ 'base_role\(p_tenant, auth\.uid\(\)\) IS NULL THEN RAISE' then
    d := regexp_replace(d, '(GET DIAGNOSTICS v_ctx = PG_CONTEXT;)', '\1' || g);
    if d !~ 'IS NULL THEN RAISE EXCEPTION ''Not found''' then raise exception 'access.check patch did not apply'; end if;
    execute d;
  end if;
end $$;

-- 2) internal helpers with no company check: only other database functions may call them.
do $$
declare r record;
begin
  for r in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where (n.nspname, p.proname) in (('field','trip_location_add'),('field','trip_stops_with_eta'),('public','switch_key_put'),('public','switch_key_get'),('public','switch_find_party'),('public','switch_find_item'),('scheduler','hotel_held'),('scheduler','hotel_free_at'),('scheduler','hotel_night_price'),('scheduler','hotel_loyalty_tier'),('accounting','feed_rule_for'),('grc','vuln_sla'),('hr','leave_year_start'),('hr','leave_year_of'),('hr','leave_year_label'),('hr','working_days'),('hr','leave_days'))
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', r.sig);
  end loop;
end $$;

-- 3) base currency: a signed-in person only gets it for their own company.
create or replace function accounting.base_currency(p_tenant uuid) returns text
language sql stable security definer set search_path = ''
as $$
  select coalesce((select s.base_currency from accounting.settings s where s.tenant_id = p_tenant
    and (auth.uid() is null or exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid()))), 'USD');
$$;
