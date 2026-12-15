-- 6540 Payroll Change Bridge.
--
-- "Why did payroll go up 12% this month?" One pay run is set against the one before it and the change in gross pay is
-- split, to the cent, into: joiners, leavers, pay-rate changes (raises or cuts), part-month or hours worked, unpaid
-- leave, overtime, allowances and other additions, and "other" (anything left over, so the bridge always adds up).
-- It also lists the people whose pay moved most and the main reason for each.
--
-- Reuses what exists: hr.pay_runs and hr.pay_lines (pay_type, rate, hours, base_pay, unpaid_deduction, additions,
-- overtime_amount, gross), the payroll role check hr.require_payroll (owners, admins and accountants allowed to run
-- payroll), and crm.notifications. Overtime reaches additions through the 860 handoff, so allowances = additions - overtime.
-- Related but different: 5360 one_tap_pay_run lists people whose NET moved over 10% at the moment a run is made; this
-- explains the whole-run change by cause and works on any run, drafts included, before it is approved. Rules only, no AI.
-- Read only: no new tables. All new functions are hr.pcb_* except the main one, hr.payroll_change_bridge.

-- Which run and which run before it. A void run is never used. The "before" run is the latest earlier month with a run.
create or replace function hr.pcb_pair(p_tenant uuid, p_run uuid default null)
returns uuid[] language plpgsql stable security definer set search_path to '' as $$
declare v_cur uuid; v_start date; v_prev uuid;
begin
  if p_run is null then
    select r.id, r.period_start into v_cur, v_start from hr.pay_runs r
     where r.tenant_id = p_tenant and r.status <> 'void' order by r.period_start desc, r.run_number desc limit 1;
  else
    select r.id, r.period_start into v_cur, v_start from hr.pay_runs r
     where r.tenant_id = p_tenant and r.id = p_run and r.status <> 'void';
  end if;
  if v_cur is null then return null; end if;
  select r.id into v_prev from hr.pay_runs r
   where r.tenant_id = p_tenant and r.status <> 'void' and r.period_start < v_start
   order by r.period_start desc, r.run_number desc limit 1;
  return array[v_cur, v_prev];
end $$;

-- One row per person in either run, with their change split into causes. The causes always add up to the change.
create or replace function hr.pcb_people(p_tenant uuid, p_cur uuid, p_prev uuid)
returns table (employee_id uuid, kind text, change numeric, raise numeric, hours_days numeric, unpaid numeric,
               overtime numeric, allowances numeric, other numeric)
language sql stable security definer set search_path to '' as $$
  with j as (
    select coalesce(c.employee_id, p.employee_id) emp, c.id cid, p.id pid,
           coalesce(c.gross, 0) cg, coalesce(p.gross, 0) pg,
           c.pay_type ct, p.pay_type pt, coalesce(c.rate, 0) cr, coalesce(p.rate, 0) pr, coalesce(c.hours, 0) ch,
           coalesce(c.base_pay, 0) cb, coalesce(p.base_pay, 0) pb,
           coalesce(c.unpaid_deduction, 0) cu, coalesce(p.unpaid_deduction, 0) pu,
           coalesce(c.overtime_amount, 0) co, coalesce(p.overtime_amount, 0) po,
           coalesce(c.additions, 0) ca, coalesce(p.additions, 0) pa
      from (select * from hr.pay_lines where tenant_id = p_tenant and run_id = p_cur) c
      full join (select * from hr.pay_lines where tenant_id = p_tenant and run_id = p_prev) p on p.employee_id = c.employee_id
  ), k as (
    select j.*,
      case when cid is not null and pid is null then 'joiner'
           when cid is null and pid is not null then 'leaver' else 'stayed' end kind,
      case when cid is not null and pid is not null and ct = pt and cr <> pr then
        round(case when ct = 'salary' then (cr - pr) / 12 * case when cr > 0 then cb / (cr / 12) else 0 end
                   else (cr - pr) * ch end, 2)
        else 0 end rs
    from j
  )
  select emp, kind, cg - pg,
    case when kind = 'stayed' then rs else 0 end,
    case when kind = 'stayed' then (cb - pb) - rs else 0 end,
    case when kind = 'stayed' then -(cu - pu) else 0 end,
    case when kind = 'stayed' then co - po else 0 end,
    case when kind = 'stayed' then (ca - co) - (pa - po) else 0 end,
    case when kind = 'stayed' then (cg - pg) - (rs + (cb - pb) - rs - (cu - pu) + (co - po) + (ca - co) - (pa - po)) else 0 end
  from k
