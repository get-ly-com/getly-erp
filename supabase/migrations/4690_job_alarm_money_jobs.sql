-- 4690: the quiet-failure alarm (4660) now watches ten more per-company jobs.
--
-- Each of these loops over companies and catches errors one company at a time,
-- so cron shows "succeeded" even when every company fails. Logic is unchanged;
-- each now counts what worked and what failed and calls platform.note_job_run,
-- which tells the platform admins when more than 10% of a run fails.
--
--   subscription-billing-daily  billing.run_due_all             bills customers' subscriptions
--   recurring-invoices-auto     accounting.run_recurring_auto   sends recurring invoices
--   sale-plan-invoices          accounting.run_all_sale_invoices instalment invoices
--   ar-late-fees-monthly        accounting.late_fee_monthly_run late fees
--   rebate-monthly-accrual      accounting.rebate_monthly_run   rebate accruals
--   leave-accrual-monthly       hr.leave_accrual_run_all        leave balances
--   ar-promises-daily           accounting.coll_check_promises_all payment promises
--   crm-automations             crm.run_scheduled               CRM automations (hourly)
--   workforce-agents-daily      core.ai_run_due                 AI workforce
--   company-agents-daily        core.agents_run_due             company agents (procedure)

CREATE OR REPLACE FUNCTION billing.run_due_all()
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
declare t uuid; r json; out jsonb := '[]'; v_ok int := 0; v_failed int := 0; v_errors jsonb := '{}'::jsonb;
begin
  for t in
    select distinct tenant_id from billing.subscriptions
    where status in ('trial', 'active', 'past_due') and next_billing_date <= current_date
  loop
    begin
      r := billing.run_due(t, current_date, true);
      out := out || jsonb_build_object('tenant', t, 'result', r);
      v_ok := v_ok + 1;
    exception when others then
      out := out || jsonb_build_object('tenant', t, 'error', left(sqlerrm, 300));
      v_failed := v_failed + 1; v_errors := platform.job_error_add(v_errors, sqlerrm);
      raise log 'billing.run_due_all: tenant % failed: %', t, sqlerrm;
    end;
  end loop;
  perform platform.note_job_run('subscription-billing-daily', v_ok, v_failed, v_errors);
  return out;
end $function$;

CREATE OR REPLACE FUNCTION accounting.run_recurring_auto()
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE t uuid; v_made int := 0; v_failed int := 0; v_ok int := 0; v_errors jsonb := '{}'::jsonb;
BEGIN
  FOR t IN SELECT DISTINCT r.tenant_id FROM accounting.recurring_invoices r
      WHERE r.is_active AND r.auto_send AND NOT coalesce(demo.is_demo_tenant(r.tenant_id), false) LOOP
    BEGIN
      v_made := v_made + accounting.recurring_run_core(t, current_date, true);
      v_ok := v_ok + 1;
    EXCEPTION WHEN OTHERS THEN
      v_failed := v_failed + 1; v_errors := platform.job_error_add(v_errors, SQLERRM);
    END;
  END LOOP;
  PERFORM platform.note_job_run('recurring-invoices-auto', v_ok, v_failed, v_errors);
  RETURN jsonb_build_object('invoices', v_made, 'companies_failed', v_failed);
END $function$;

CREATE OR REPLACE FUNCTION accounting.run_all_sale_invoices()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE r record; p record; n int := 0; v_ok int := 0; v_failed int := 0; v_errors jsonb := '{}'::jsonb;
BEGIN
  FOR r IN SELECT DISTINCT tenant_id FROM accounting.sale_plans WHERE status = 'active' LOOP
    BEGIN
      n := n + accounting.run_sale_invoices_for(r.tenant_id);
      FOR p IN SELECT id FROM accounting.sale_plans WHERE tenant_id = r.tenant_id AND status = 'active' LOOP
        PERFORM accounting.sale_plan_sync(p.id);
      END LOOP;
      v_ok := v_ok + 1;
    EXCEPTION WHEN OTHERS THEN
      v_failed := v_failed + 1; v_errors := platform.job_error_add(v_errors, SQLERRM);
      RAISE WARNING 'sale invoices failed for %: %', r.tenant_id, SQLERRM;
    END;
  END LOOP;
  PERFORM platform.note_job_run('sale-plan-invoices', v_ok, v_failed, v_errors);
  RETURN n;
END $function$;

CREATE OR REPLACE FUNCTION accounting.late_fee_monthly_run()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE t UUID; n INT := 0; v_failed int := 0; v_errors jsonb := '{}'::jsonb;
BEGIN
  FOR t IN SELECT s.tenant_id FROM accounting.ar_settings s
           WHERE s.fee_enabled AND NOT coalesce(demo.is_demo_tenant(s.tenant_id), false) LOOP
    BEGIN
      PERFORM accounting.late_fee_run_core(t, current_date);
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      UPDATE accounting.ar_settings SET fee_last_error = left(SQLERRM, 500) WHERE tenant_id = t;
      v_failed := v_failed + 1; v_errors := platform.job_error_add(v_errors, SQLERRM);
    END;
  END LOOP;
  PERFORM platform.note_job_run('ar-late-fees-monthly', n, v_failed, v_errors);
  RETURN n;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.rebate_monthly_run()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  a RECORD;
  v_month_end DATE := (date_trunc('month', current_date) - interval '1 day')::date;
  v_date DATE;
  n INT := 0; v_failed int := 0; v_errors jsonb := '{}'::jsonb;
