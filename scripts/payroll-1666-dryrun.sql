-- 1666 dry run body (local or production). scripts/payroll-1666-dryrun.mjs splices the migration and the undo in
-- at the two marker lines below. Ends with RAISE EXCEPTION so nothing is kept.
-- Steps: md5 of functions + target data before; every payroll country x 5 salaries through hr.rule_calc (before);
-- 1666; same again (after); temp company per changed country through the real flow as its owner (aal2):
-- create_tenant -> install_country_pack -> add_rule_pack -> save_employee -> save_payroll_profile -> create_pay_run;
-- pay lines vs hand calculations from the cited official rates; sysadmin.payroll_tests(); undo; md5 again.

create temp table dr_md5 (phase text, obj text, m text);
create temp table dr_calc (phase text, country text, sal numeric, tax numeric, ee numeric, er numeric, net numeric);

create function pg_temp.dr_snap(p_phase text) returns void language sql as $f$
  insert into dr_md5
  select p_phase, p.oid::regprocedure::text, md5(pg_get_functiondef(p.oid)) from pg_proc p
    where p.oid in ('hr.rule_calc(uuid,uuid,date,date,text,numeric,numeric,numeric,numeric)'::regprocedure,
                    'hr.pack_payroll_params(text)'::regprocedure, 'hr.apply_rule_pack()'::regprocedure)
  union all select p_phase, 'pack ' || country, md5(pack::text) from accounting.country_packs
  union all select p_phase, 'tax ' || country, md5(params::text || tax_year || checked_on) from hr.income_tax_tables
  union all select p_phase, 'tax rows', count(*)::text from hr.income_tax_tables
  union all select p_phase, 'pack changes', (xpath('/row/c/text()', query_to_xml(case when to_regclass('core.country_pack_changes') is null then 'select 0 c' else 'select count(*) c from core.country_pack_changes' end, false, true, '')))[1]::text
$f$;

create function pg_temp.dr_calc(p_phase text) returns void language plpgsql as $f$
declare
  t uuid := (select id from public.tenants order by created_at limit 1);
  c text; s numeric; v_pack uuid; v_emp uuid; r jsonb; n int := 0;
begin
  for c in select x from (select unnest(array['SA','AE','GB','US']) x union select country from accounting.country_packs) z order by 1 loop
    continue when hr.rule_params_for(c) is null;
    for s in select unnest(array[1800, 2000, 2500, 3000, 4000, 4685, 5000, 6000, 8000, 9000, 10000, 12000, 15000, 50000, 250000, 350000, 700000, 1000000]::numeric[]) loop
      n := n + 1;
      insert into hr.rule_packs (tenant_id, country, name, currency, params)
        values (t, c, 'zz 1666 ' || p_phase || ' ' || c || ' ' || s, 'USD', hr.rule_params_for(c)) returning id into v_pack;
      insert into hr.employees (tenant_id, employee_number, first_name, last_name, start_date)
        values (t, 1900000000 + n + case when p_phase = 'after' then 50000 else 0 end, 'DR', c || ' ' || s, '2020-01-01') returning id into v_emp;
      insert into hr.payroll_profiles (employee_id, tenant_id, rule_pack_id, basic_monthly, is_national, tax_options)
        values (v_emp, t, v_pack, s, true, '{}'::jsonb);
      r := hr.rule_calc(t, v_emp, '2026-11-01', '2026-11-30', 'salary', null, null, 0, 0);
      insert into dr_calc values (p_phase, c, s, (r->>'income_tax')::numeric, (r->>'employee_contributions')::numeric,
        (r->>'employer_contributions')::numeric, (r->>'gross')::numeric - (r->>'income_tax')::numeric - (r->>'employee_contributions')::numeric);
    end loop;
  end loop;
end $f$;

select pg_temp.dr_snap('before');
select pg_temp.dr_calc('before');

-- @@MIGRATION@@

select pg_temp.dr_calc('after');

-- real flow, one temp company per changed country, as a real owner with two-step sign-in
create temp table dr_flow (country text, sal numeric, gross numeric, tax numeric, ee numeric, er numeric, net numeric, note text);
do $t$
declare
  owner uuid := gen_random_uuid();  -- temporary owner (rolled back with everything else)
  c text; s numeric; t uuid; rp jsonb; e jsonb; emp uuid; run jsonb;
  sals jsonb := '{"BR":[6000,9000,15000],"MY":[4000,6000,15000],"DE":[2500,4000,10000],"CA":[4000,6000,12000],
                  "FR":[2000,3000,6000],"IT":[1800,2500,5000],"JP":[250000,350000,700000]}';
begin
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
    values ('00000000-0000-0000-0000-000000000000', owner, 'authenticated', 'authenticated', 'dryrun1666.' || left(owner::text, 8) || '@example.invalid', '', now(),
      '{"provider":"email","providers":["email"]}', '{"full_name":"Dry run 1666"}', now(), now());
  for c in select jsonb_object_keys(sals) loop
    perform set_config('request.jwt.claims', json_build_object('sub', owner, 'role', 'authenticated', 'aal', 'aal2')::text, true);
    perform set_config('request.jwt.claim.sub', owner::text, true);
    set local role authenticated;
    t := (public.create_tenant('zz 1666 dry run ' || c)).id;
    perform accounting.install_country_pack(t, c);
    rp := hr.add_rule_pack(t, c);
    for s in select (jsonb_array_elements_text(sals->c))::numeric loop
      e := hr.save_employee(t, null, jsonb_build_object('first_name', 'Dry', 'last_name', c || ' ' || s, 'job_title', 'Staff',
             'employment_type', 'full_time', 'pay_type', 'salary', 'pay_amount', s * 12, 'start_date', '2020-01-01', 'hours_per_week', 40));
      emp := coalesce((e->>'id')::uuid, (select id from hr.employees where tenant_id = t and last_name = c || ' ' || s));
      perform hr.save_payroll_profile(t, emp, jsonb_build_object('rule_pack_id', rp->>'id', 'basic_monthly', s, 'is_national', true));
    end loop;
    run := to_jsonb(hr.create_pay_run(t, date '2026-11-01', date '2026-11-28'));
    reset role;
    insert into dr_flow select c, (regexp_match(e2.last_name, '([0-9.]+)$'))[1]::numeric, l.gross, l.income_tax, l.employee_contributions, l.employer_contributions, l.net,
        (select string_agg(i.label || ' ' || i.amount, '; ' order by i.label) from hr.pay_line_items i where i.run_id = l.run_id and i.employee_id = l.employee_id and i.kind = 'info')
      from hr.pay_lines l join hr.pay_runs r on r.id = l.run_id join hr.employees e2 on e2.id = l.employee_id
      where r.tenant_id = t and e2.first_name = 'Dry';
  end loop;
