-- Companies that were already running payroll before 9460
create temp table before_co (country text, t uuid, pack uuid, emp uuid);
do $$
declare c text; k uuid; e uuid; t uuid := (select id from public.tenants order by created_at limit 1);
begin
  foreach c in array array['MA','MY','NL','TR'] loop
    insert into hr.rule_packs (tenant_id, country, name, currency, params) values (t, c, 'zz before ' || c, 'USD', hr.rule_params_for(c)) returning id into k;
    insert into hr.employees (tenant_id, employee_number, first_name, last_name, start_date) values (t, 1899999990 + ascii(c) % 10 + length(c) + (random() * 1e6)::int, 'Before', c, '2026-01-01') returning id into e;
    insert into hr.payroll_profiles (employee_id, tenant_id, rule_pack_id, basic_monthly, is_national, tax_options) values (e, t, k, 15000, true, case when c = 'MA' then '{"dependants":3}'::jsonb else '{}' end);
    insert into before_co values (c, t, k, e);
  end loop;
end $$;
