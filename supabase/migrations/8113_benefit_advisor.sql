-- 8113 Benefits advisor (decision tree + recommendations).
--
-- Helps an employee choose during open enrolment by answering three plain questions:
--   cover    who needs cover: me, partner, children or family   -> the coverage tier to pick
--   usage    how often they expect to use it: low, medium, high
--   budget   the most they want to pay each month (optional)
-- Every open window the employee can join is scored by simple published rules, and each score comes with its reasons:
--   start 50
--   +25 the tier's monthly cost is within budget; minus up to 25 the further it is over budget
--   +15 health/medical/dental/vision plan and usage is high; +5 when medium; -10 when low and cost is above zero
--   +10 the company pays at least half the total cost of the tier
--   -20 the chosen tier is not offered (the nearest offered tier is used instead)
-- A note is added when the answers ask for partner or children cover but no such dependant is on file.
-- Nothing is saved or enrolled: the employee still enrols on My benefits.
--
-- Reused, not rebuilt: comp.my_benefits windows logic (comp.window_eligible), comp.coverage_tiers, comp.dependants,
-- hr.my_employee, comp.base_currency. Rules only, no AI.

create or replace function comp.bn8113_advise(p_tenant uuid, p_answers jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  emp hr.employees := hr.my_employee(p_tenant);
  v_cover text := coalesce(p_answers->>'cover', 'me');
  v_usage text := coalesce(p_answers->>'usage', 'medium');
  v_budget numeric := nullif(p_answers->>'budget', '')::numeric;
  v_tier text;
  v_notes jsonb := '[]'::jsonb;
  v_out jsonb;
begin
  if emp.id is null then return jsonb_build_object('employee', false); end if;
  if v_cover not in ('me', 'partner', 'children', 'family') then raise exception 'Choose who needs cover'; end if;
  if v_usage not in ('low', 'medium', 'high') then raise exception 'Choose how often you expect to use it'; end if;
  if v_budget is not null and (v_budget < 0 or v_budget > 1e7) then raise exception 'Give a monthly budget of zero or more'; end if;
  v_tier := case v_cover when 'me' then 'employee' when 'partner' then 'employee_spouse'
                         when 'children' then 'employee_children' else 'family' end;

  if v_cover in ('partner', 'family') and not exists (select 1 from comp.dependants d where d.tenant_id = p_tenant
      and d.employee_id = emp.id and d.relationship in ('spouse', 'partner')) then
    v_notes := v_notes || to_jsonb('You asked for partner cover but have no spouse or partner on file. Add them on My benefits before you enrol.'::text);
  end if;
  if v_cover in ('children', 'family') and not exists (select 1 from comp.dependants d where d.tenant_id = p_tenant
      and d.employee_id = emp.id and d.relationship = 'child') then
    v_notes := v_notes || to_jsonb('You asked for children cover but have no children on file. Add them on My benefits before you enrol.'::text);
  end if;

  with w as (
    select w.id, w.name, w.closes_on, b.id plan_id, b.name plan, b.kind, b.provider
      from comp.enrollment_windows w join comp.benefit_plans b on b.id = w.plan_id
     where w.tenant_id = p_tenant and current_date between w.opens_on and w.closes_on and comp.window_eligible(w.id, emp.id)),
  pick as (
    select w.*, t.tier, t.employee_cost, t.employer_cost, t.tier = v_tier exact
      from w cross join lateral (
        select ct.tier, ct.employee_cost, ct.employer_cost from comp.coverage_tiers ct where ct.plan_id = w.plan_id
         order by (ct.tier = v_tier) desc,
                  abs(array_position(array['employee','employee_spouse','employee_children','family'], ct.tier)
                      - array_position(array['employee','employee_spouse','employee_children','family'], v_tier))
         limit 1) t),
  s as (
    select p.*,
      lower(coalesce(p.kind, '')) ~ '(health|medical|dental|vision)' care,
      case when v_budget is null then 0
           when p.employee_cost <= v_budget then 25
           else -least(25, round(25 * (p.employee_cost - v_budget) / greatest(v_budget, 1))) end budget_pts,
      case when p.employee_cost + p.employer_cost > 0 and p.employer_cost >= (p.employee_cost + p.employer_cost) / 2 then 10 else 0 end share_pts
    from pick p),
  r as (
    select s.*,
      case when not s.care then 0 when v_usage = 'high' then 15 when v_usage = 'medium' then 5
           when s.employee_cost > 0 then -10 else 0 end use_pts
    from s)
  select coalesce(jsonb_agg(jsonb_build_object(
      'window_id', r.id, 'window', r.name, 'plan', r.plan, 'kind', r.kind, 'provider', r.provider, 'closes_on', r.closes_on,
      'tier', r.tier, 'employee_cost', r.employee_cost, 'employer_cost', r.employer_cost,
      'score', greatest(0, least(100, 50 + r.budget_pts + r.use_pts + r.share_pts + case when r.exact then 0 else -20 end)),
      'why', to_jsonb(array_remove(array[
          case when v_budget is null then null
               when r.budget_pts > 0 then format('Costs you %s a month, within your budget of %s (+25).', r.employee_cost, v_budget)
               else format('Costs you %s a month, over your budget of %s (%s).', r.employee_cost, v_budget, r.budget_pts) end,
          case when r.use_pts > 0 then format('A care plan and you expect to use it %s (+%s).', case v_usage when 'high' then 'often' else 'sometimes' end, r.use_pts)
               when r.use_pts < 0 then 'You rarely expect to use it and it costs you money (-10).' end,
          case when r.share_pts > 0 then 'The company pays at least half the cost (+10).' end,
          case when not r.exact then 'The cover you asked for is not offered on this plan, so the nearest option is shown (-20).' end,
          'Starts from 50 points.'], null)))
      order by 50 + r.budget_pts + r.use_pts + r.share_pts + case when r.exact then 0 else -20 end desc, r.employee_cost), '[]'::jsonb)
    into v_out from r;

  return jsonb_build_object('employee', true, 'currency', comp.base_currency(p_tenant), 'tier', v_tier,
                            'notes', v_notes, 'options', v_out);
end $$;

revoke all on function comp.bn8113_advise(uuid, jsonb) from public, anon;
grant execute on function comp.bn8113_advise(uuid, jsonb) to authenticated;
