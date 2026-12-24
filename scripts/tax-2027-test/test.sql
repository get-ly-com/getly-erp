-- Expected amounts are from the official source named, or worked by hand from the official figures. Never from ErpJoy.
create function pg_temp.near(label text, got numeric, want numeric, tol numeric) returns text language sql as $$
  select case when abs(got - want) <= tol then 'ok  ' else 'FAILED: ' end || label || ' = ' || coalesce(got::text, 'nothing') || ' (' || want || ')' $$;
create function pg_temp.slip(c text, sal numeric, opts jsonb, d date, code text) returns numeric language plpgsql as $$
declare t uuid := (select id from public.tenants order by created_at limit 1); k uuid; e uuid; r jsonb;
begin
  insert into hr.rule_packs (tenant_id, country, name, currency, params) values (t, c, 'zz ' || gen_random_uuid(), 'USD', hr.rule_params_for(c)) returning id into k;
  insert into hr.employees (tenant_id, employee_number, first_name, last_name, start_date) values (t, 1900000000 + (random() * 9e7)::int, 'Tax', 'Test', date_trunc('year', d)) returning id into e;
  insert into hr.payroll_profiles (employee_id, tenant_id, rule_pack_id, basic_monthly, is_national, tax_options) values (e, t, k, sal, true, opts);
  r := hr.rule_calc(t, e, d, (d + interval '1 month - 1 day')::date, 'salary', null, null, 0, 0);
  return (select coalesce(sum((i->>'amount')::numeric), 0) from jsonb_array_elements(r->'items') i where i->>'code' = slip.code);
end $$;

select case when count(*) = 4 then 'ok  ' else 'FAILED: ' end || count(*) || ' of 4 tables waiting for 1 January 2027' from hr.income_tax_next where country in ('MA','MY','NL','TR') and valid_from = '2027-01-01' and valid_to = '2027-12-31';
select case when count(*) = 2 then 'ok  ' else 'FAILED: ' end || 'Malaysia and Turkey say what is still to confirm' from hr.income_tax_next where country in ('MY','TR') and pending is not null;
select case when count(*) = 4 then 'ok  ' else 'FAILED: ' end || 'the 2026 tables are still the ones in use' from hr.income_tax_tables where country in ('MA','MY','NL','TR') and valid_to = '2026-12-31';
select pg_temp.near('MA 2026, 10,000 a month, 3 dependants at 600 each', pg_temp.slip('MA', 10000, '{"dependants":3}', '2026-11-01', 'income_tax'), 451.56, 0.02);
select case when (sysadmin.payroll_tests()->>'ok')::boolean and (sysadmin.official_checks()->>'ok')::boolean and (sysadmin.rule_checks()->>'ok')::boolean then 'ok  ' else 'FAILED: ' end || 'release checks pass today ' || (sysadmin.payroll_tests()->'failures')::text;

create temp table ma_dec as select (hr.rule_calc(t, emp, '2026-12-01', '2026-12-31', 'salary', null, null, 0, 0)->>'income_tax')::numeric tax from before_co where country = 'MA';
select pg_temp.near('MA company from before the change, December, 3 dependants', tax, 1918.35, 0.02) from ma_dec;

-- a Malaysian company that is running payroll when the year changes
create temp table old_pack as with k as (insert into hr.rule_packs (tenant_id, country, name, currency, params)
  select (select id from public.tenants order by created_at limit 1), 'MY', 'zz year change', 'MYR', hr.rule_params_for('MY') returning id, tenant_id), e as (
  insert into hr.employees (tenant_id, employee_number, first_name, last_name, start_date) select tenant_id, 1999999999, 'Year', 'Change', '2026-01-01' from k returning id, tenant_id)
  select k.id pack, e.id emp, k.tenant_id t from k, e;
insert into hr.payroll_profiles (employee_id, tenant_id, rule_pack_id, basic_monthly, is_national, tax_options) select emp, t, pack, 9000, true, '{"spouse_not_working":true}' from old_pack;
create temp table dec_before as select (hr.rule_calc(t, emp, '2026-12-01', '2026-12-31', 'salary', null, null, 0, 0)->>'income_tax')::numeric tax from old_pack;

select 'moved: ' || jsonb_array_length(hr.promote_tax_tables('2027-01-01'));
select pg_temp.near('MY December 2026 payslip run after New Year is unchanged', (hr.rule_calc(t, emp, '2026-12-01', '2026-12-31', 'salary', null, null, 0, 0)->>'income_tax')::numeric, (select tax from dec_before), 0) from old_pack;
select case when params_from = '2027-01-01' and params #>> '{income_tax,allowance}' = '12000' then 'ok  ' else 'FAILED: ' end || 'the company moved to the 2027 rules' from hr.rule_packs where id = (select pack from old_pack);
select 'release checks on 1 January: ' || case when (r->>'ok')::boolean then 'ok  ' || (r->>'passed') else 'FAILED: ' || (r->'failures')::text end from (select sysadmin.payroll_tests() r) x;