$$;

-- The whole answer for one run. No role check: callers are payroll_change_bridge (checks) and the daily job.
create or replace function hr.pcb_build(p_tenant uuid, p_run uuid default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_pair uuid[]; v_cur uuid; v_prev uuid; cr hr.pay_runs; pr hr.pay_runs;
  v_cur_gross numeric; v_prev_gross numeric; v_change numeric; v_pct numeric;
  v_join numeric; v_nj int; v_leave numeric; v_nl int;
  v_raise numeric; v_nr int; v_hd numeric; v_nh int; v_un numeric; v_nu int; v_ot numeric; v_no int;
  v_al numeric; v_na int; v_ot2 numeric; v_nx int;
  v_steps jsonb; v_movers jsonb; v_sentence text; v_parts text[] := '{}'; s record;
  v_gap boolean; v_currency text;
begin
  v_pair := hr.pcb_pair(p_tenant, p_run);
  if v_pair is null then return jsonb_build_object('has_run', false); end if;
  v_cur := v_pair[1]; v_prev := v_pair[2];
  select * into cr from hr.pay_runs where id = v_cur;
  v_currency := coalesce(accounting.base_currency(p_tenant), 'USD');
  if v_prev is null then
    select coalesce(sum(gross), 0) into v_cur_gross from hr.pay_lines where run_id = v_cur and tenant_id = p_tenant;
    return jsonb_build_object('has_run', true, 'has_previous', false, 'currency', v_currency,
      'run', jsonb_build_object('id', cr.id, 'run_number', cr.run_number, 'period_start', cr.period_start, 'status', cr.status, 'gross', v_cur_gross),
      'sentence', 'This is the first pay run, so there is nothing to compare it with yet.');
  end if;
  select * into pr from hr.pay_runs where id = v_prev;

  select coalesce(sum(gross), 0) into v_cur_gross from hr.pay_lines where run_id = v_cur and tenant_id = p_tenant;
  select coalesce(sum(gross), 0) into v_prev_gross from hr.pay_lines where run_id = v_prev and tenant_id = p_tenant;
  v_change := v_cur_gross - v_prev_gross;
  v_pct := case when v_prev_gross > 0 then round(100 * v_change / v_prev_gross, 1) end;
  v_gap := (cr.period_start - pr.period_start) > 31;

  select coalesce(sum(change) filter (where kind = 'joiner'), 0), count(*) filter (where kind = 'joiner'),
         coalesce(sum(change) filter (where kind = 'leaver'), 0), count(*) filter (where kind = 'leaver'),
         coalesce(sum(raise), 0), count(*) filter (where raise <> 0),
         coalesce(sum(hours_days), 0), count(*) filter (where hours_days <> 0),
         coalesce(sum(unpaid), 0), count(*) filter (where unpaid <> 0),
         coalesce(sum(overtime), 0), count(*) filter (where overtime <> 0),
         coalesce(sum(allowances), 0), count(*) filter (where allowances <> 0),
         coalesce(sum(other), 0), count(*) filter (where other <> 0)
    into v_join, v_nj, v_leave, v_nl, v_raise, v_nr, v_hd, v_nh, v_un, v_nu, v_ot, v_no, v_al, v_na, v_ot2, v_nx
    from hr.pcb_people(p_tenant, v_cur, v_prev);

  v_steps := jsonb_build_array(
    jsonb_build_object('key', 'joiners', 'label', 'New people', 'amount', round(v_join, 2), 'people', v_nj),
    jsonb_build_object('key', 'leavers', 'label', 'People who left', 'amount', round(v_leave, 2), 'people', v_nl),
    jsonb_build_object('key', 'raises', 'label', 'Pay rate changes', 'amount', round(v_raise, 2), 'people', v_nr),
    jsonb_build_object('key', 'hours_days', 'label', 'Days or hours worked', 'amount', round(v_hd, 2), 'people', v_nh),
    jsonb_build_object('key', 'unpaid_leave', 'label', 'Unpaid leave', 'amount', round(v_un, 2), 'people', v_nu),
    jsonb_build_object('key', 'overtime', 'label', 'Overtime', 'amount', round(v_ot, 2), 'people', v_no),
    jsonb_build_object('key', 'allowances', 'label', 'Allowances and other additions', 'amount', round(v_al, 2), 'people', v_na),
    jsonb_build_object('key', 'other', 'label', 'Other', 'amount', round(v_ot2, 2), 'people', v_nx));

  for s in
    select x->>'label' lbl, (x->>'amount')::numeric amt, (x->>'people')::int n
      from jsonb_array_elements(v_steps) x where (x->>'amount')::numeric <> 0
     order by abs((x->>'amount')::numeric) desc limit 3
  loop
    v_parts := v_parts || (case when s.amt > 0 then '+' else '-' end || to_char(abs(s.amt), 'FM999,999,999,990') || ' ' || lower(s.lbl));
  end loop;

  -- people whose pay moved most, with the biggest cause
  select coalesce(jsonb_agg(m order by abs((m->>'change')::numeric) desc), '[]'::jsonb) into v_movers from (
    select jsonb_build_object('employee_id', pp.employee_id,
             'name', btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')),
             'kind', pp.kind, 'change', round(pp.change, 2),
             'reason', case when pp.kind <> 'stayed' then pp.kind
                else (select z.k from (values ('raises', abs(pp.raise)), ('hours_days', abs(pp.hours_days)), ('unpaid_leave', abs(pp.unpaid)),
                       ('overtime', abs(pp.overtime)), ('allowances', abs(pp.allowances)), ('other', abs(pp.other))) z(k, v)
                      order by z.v desc, z.k limit 1) end) m
      from hr.pcb_people(p_tenant, v_cur, v_prev) pp
      left join hr.employees e on e.id = pp.employee_id and e.tenant_id = p_tenant
     where pp.change <> 0
     order by abs(pp.change) desc limit 8) t;

  v_sentence := case
    when v_change = 0 then 'Payroll is the same as the run before.'
    else format('Gross pay %s by %s%s against %s', case when v_change > 0 then 'rose' else 'fell' end,
                to_char(abs(v_change), 'FM999,999,999,990'),
                case when v_pct is not null then ' (' || abs(v_pct) || '%)' else '' end,
                to_char(pr.period_start, 'FMMonth YYYY'))
    || case when array_length(v_parts, 1) > 0 then ': ' || array_to_string(v_parts, ', ') else '' end || '.' end
    || case when v_gap then ' The run before was more than a month earlier.' else '' end;

  return jsonb_build_object(
    'has_run', true, 'has_previous', true, 'currency', v_currency,
    'run', jsonb_build_object('id', cr.id, 'run_number', cr.run_number, 'period_start', cr.period_start, 'status', cr.status, 'gross', v_cur_gross),
    'previous', jsonb_build_object('id', pr.id, 'run_number', pr.run_number, 'period_start', pr.period_start, 'status', pr.status, 'gross', v_prev_gross),
    'gross_change', round(v_change, 2), 'gross_change_pct', v_pct, 'gap_over_a_month', v_gap,
    'steps', v_steps, 'movers', v_movers, 'sentence', v_sentence);
end $$;

-- What the card calls. p_run null means the latest run.
create or replace function hr.payroll_change_bridge(p_tenant uuid, p_run uuid default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform hr.require_payroll(p_tenant);
  return hr.pcb_build(p_tenant, p_run);
end $$;

-- Daily: tell the owners once per run when payroll moved 10% or more against the run before it.
create or replace function hr.pcb_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare r record; g jsonb; n int := 0;
begin
  for r in
    select x.tenant_id, x.id from hr.pay_runs x
     where x.status <> 'void' and x.period_start >= (date_trunc('month', current_date) - interval '1 month')::date
  loop
    begin
      g := hr.pcb_build(r.tenant_id, r.id);
      if coalesce((g->>'has_previous')::boolean, false) and abs(coalesce((g->>'gross_change_pct')::numeric, 0)) >= 10 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select r.tenant_id, o.user_id,
               'Payroll ' || case when (g->>'gross_change')::numeric > 0 then 'rose ' else 'fell ' end || abs((g->>'gross_change_pct')::numeric) || '% on the run before',
               g->>'sentence', '/dashboard/hr/payroll/' || r.id, 'payroll-bridge:' || r.id, 'insights'
          from public.tenant_members o where o.tenant_id = r.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function hr.pcb_pair(uuid, uuid), hr.pcb_people(uuid, uuid, uuid), hr.pcb_build(uuid, uuid),
  hr.pcb_notify_all() from public, anon, authenticated;
revoke all on function hr.payroll_change_bridge(uuid, uuid) from public, anon;
grant execute on function hr.payroll_change_bridge(uuid, uuid) to authenticated;

select cron.schedule('payroll-change-bridge-daily', '12 11 * * *', 'select hr.pcb_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'payroll-change-bridge-daily');