end $t$;

create temp table dr_tests as select sysadmin.payroll_tests() r;

-- @@ROLLBACK@@

select pg_temp.dr_snap('undone');

do $r$
declare
  hand jsonb := '[
    ["BR",6000,385.11,641.51,1680.00],["BR",9000,1294.55,988.09,2520.00],["BR",15000,2944.55,988.09,4200.00],
    ["MY",4000,15.83,468.00,598.00],["MY",6000,204.29,702.00,837.00],["MY",15000,2171.88,1692.00,1917.00],
    ["DE",2500,0,528.75,528.75],["DE",4000,0,846.00,846.00],["DE",10000,0,1508.92,1508.92],
    ["CA",4000,0,285.85,311.93],["CA",6000,0,433.24,470.67],["CA",12000,0,480.80,518.23],
    ["FR",2000,0,416.81,720.60],["FR",3000,0,625.21,1080.90],["FR",6000,0,1229.48,2161.80],
    ["IT",1800,0,165.42,568.44],["IT",2500,0,229.75,789.50],["IT",5000,0,462.65,1579.00],
    ["JP",250000,4810,36750,38500],["JP",350000,7860,51450,53900],["JP",700000,45610,98325,103225]]';
  res jsonb := '{}';
begin
  res := res || jsonb_build_object('hand_vs_flow', (select jsonb_agg(jsonb_build_object('c', h->>0, 'sal', (h->>1)::numeric,
      'tax', f.tax, 'tax_hand', (h->>2)::numeric, 'ee', f.ee, 'ee_hand', (h->>3)::numeric, 'er', f.er, 'er_hand', (h->>4)::numeric,
      'before', (select jsonb_build_array(b.tax, b.ee, b.er) from dr_calc b where b.phase = 'before' and b.country = h->>0 and b.sal = (h->>1)::numeric),
      'ok', f.tax is not null
        and abs(f.tax - (h->>2)::numeric) <= greatest(0.01 * (h->>2)::numeric, 0.05)
        and abs(f.ee - (h->>3)::numeric) <= greatest(0.01 * (h->>3)::numeric, 0.05)
        and abs(f.er - (h->>4)::numeric) <= greatest(0.01 * (h->>4)::numeric, 0.05),
      'info', f.note) order by h->>0, (h->>1)::numeric)
    from jsonb_array_elements(hand) h left join dr_flow f on f.country = h->>0 and f.sal = (h->>1)::numeric));
  res := res || jsonb_build_object('flow_rows', (select count(*) from dr_flow));
  res := res || jsonb_build_object('countries_computed', (select count(distinct country) from dr_calc where phase = 'before'),
    'calcs_per_phase', (select count(*) from dr_calc where phase = 'before'));
  res := res || jsonb_build_object('changed', (select jsonb_object_agg(country, n) from (select a.country, count(*) n from dr_calc a join dr_calc b
      on b.phase = 'before' and b.country = a.country and b.sal = a.sal where a.phase = 'after'
      and (a.tax, a.ee, a.er, a.net) is distinct from (b.tax, b.ee, b.er, b.net) group by a.country) q));
  res := res || jsonb_build_object('unchanged_countries_diff', (select count(*) from dr_calc a join dr_calc b
      on b.phase = 'before' and b.country = a.country and b.sal = a.sal where a.phase = 'after'
      and a.country not in ('BR','MY','DE','CA','FR','IT','JP')
      and (a.tax, a.ee, a.er, a.net) is distinct from (b.tax, b.ee, b.er, b.net)));
  res := res || jsonb_build_object('br_my_changes', (select jsonb_agg(jsonb_build_array(a.country, a.sal, b.tax, a.tax, b.ee, a.ee, b.er, a.er) order by a.country, a.sal)
      from dr_calc a join dr_calc b on b.phase = 'before' and b.country = a.country and b.sal = a.sal
      where a.phase = 'after' and a.country in ('BR','MY') and (a.tax, a.ee, a.er) is distinct from (b.tax, b.ee, b.er)));
  res := res || jsonb_build_object('payroll_tests', (select r - 'failures' || jsonb_build_object('failures', r->'failures') from dr_tests));
  res := res || jsonb_build_object('undo_md5_diffs', (select count(*) from dr_md5 a full join dr_md5 b on b.obj = a.obj and b.phase = 'undone'
      where a.phase = 'before' and a.m is distinct from b.m),
    'md5_before', (select jsonb_object_agg(obj, m) from dr_md5 where phase = 'before' and obj like 'hr.%'),
    'md5_undone', (select jsonb_object_agg(obj, m) from dr_md5 where phase = 'undone' and obj like 'hr.%'));
  raise exception 'DRYRUN %', res;
end $r$;