select case when count(*) = 4 then 'ok  ' else 'FAILED: ' end || count(*) || ' of 4 companies from before the change moved to 2027' from hr.rule_packs where id in (select pack from before_co) and params_from = '2027-01-01';
select pg_temp.near('MA company from before the change, January, 3 dependants', (hr.rule_calc(t, emp, '2027-01-01', '2027-01-31', 'salary', null, null, 0, 0)->>'income_tax')::numeric, 1393.35, 0.02) from before_co where country = 'MA';
select pg_temp.near('and its December payslip run late', (hr.rule_calc(t, emp, '2026-12-01', '2026-12-31', 'salary', null, null, 0, 0)->>'income_tax')::numeric, 1918.35, 0.02) from before_co where country = 'MA';
select case when count(*) = 2 then 'ok  ' else 'FAILED: ' end || 'Malaysia and Turkey still show as unconfirmed after the switch' from jsonb_array_elements(sysadmin.tax_table_status(60)) x where x->>'country' in ('MY','TR') and x->>'state' = 'pending' and x->>'pending' is not null;

-- NL: Belastingdienst white monthly table, January 2027. It rounds each part to whole euros a year, so up to 0.25 a month apart.
select pg_temp.near('NL ' || w || case when nc then ' without credit' else '' end, pg_temp.slip('NL', w, jsonb_build_object('no_tax_credit', nc), '2027-01-01', 'income_tax'), want, 0.25)
  from (values (1665.00, false, 56.83), (1665.00, true, 596.67), (2502.00, false, 178.00), (3001.50, false, 374.58), (4167.00, false, 879.33), (4167.00, true, 1512.75), (6003.00, false, 1813.33), (8334.00, false, 3081.25), (8334.00, true, 3280.58)) v(w, nc, want);
-- MA: amounts published 16 December 2026 (whole MAD), and by hand from the law (BO 7568 bis)
select pg_temp.near('MA ' || w, pg_temp.slip('MA', w, '{}', '2027-01-01', 'income_tax'), want, tol)
  from (values (8000, 0, 0), (9000, 61, 0.5), (10000, 159, 0.5), (12000, 571, 0.5), (15000, 1568.35, 0.02), (60000, 17736.32, 0.02)) v(w, want, tol);
select pg_temp.near('MA 15,000 with 3 dependants at 700', pg_temp.slip('MA', 15000, '{"dependants":3}', '2027-01-01', 'income_tax'), 1393.35, 0.02);
-- MY: LHDN specification 2027, January example (EPF relief 4,000, no SOCSO relief): 95.00. Other bands by hand from its Table 1.
select pg_temp.near('MY LHDN example, January', round((hr.generic_income_tax(hr.apply_tax_options('MY', params - 'social_caps', '{"children":3}') || '{"_social":{"EPF":7260}}', 66000)->>'tax')::numeric / 12, 2), 95.00, 0.01) from hr.income_tax_tables where country = 'MY';
select pg_temp.near('MY tax on taxable ' || a, hr.bracket_tax(params->'brackets', a), want, 0) from hr.income_tax_tables, (values (20000, 150), (35000, 600), (50000, 1500), (70000, 3700), (100000, 9100), (150000, 21100), (400000, 83600), (600000, 135600), (1000000, 247600), (1100000, 277600)) v(a, want) where country = 'MY';
select pg_temp.near('MY 30,000 a month', pg_temp.slip('MY', 30000, '{}', '2027-01-01', 'income_tax'), 5792.71, 0.05);
-- TR: by hand, SGK 15% up to 386,694, exemption on 36,521.10 net
select pg_temp.near('TR ' || w || ' in month ' || extract(month from d), pg_temp.slip('TR', w, '{}', d::date, 'income_tax'), want, 0.02)
  from (values (42966, '2027-01-01', 0), (42966, '2027-07-01', 0), (42966, '2027-12-01', 0), (100000, '2027-01-01', 7271.83), (100000, '2027-11-01', 15645.78), (500000, '2027-11-01', 147394.35)) v(w, d0, want), lateral (select d0::date d) z;
select pg_temp.near('TR employee SGK on 500,000 (ceiling 386,694)', pg_temp.slip('TR', 500000, '{}', '2027-01-01', 'si_1'), 58004.10, 0.01);
