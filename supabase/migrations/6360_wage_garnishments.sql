-- Wage garnishment management (394-item gap register, Payroll Management, MEDIUM).
--
-- WHAT THIS CATCHES UP: hr.wage_garnishments, hr.wage_garnishment_holds and the hr.garnishment_save /
-- garnishments_overview / garnishment_set_status / garnishment_preview / garnishment_record /
-- wg8080_compute functions already exist and are LIVE in production, but none of those migration
-- files ever made it into this repository, so a fresh database built from this repo's migrations
-- would not have them. Every statement below is written IF NOT EXISTS / CREATE OR REPLACE so running
-- this against the live database is a safe no-op, and running it against a fresh database recreates
-- exactly what is already live. Column shapes, constraints and function bodies were read back from
-- the live database (pg_get_functiondef / pg_get_constraintdef) and are reproduced as-is; nothing
-- here was re-invented.
--
-- WHAT IT DOES: one garnishment order per employee (child_support/tax_levy/student_loan/court_order/
-- other), with a payee, a fixed amount or a percent of take-home pay, an optional protected minimum
-- net (a simple configurable cap, not full 50-state law), an optional total amount owed, a priority
-- (1-99, lower runs first) and a start/end date. hr.wg8080_compute walks a pay run's employees,
-- orders each one's active orders by priority then creation date, and for each order: works out the
-- fixed amount or the percent of what is left of take-home pay, caps it at the balance still owed
-- (total_owed minus what has already been held for that order), caps it again so the protected net
-- is never touched, then deducts the result from what is left before moving to the next order for
-- that employee. hr.garnishment_record turns an approved/paid run's computed amounts into
-- hr.wage_garnishment_holds rows (the running total paid toward each order) and marks an order "done"
-- once its total is satisfied. hr.garnishment_preview exposes the same computation read-only, for
-- showing the deduction before a run is approved.
--
-- RLS: exactly like payroll.tax_filings (migration 6356), both tables have RLS enabled with only a
-- SELECT policy, gated by hr.can_run_payroll (owner/admin always; accountant only when
-- hr.settings.accountants_run_payroll is on). Every write goes through a SECURITY DEFINER function
-- that calls hr.require_payroll itself, so there is deliberately no INSERT/UPDATE/DELETE policy and
-- no viewer access: a garnishment order is pay-shaped data, same as a tax filing or a pay run.
--
-- NOT APPLIED. Read-only review of the live database; this file has not been run anywhere.

CREATE TABLE IF NOT EXISTS hr.wage_garnishments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  employee_id UUID NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  kind TEXT NOT NULL DEFAULT 'court_order'
    CHECK (kind IN ('court_order', 'child_support', 'tax_levy', 'student_loan', 'other')),
  reference TEXT CHECK (length(reference) <= 100),
  payee TEXT NOT NULL CHECK (length(payee) >= 1 AND length(payee) <= 200),
  method TEXT NOT NULL DEFAULT 'fixed' CHECK (method IN ('fixed', 'percent')),
  amount NUMERIC NOT NULL DEFAULT 0 CHECK (amount >= 0 AND amount < 10000000000),
  percent NUMERIC NOT NULL DEFAULT 0 CHECK (percent >= 0 AND percent <= 100),
  protected_net NUMERIC NOT NULL DEFAULT 0 CHECK (protected_net >= 0 AND protected_net < 10000000000),
  total_owed NUMERIC CHECK (total_owed IS NULL OR (total_owed > 0 AND total_owed < 1000000000000)),
  priority INTEGER NOT NULL DEFAULT 1 CHECK (priority >= 1 AND priority <= 99),
  start_date DATE NOT NULL DEFAULT CURRENT_DATE,
  end_date DATE,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'paused', 'done', 'cancelled')),
  notes TEXT CHECK (length(notes) <= 2000),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT wage_garnishments_check CHECK (end_date IS NULL OR end_date >= start_date),
  CONSTRAINT wage_garnishments_check1 CHECK (
    (method = 'fixed' AND amount > 0) OR (method = 'percent' AND percent > 0)
  )
);