BEGIN
  FOR a IN SELECT g.id, g.period_end FROM accounting.rebate_agreements g
           WHERE g.status = 'active' AND g.auto_accrue AND g.period_start <= v_month_end LOOP
    v_date := least(v_month_end, a.period_end);
    CONTINUE WHEN EXISTS (SELECT 1 FROM accounting.rebate_accruals r WHERE r.agreement_id = a.id AND r.reversed_at IS NULL AND r.as_of >= v_date);
    BEGIN
      PERFORM accounting.rebate_accrue_core(a.id, v_date, true);
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      UPDATE accounting.rebate_agreements SET last_error = left(SQLERRM, 500) WHERE id = a.id;
      v_failed := v_failed + 1; v_errors := platform.job_error_add(v_errors, SQLERRM);
    END;
  END LOOP;
  PERFORM platform.note_job_run('rebate-monthly-accrual', n, v_failed, v_errors);
  RETURN n;
END;
$function$;

CREATE OR REPLACE FUNCTION hr.leave_accrual_run_all()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE t uuid; n int := 0; v_failed int := 0; v_errors jsonb := '{}'::jsonb;
BEGIN
  FOR t IN SELECT DISTINCT tenant_id FROM hr.leave_accrual_rules WHERE is_active LOOP
    BEGIN
      PERFORM hr.leave_accrual_post(t, (date_trunc('month', current_date) - interval '1 month')::date, false);
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      v_failed := v_failed + 1; v_errors := platform.job_error_add(v_errors, SQLERRM);
      RAISE WARNING 'leave accrual failed for %: %', t, SQLERRM;
    END;
  END LOOP;
  PERFORM platform.note_job_run('leave-accrual-monthly', n, v_failed, v_errors);
  RETURN n;
END $function$;

CREATE OR REPLACE FUNCTION accounting.coll_check_promises_all()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE t UUID; n INT := 0; v_ok int := 0; v_failed int := 0; v_errors jsonb := '{}'::jsonb;
BEGIN
  FOR t IN SELECT DISTINCT tenant_id FROM accounting.payment_promises WHERE status = 'open' LOOP
    BEGIN
      n := n + accounting.coll_check_promises(t);
      v_ok := v_ok + 1;
    EXCEPTION WHEN others THEN
      v_failed := v_failed + 1; v_errors := platform.job_error_add(v_errors, SQLERRM);
      RAISE WARNING 'Promise check for % failed: %', t, SQLERRM;
    END;
  END LOOP;
  PERFORM platform.note_job_run('ar-promises-daily', v_ok, v_failed, v_errors);
  RETURN n;
END $function$;

CREATE OR REPLACE FUNCTION crm.run_scheduled()
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  company UUID; v_ok int := 0; v_failed int := 0; v_errors jsonb := '{}'::jsonb;
BEGIN
  FOR company IN SELECT t.id FROM public.tenants t LOOP
    BEGIN
      PERFORM crm.run_tenant(company);
      v_ok := v_ok + 1;
    EXCEPTION WHEN others THEN
      v_failed := v_failed + 1; v_errors := platform.job_error_add(v_errors, SQLERRM);
      RAISE WARNING 'Automation failed for %: %', company, SQLERRM;
    END;
  END LOOP;

  DELETE FROM crm.notifications WHERE created_at < now() - interval '90 days';
  DELETE FROM crm.automation_runs WHERE created_at < now() - interval '1 year';
  PERFORM platform.note_job_run('crm-automations', v_ok, v_failed, v_errors);
END;
$function$;

CREATE OR REPLACE FUNCTION core.ai_run_due()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE w RECORD; n INT := 0; v_failed int := 0; v_errors jsonb := '{}'::jsonb;
BEGIN
  FOR w IN
    SELECT f.tenant_id, f.run_as FROM core.ai_workforce f
    WHERE f.scheduled AND f.run_as IS NOT NULL
      AND NOT coalesce(demo.is_demo_tenant(f.tenant_id), false)
      AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = f.tenant_id AND m.user_id = f.run_as AND m.role IN ('owner', 'admin'))
  LOOP
    BEGIN
      PERFORM set_config('request.jwt.claims', json_build_object('sub', w.run_as, 'role', 'authenticated', 'aal', 'aal2',
        'email', (SELECT email FROM auth.users WHERE id = w.run_as))::text, true);
      PERFORM core.ai_run_workforce(w.tenant_id, true, 'schedule');
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      v_failed := v_failed + 1; v_errors := platform.job_error_add(v_errors, SQLERRM);
      RAISE WARNING 'Workforce for % failed: %', w.tenant_id, SQLERRM;
    END;
  END LOOP;
  PERFORM set_config('request.jwt.claims', '', true);
  PERFORM platform.note_job_run('workforce-agents-daily', n, v_failed, v_errors);
  RETURN n;
END;
$function$;

CREATE OR REPLACE PROCEDURE core.agents_run_due()
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $procedure$
declare a record; v_ok int := 0; v_failed int := 0; v_errors jsonb := '{}'::jsonb;
begin
  if brain.platform_stopped() then return; end if;
  for a in select ca.id, ca.tenant_id from core.company_agents ca
             join core.company_agent_versions v on v.agent_id = ca.id and v.status = 'active'
             join public.tenants t on t.id = ca.tenant_id and t.is_active is not false
            where ca.status = 'active' and v.definition ->> 'schedule' = 'daily'
            order by ca.created_at loop
    begin
      perform core.agent_run_one(a.tenant_id, a.id, 'schedule');
      v_ok := v_ok + 1;
    exception when others then
      v_failed := v_failed + 1; v_errors := platform.job_error_add(v_errors, sqlerrm);
      raise warning 'company agent % did not run: %', a.id, sqlerrm;
    end;
    commit;
  end loop;
  perform platform.note_job_run('company-agents-daily', v_ok, v_failed, v_errors);
end;
$procedure$;
