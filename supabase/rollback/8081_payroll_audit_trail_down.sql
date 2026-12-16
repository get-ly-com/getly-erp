drop trigger if exists pal8081_pay_runs on hr.pay_runs;
drop trigger if exists pal8081_pay_lines on hr.pay_lines;
drop trigger if exists pal8081_compensation on hr.compensation;
drop trigger if exists pal8081_garnishments on hr.wage_garnishments;
do $$ begin
  if to_regclass('hr.payroll_profiles') is not null then execute 'drop trigger if exists pal8081_payroll_profiles on hr.payroll_profiles'; end if;
end $$;
drop function if exists hr.payroll_audit_trail(uuid, text, uuid, date, date);
drop function if exists hr.pal8081_trigger();
drop function if exists hr.pal8081_diff(jsonb, jsonb);
drop function if exists hr.pal8081_secret(text);
drop table if exists hr.payroll_audit_log;