CREATE INDEX IF NOT EXISTS wage_garnishments_tenant_idx ON hr.wage_garnishments (tenant_id, employee_id);

CREATE TABLE IF NOT EXISTS hr.wage_garnishment_holds (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  garnishment_id UUID NOT NULL REFERENCES hr.wage_garnishments(id) ON DELETE CASCADE,
  run_id UUID NOT NULL REFERENCES hr.pay_runs(id) ON DELETE CASCADE,
  amount NUMERIC NOT NULL CHECK (amount > 0),
  reason TEXT,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (garnishment_id, run_id)
);

CREATE INDEX IF NOT EXISTS wage_garnishment_holds_tenant_idx ON hr.wage_garnishment_holds (tenant_id, run_id);

ALTER TABLE hr.wage_garnishments ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.wage_garnishment_holds ENABLE ROW LEVEL SECURITY;

GRANT SELECT ON hr.wage_garnishments TO authenticated;
GRANT SELECT ON hr.wage_garnishment_holds TO authenticated;

DROP POLICY IF EXISTS wg_read ON hr.wage_garnishments;
CREATE POLICY wg_read ON hr.wage_garnishments FOR SELECT TO authenticated
  USING (
    EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = wage_garnishments.tenant_id AND m.user_id = auth.uid())
    AND hr.can_run_payroll(tenant_id)
  );

DROP POLICY IF EXISTS wgh_read ON hr.wage_garnishment_holds;
CREATE POLICY wgh_read ON hr.wage_garnishment_holds FOR SELECT TO authenticated
  USING (
    EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = wage_garnishment_holds.tenant_id AND m.user_id = auth.uid())
    AND hr.can_run_payroll(tenant_id)
  );

