-- 5860 Project Profit Guard.
--
-- projects.stats (health) only turns amber when 85% of a budget is already used, and projects.forecast (1585) says when a
-- budget runs out at the pace of the last 28 days. Neither compares what has been SPENT with how much of the work is DONE,
-- which is the early signal: "62% of the money is gone for 30% of the work". This does that, per active project:
--   progress   milestones reached (weighted by amount when they have amounts), else tasks in a done stage (weighted by
--              estimated hours when every task has an estimate), else unknown
--   cost so far  time entries (not rejected) at the person's cost rate (projects.hourly_cost, 5xx payroll based), falling back
--                to the entry's own rate, plus supplier bills already billed against the project (accounting.purchase_orders,
--                the same source as projects.job_cost_report)
--   projected final cost  cost / progress (needs 10% done), never less than cost + purchase orders still committed
--   margin     fixed-price projects only: price minus projected final cost, against the margin the budget planned
-- Verdict (rules, no AI): over (budget already spent), at_risk, watch, on_track, plus unknown when there is no budget or
-- nothing to measure progress by. The driver says what is behind it: hours, purchases or scope growth. "Save it" says how
-- much cheaper the rest of the work must be to land on budget.
-- Reused: projects.* tables, projects.hourly_cost, projects.require_member and projects.is_manager (managers only, as
-- job_cost_report: this shows costs). The Nov 26 APE draft (workspace.project_*, 1611-1617) is not used: it is not in the
-- migrations and was replaced by 1585. No new tables.