-- ---------------------------------------------------------------------------------------------
-- Functions already live (reproduced verbatim from pg_get_functiondef); CREATE OR REPLACE is a
-- no-op against the live database. wg8080_compute is an internal helper the other functions call;
-- it is not granted to authenticated, same as live.
-- ---------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION hr.wg8080_compute(p_tenant uuid, p_run uuid)
 RETURNS TABLE(garnishment_id uuid, employee_id uuid, name text, payee text, kind text, take_home numeric, amount numeric, already_recorded boolean, why text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
#variable_conflict use_column
declare r record; v_left numeric; v_emp uuid; v_want numeric; v_bal numeric; v_room numeric; v_take numeric; v_why text;
        v_run hr.pay_runs;
begin
  select * into v_run from hr.pay_runs x where x.id = p_run and x.tenant_id = p_tenant;
  if not found then raise exception 'Pay run not found'; end if;
  v_emp := null;
  for r in
    select g.*, l.net as line_net, btrim(e.first_name || ' ' || coalesce(e.last_name, '')) as nm,
           coalesce((select sum(h.amount) from hr.wage_garnishment_holds h where h.garnishment_id = g.id and h.run_id <> p_run), 0) as held,
           (select h.amount from hr.wage_garnishment_holds h where h.garnishment_id = g.id and h.run_id = p_run) as this_run
      from hr.wage_garnishments g
      join hr.pay_lines l on l.run_id = p_run and l.employee_id = g.employee_id and l.tenant_id = p_tenant
      join hr.employees e on e.id = g.employee_id
     where g.tenant_id = p_tenant and g.status = 'active'
       and g.start_date <= v_run.period_end and (g.end_date is null or g.end_date >= v_run.period_start)
     order by g.employee_id, g.priority, g.created_at
  loop
    if v_emp is distinct from r.employee_id then v_emp := r.employee_id; v_left := coalesce(r.line_net, 0); end if;
    if r.method = 'fixed' then
      v_want := r.amount; v_why := format('Fixed order of %s.', to_char(r.amount, 'FM999,999,990.00'));
    else
      v_want := round(v_left * r.percent / 100, 2);
      v_why := format('%s%% of take-home %s.', r.percent, to_char(v_left, 'FM999,999,990.00'));
    end if;
    v_take := v_want;
    if r.total_owed is not null then
      v_bal := greatest(r.total_owed - r.held, 0);
      if v_take > v_bal then v_take := v_bal; v_why := v_why || format(' Capped at the %s still owed.', to_char(v_bal, 'FM999,999,990.00')); end if;
    end if;
    v_room := greatest(v_left - r.protected_net, 0);
    if v_take > v_room then
      v_take := v_room;
      v_why := v_why || format(' Cut so the person keeps the protected %s.', to_char(r.protected_net, 'FM999,999,990.00'));
    end if;
    v_take := round(greatest(v_take, 0), 2);
    garnishment_id := r.id; employee_id := r.employee_id; name := r.nm; payee := r.payee; kind := r.kind;
    take_home := v_left; amount := v_take; already_recorded := r.this_run is not null; why := v_why;
    return next;
    v_left := v_left - v_take;
  end loop;
end $function$;

CREATE OR REPLACE FUNCTION hr.garnishment_save(p_tenant uuid, p_data jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_id uuid := nullif(p_data->>'id', '')::uuid; v_emp uuid := nullif(p_data->>'employee_id', '')::uuid;
begin
  perform hr.require_payroll(p_tenant);
  if v_emp is null or not exists (select 1 from hr.employees e where e.id = v_emp and e.tenant_id = p_tenant) then
    raise exception 'Choose a person';
  end if;
  if v_id is null then
    insert into hr.wage_garnishments (tenant_id, employee_id, kind, reference, payee, method, amount, percent, protected_net,
                                      total_owed, priority, start_date, end_date, notes, created_by)
    values (p_tenant, v_emp, coalesce(nullif(p_data->>'kind', ''), 'court_order'), nullif(btrim(p_data->>'reference'), ''),
            btrim(coalesce(p_data->>'payee', '')), coalesce(nullif(p_data->>'method', ''), 'fixed'),
            coalesce(nullif(p_data->>'amount', '')::numeric, 0), coalesce(nullif(p_data->>'percent', '')::numeric, 0),
            coalesce(nullif(p_data->>'protected_net', '')::numeric, 0), nullif(p_data->>'total_owed', '')::numeric,
            coalesce(nullif(p_data->>'priority', '')::int, 1), coalesce(nullif(p_data->>'start_date', '')::date, current_date),
            nullif(p_data->>'end_date', '')::date, nullif(btrim(p_data->>'notes'), ''), auth.uid())
    returning id into v_id;
  else
    update hr.wage_garnishments g set employee_id = v_emp, kind = coalesce(nullif(p_data->>'kind', ''), g.kind),
      reference = nullif(btrim(p_data->>'reference'), ''), payee = btrim(coalesce(p_data->>'payee', '')),
      method = coalesce(nullif(p_data->>'method', ''), g.method), amount = coalesce(nullif(p_data->>'amount', '')::numeric, 0),
      percent = coalesce(nullif(p_data->>'percent', '')::numeric, 0), protected_net = coalesce(nullif(p_data->>'protected_net', '')::numeric, 0),
      total_owed = nullif(p_data->>'total_owed', '')::numeric, priority = coalesce(nullif(p_data->>'priority', '')::int, 1),
      start_date = coalesce(nullif(p_data->>'start_date', '')::date, g.start_date), end_date = nullif(p_data->>'end_date', '')::date,
      notes = nullif(btrim(p_data->>'notes'), ''), updated_at = now()
     where g.id = v_id and g.tenant_id = p_tenant;
    if not found then raise exception 'Order not found'; end if;
  end if;
  return v_id;
end $function$;

CREATE OR REPLACE FUNCTION hr.garnishment_set_status(p_tenant uuid, p_id uuid, p_status text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  perform hr.require_payroll(p_tenant);
  if p_status not in ('active', 'paused', 'done', 'cancelled') then raise exception 'Unknown status'; end if;
  update hr.wage_garnishments set status = p_status, updated_at = now() where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Order not found'; end if;
end $function$;

CREATE OR REPLACE FUNCTION hr.garnishments_overview(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  perform hr.require_payroll(p_tenant);
  return jsonb_build_object(
    'orders', coalesce((select jsonb_agg(jsonb_build_object(
        'id', g.id, 'employee_id', g.employee_id, 'name', btrim(e.first_name || ' ' || coalesce(e.last_name, '')),
        'kind', g.kind, 'reference', g.reference, 'payee', g.payee, 'method', g.method, 'amount', g.amount, 'percent', g.percent,
        'protected_net', g.protected_net, 'total_owed', g.total_owed, 'priority', g.priority, 'start_date', g.start_date,
        'end_date', g.end_date, 'status', g.status, 'notes', g.notes,
        'held', coalesce((select sum(h.amount) from hr.wage_garnishment_holds h where h.garnishment_id = g.id), 0))
        order by g.status, e.first_name, g.priority)
      from hr.wage_garnishments g join hr.employees e on e.id = g.employee_id where g.tenant_id = p_tenant), '[]'::jsonb),
    'people', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'name', btrim(e.first_name || ' ' || coalesce(e.last_name, ''))) order by e.first_name)
      from hr.employees e where e.tenant_id = p_tenant and (e.end_date is null or e.end_date >= current_date)), '[]'::jsonb),
    'runs', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'run_number', x.run_number, 'period_start', x.period_start, 'status', x.status)
        order by x.period_start desc)
      from (select * from hr.pay_runs r where r.tenant_id = p_tenant and r.status <> 'void' order by r.period_start desc limit 12) x), '[]'::jsonb));
end $function$;

CREATE OR REPLACE FUNCTION hr.garnishment_preview(p_tenant uuid, p_run uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  perform hr.require_payroll(p_tenant);
  return coalesce((select jsonb_agg(to_jsonb(c)) from hr.wg8080_compute(p_tenant, p_run) c), '[]'::jsonb);
end $function$;

CREATE OR REPLACE FUNCTION hr.garnishment_record(p_tenant uuid, p_run uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_status text; n int; v_total numeric;
begin
  perform hr.require_payroll(p_tenant);
  select status into v_status from hr.pay_runs where id = p_run and tenant_id = p_tenant;
  if not found then raise exception 'Pay run not found'; end if;
  if v_status not in ('approved', 'paid') then raise exception 'Approve the pay run before recording what is held back'; end if;
  with ins as (
    insert into hr.wage_garnishment_holds (tenant_id, garnishment_id, run_id, amount, reason, created_by)
    select p_tenant, c.garnishment_id, p_run, c.amount, c.why, auth.uid()
      from hr.wg8080_compute(p_tenant, p_run) c where c.amount > 0 and not c.already_recorded
    on conflict (garnishment_id, run_id) do nothing
    returning amount)
  select count(*), coalesce(sum(amount), 0) into n, v_total from ins;
  update hr.wage_garnishments g set status = 'done', updated_at = now()
   where g.tenant_id = p_tenant and g.status = 'active' and g.total_owed is not null
     and g.total_owed <= (select coalesce(sum(h.amount), 0) from hr.wage_garnishment_holds h where h.garnishment_id = g.id);
  return jsonb_build_object('recorded', n, 'total', v_total);
end $function$;

GRANT EXECUTE ON FUNCTION hr.garnishment_save(uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION hr.garnishment_set_status(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION hr.garnishments_overview(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION hr.garnishment_preview(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION hr.garnishment_record(uuid, uuid) TO authenticated;