create or replace function projects.pg_project(p_tenant uuid, p_project uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  p projects.projects;
  v_hours numeric; v_labour numeric; v_fallback numeric;
  v_po_billed numeric; v_po_open numeric;
  v_ms_total int; v_ms_done int; v_ms_amt numeric; v_ms_amt_done numeric;
  v_tk_total int; v_tk_done int; v_tk_est_all boolean; v_tk_est numeric; v_tk_est_done numeric; v_tk_new int;
  v_prog numeric; v_src text;
  v_cost numeric; v_budget numeric; v_basis text; v_used numeric; v_burn numeric;
  v_eac numeric; v_eac_hours numeric; v_over numeric;
  v_contract numeric; v_plan_pct numeric; v_proj_margin numeric; v_proj_pct numeric; v_erosion numeric;
  v_verdict text; v_driver text; v_hour_burn numeric; v_po_share numeric; v_save numeric; v_sentence text;
  v_days_left int;
begin
  select * into p from projects.projects where id = p_project and tenant_id = p_tenant;
  if not found then return null; end if;

  select coalesce(sum(e.hours), 0),
         coalesce(sum(e.hours * coalesce(c.rate, e.rate, 0)), 0),
         coalesce(sum(e.hours) filter (where c.rate is null), 0)
    into v_hours, v_labour, v_fallback
    from projects.time_entries e
    left join lateral (select projects.hourly_cost(p_tenant, e.user_id) rate) c on true
   where e.project_id = p.id and e.status <> 'rejected';

  select coalesce(sum(amount * coalesce(exchange_rate, 1)) filter (where status = 'billed'), 0),
         coalesce(sum(amount * coalesce(exchange_rate, 1)) filter (where status in ('approved', 'pending')), 0)
    into v_po_billed, v_po_open
    from accounting.purchase_orders where tenant_id = p_tenant and project_id = p.id;

  select count(*), count(*) filter (where reached_at is not null),
         coalesce(sum(amount), 0), coalesce(sum(amount) filter (where reached_at is not null), 0)
    into v_ms_total, v_ms_done, v_ms_amt, v_ms_amt_done
    from projects.milestones where project_id = p.id and tenant_id = p_tenant;

  select count(*), count(*) filter (where s.is_done),
         coalesce(bool_and(coalesce(k.estimated_hours, 0) > 0), false),
         coalesce(sum(k.estimated_hours), 0), coalesce(sum(k.estimated_hours) filter (where s.is_done), 0),
         count(*) filter (where k.created_at >= current_date - 30)
    into v_tk_total, v_tk_done, v_tk_est_all, v_tk_est, v_tk_est_done, v_tk_new
    from projects.tasks k join projects.stages s on s.id = k.stage_id
   where k.project_id = p.id and k.tenant_id = p_tenant;

  if v_ms_total > 0 then
    v_src := 'milestones';
    v_prog := case when v_ms_amt > 0 then 100 * v_ms_amt_done / v_ms_amt else 100.0 * v_ms_done / v_ms_total end;
  elsif v_tk_total > 0 then
    v_src := 'tasks';
    v_prog := case when v_tk_est_all and v_tk_est > 0 then 100 * v_tk_est_done / v_tk_est else 100.0 * v_tk_done / v_tk_total end;
  end if;

  v_cost := v_labour + v_po_billed;
  v_contract := case when p.billing_type = 'fixed' and coalesce(p.fixed_price, 0) > 0 then p.fixed_price end;

  -- what the project is measured against: the money budget, else the hour budget
  if coalesce(p.budget_amount, 0) > 0 then v_basis := 'money'; v_budget := p.budget_amount; v_used := v_cost;
  elsif coalesce(p.budget_hours, 0) > 0 then v_basis := 'hours'; v_budget := p.budget_hours; v_used := v_hours;
  end if;
  v_burn := case when v_budget > 0 then 100 * v_used / v_budget end;
  v_hour_burn := case when coalesce(p.budget_hours, 0) > 0 then 100 * v_hours / p.budget_hours end;
  v_po_share := case when v_cost + v_po_open > 0 then 100 * (v_po_billed + v_po_open) / (v_cost + v_po_open) end;

  -- projected final cost (same unit as the budget)
  if v_budget is not null and v_prog is not null then
    if v_prog >= 100 then v_eac := v_used;
    elsif v_prog >= 10 then v_eac := greatest(v_used / (v_prog / 100), v_used + case when v_basis = 'money' then v_po_open else 0 end);
    end if;
  end if;
  v_over := case when v_eac is not null and v_budget > 0 then 100 * (v_eac - v_budget) / v_budget end;

  -- margin on fixed-price work (money basis only)
  if v_contract is not null and v_basis = 'money' then
    v_plan_pct := 100 * (v_contract - v_budget) / v_contract;
    if v_eac is not null then
      v_proj_margin := v_contract - v_eac;
      v_proj_pct := 100 * v_proj_margin / v_contract;
      v_erosion := v_plan_pct - v_proj_pct;
    end if;
  end if;

  -- verdict
  if v_budget is null then v_verdict := 'unknown';
  elsif v_used > v_budget then v_verdict := 'over';
  elsif v_prog is null then v_verdict := 'unknown';
  elsif (v_over is not null and v_over > 15)
     or (v_prog >= 10 and v_burn - v_prog >= 20)
     or (v_prog < 10 and v_burn >= 25)
     or (v_proj_margin is not null and (v_proj_margin < 0 or v_erosion >= 10)) then v_verdict := 'at_risk';
  elsif (v_over is not null and v_over > 5)
     or (v_burn >= 20 and v_burn - v_prog >= 10)
     or (v_erosion is not null and v_erosion >= 5) then v_verdict := 'watch';
  else v_verdict := 'on_track';
  end if;

  -- driver: what is behind it, strongest first
  if v_verdict in ('over', 'at_risk', 'watch') then
    if v_hour_burn is not null and v_prog is not null and v_hour_burn - v_prog >= 15 then
      v_driver := format('Hours: %s%% of the hour budget is used for %s%% of the work', round(v_hour_burn), round(v_prog));
    elsif v_basis = 'money' and v_po_share >= 40 and v_burn - coalesce(v_prog, 0) >= 10 then
      v_driver := format('Purchases: %s%% of the cost is supplier bills and orders', round(v_po_share));
    elsif v_tk_total >= 5 and v_tk_new >= 3 and 100.0 * v_tk_new / v_tk_total >= 25 then
      v_driver := format('Scope grew: %s of %s tasks were added in the last 30 days', v_tk_new, v_tk_total);
    else
      v_driver := 'Pace: cost is running ahead of the work done';
    end if;
  end if;

  -- how much cheaper the rest of the work must be to land on budget
  if v_eac is not null and v_eac > v_budget and v_used < v_budget then
    v_save := round(100 * (1 - (v_budget - v_used) / (v_eac - v_used)));
  end if;

  v_days_left := case when p.end_date is not null then p.end_date - current_date end;

  v_sentence := case v_verdict
    when 'over' then format('The %s budget is already spent (%s%%)%s.', v_basis, round(v_burn),
        case when v_prog is not null then format(' with %s%% of the work done', round(v_prog)) else '' end)
    when 'unknown' then case when v_budget is null then 'No budget is set, so spending cannot be judged.'
        else 'No milestones or tasks to measure progress by.' end
    when 'on_track' then format('%s%% of the %s budget used for %s%% of the work.', round(v_burn), v_basis, round(v_prog))
    else format('%s%% of the %s budget used for %s%% of the work%s.', round(v_burn), v_basis, round(v_prog),
        case when v_eac is not null and v_basis = 'money' then format('. At this rate it ends at %s, %s%% %s the budget', to_char(round(v_eac), 'FM999,999,999,990'),
               abs(round(v_over)), case when v_over >= 0 then 'over' else 'under' end)
             when v_eac is not null then format('. At this rate it needs %s hours, %s%% over', round(v_eac), round(v_over)) else '' end)
    end
    || case when v_proj_margin is not null and v_verdict <> 'on_track' then
         format(' Margin falls from %s%% planned to %s%%.', round(v_plan_pct), round(v_proj_pct)) else '' end
    || case when v_save is not null then format(' To land on budget the rest of the work must cost %s%% less than the work so far.', v_save) else '' end;

  return jsonb_build_object(
    'id', p.id, 'number', p.number, 'name', p.name, 'status', p.status, 'end_date', p.end_date, 'days_left', v_days_left,
    'verdict', v_verdict, 'driver', v_driver, 'sentence', v_sentence,
    'basis', v_basis, 'progress_pct', round(v_prog, 1), 'progress_source', v_src,
    'burn_pct', round(v_burn, 1), 'budget', v_budget,
    'cost_so_far', round(v_cost, 2), 'hours_logged', round(v_hours, 1),
    'labour_cost', round(v_labour, 2), 'purchases_billed', round(v_po_billed, 2), 'purchases_open', round(v_po_open, 2),
    'projected_final', round(v_eac, 2), 'projected_over_pct', round(v_over, 1), 'save_pct', v_save,
    'contract', v_contract, 'planned_margin_pct', round(v_plan_pct, 1),
    'projected_margin', round(v_proj_margin, 2), 'projected_margin_pct', round(v_proj_pct, 1),
    'hours_on_entry_rate', round(v_fallback, 1));
end $$;

-- All active projects of one company, worst first. No role check: callers are profit_guard (checks) and the daily job.
create or replace function projects.pg_build(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_rows jsonb;
begin
  select coalesce(jsonb_agg(r order by
      case r->>'verdict' when 'over' then 0 when 'at_risk' then 1 when 'watch' then 2 when 'on_track' then 3 else 4 end,
      coalesce((r->>'projected_over_pct')::numeric, (r->>'burn_pct')::numeric, 0) desc), '[]'::jsonb)
    into v_rows
    from (select projects.pg_project(p_tenant, p.id) r
            from projects.projects p
           where p.tenant_id = p_tenant and p.status = 'active') x
   where r is not null;
  return jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'counts', jsonb_build_object(
      'over', (select count(*) from jsonb_array_elements(v_rows) j where j->>'verdict' = 'over'),
      'at_risk', (select count(*) from jsonb_array_elements(v_rows) j where j->>'verdict' = 'at_risk'),
      'watch', (select count(*) from jsonb_array_elements(v_rows) j where j->>'verdict' = 'watch'),
      'on_track', (select count(*) from jsonb_array_elements(v_rows) j where j->>'verdict' = 'on_track'),
      'unknown', (select count(*) from jsonb_array_elements(v_rows) j where j->>'verdict' = 'unknown')),
    'rows', v_rows);
end $$;

-- What the card calls: managers only (it shows costs), the 8 worst projects.
create or replace function projects.profit_guard(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare g jsonb;
begin
  perform projects.require_member(p_tenant);
  if not projects.is_manager(p_tenant) then raise exception 'Only managers can see project costs' using errcode = '42501'; end if;
  g := projects.pg_build(p_tenant);
  return jsonb_set(g, '{rows}', coalesce((select jsonb_agg(j) from (
    select t.j from jsonb_array_elements(g->'rows') with ordinality t(j, o) where t.j->>'verdict' <> 'on_track' order by t.o limit 8) q), '[]'::jsonb))
    || jsonb_build_object('active_projects', jsonb_array_length(g->'rows'));
end $$;

-- Daily: tell owners and admins once per project and level when a project goes over or at risk.
create or replace function projects.profit_guard_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; r jsonb; n int := 0; k int;
begin
  for t in
    select distinct p.tenant_id from projects.projects p where p.status = 'active'
  loop
    begin
      for r in select j from jsonb_array_elements(projects.pg_build(t.tenant_id)->'rows') j
                where j->>'verdict' in ('over', 'at_risk')
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               (case r->>'verdict' when 'over' then 'Over budget: ' else 'At risk: ' end) || (r->>'name'),
               concat_ws(' ', r->>'sentence', r->>'driver' || '.'),
               '/dashboard/projects#profit-guard', 'projguard:' || (r->>'id') || ':' || (r->>'verdict'), 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role in ('owner', 'admin')
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function projects.pg_project(uuid, uuid), projects.pg_build(uuid), projects.profit_guard_notify_all()
  from public, anon, authenticated;
revoke all on function projects.profit_guard(uuid) from public, anon;
grant execute on function projects.profit_guard(uuid) to authenticated;

select cron.schedule('project-profit-guard-daily', '42 7 * * *', 'select projects.profit_guard_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'project-profit-guard-daily');

notify pgrst, 'reload schema';
