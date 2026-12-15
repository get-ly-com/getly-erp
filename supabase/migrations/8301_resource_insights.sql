-- 8301 Resource Planning: matching, forecast, availability, bench, skills gaps, optimisation and cost.
--
-- All rules, no AI; every suggestion carries a plain "why".
--   booked hours   open tasks (done_at null) with an estimate, spread evenly over the weekdays from start to due date and
--                  split between assignees (same rule as Projects > Workload).
--   capacity       each person's working week from projects.workload (holidays and leave already taken off) when that
--                  function is installed, else 40 hours.
--   unplanned      average hours a week each person logged in the last 8 weeks on time entries with no task. Used to
--                  predict availability: free = capacity - booked - unplanned.
--   qualified      a person whose level meets every skill a task needs (projects.rp_task_skills, 8300). For skill supply in
--                  the forecast, level 2 or more counts.
--   cost rate      projects.hourly_cost (payroll based). Costs are shown to managers only.
-- Read only: nothing is changed by these functions.

create or replace function projects.rp8301_cap(p_tenant uuid, p_from date, p_weeks int)
returns table (user_id uuid, name text, week date, cap numeric)
language plpgsql stable security definer set search_path to '' as $$
declare v_wl jsonb;
begin
  if to_regprocedure('projects.workload(uuid,date,integer)') is not null then
    begin
      execute 'select to_jsonb(projects.workload($1, $2, $3))' into v_wl using p_tenant, p_from, p_weeks;
    exception when others then v_wl := null;
    end;
  end if;
  return query
  with m as (
    select tm.user_id uid, coalesce(u.raw_user_meta_data->>'full_name', u.email::text) nm
      from public.tenant_members tm join auth.users u on u.id = tm.user_id where tm.tenant_id = p_tenant),
  w as (select (p_from + 7 * g)::date wk from generate_series(0, p_weeks - 1) g),
  c as (
    select (pp->>'user_id')::uuid uid, (ww->>'week')::date wk, (ww->>'capacity')::numeric cp
      from jsonb_array_elements(coalesce(v_wl->'people', '[]'::jsonb)) pp
      cross join lateral jsonb_array_elements(coalesce(pp->'weeks', '[]'::jsonb)) ww)
  select m.uid, m.nm, w.wk, coalesce(c.cp, 40::numeric)
    from m cross join w left join c on c.uid = m.uid and c.wk = w.wk;
end $$;

create or replace function projects.rp8301_load(p_tenant uuid, p_from date, p_weeks int)
returns table (user_id uuid, week date, task_id uuid, hours numeric)
language sql stable security definer set search_path to '' as $$
  with t as (
    select k.id, k.assignees, k.estimated_hours est,
           least(coalesce(k.start_date, k.due_date), coalesce(k.due_date, k.start_date)) s,
           greatest(coalesce(k.start_date, k.due_date), coalesce(k.due_date, k.start_date)) e
      from projects.tasks k
     where k.tenant_id = p_tenant and k.done_at is null and coalesce(k.estimated_hours, 0) > 0
       and cardinality(k.assignees) > 0 and coalesce(k.start_date, k.due_date) is not null),
  d as (
    select t.id, t.assignees, t.est, dd::date dy,
           count(*) over (partition by t.id) n
      from t cross join lateral generate_series(t.s, t.e, interval '1 day') dd
     where extract(isodow from dd) < 6 or t.s = t.e)
  select a.uid, (p_from + 7 * ((d.dy - p_from) / 7))::date, d.id,
         sum(d.est / d.n / cardinality(d.assignees))
    from d cross join lateral unnest(d.assignees) a(uid)
   where d.dy >= p_from and d.dy < p_from + 7 * p_weeks
   group by a.uid, 2, d.id
$$;

-- capacity, booked, unplanned and predicted free hours per person per week
create or replace function projects.rp8301_grid(p_tenant uuid, p_from date, p_weeks int)
returns table (user_id uuid, name text, week date, cap numeric, booked numeric, unplanned numeric, free numeric)
language sql stable security definer set search_path to '' as $$
  with c as (select * from projects.rp8301_cap(p_tenant, p_from, p_weeks)),
  l as (select x.user_id, x.week, sum(x.hours) h from projects.rp8301_load(p_tenant, p_from, p_weeks) x group by 1, 2),
  u as (select e.user_id, sum(e.hours) / 8.0 h from projects.time_entries e
         where e.tenant_id = p_tenant and e.task_id is null and e.status <> 'rejected'
           and e.entry_date > current_date - 56 and e.entry_date <= current_date group by e.user_id)
  select c.user_id, c.name, c.week, round(c.cap, 1), round(coalesce(l.h, 0), 1), round(coalesce(u.h, 0), 1),
         round(greatest(c.cap - coalesce(l.h, 0) - coalesce(u.h, 0), 0), 1)
    from c left join l on l.user_id = c.user_id and l.week = c.week left join u on u.user_id = c.user_id
$$;

-- people who meet every need of a task (a task with no needs: everyone)
create or replace function projects.rp8301_fits(p_tenant uuid, p_task uuid)
returns table (user_id uuid, met int, needed int, extra int, why text)
language sql stable security definer set search_path to '' as $$
  with n as (select k.skill, k.min_level from projects.rp_task_skills k where k.tenant_id = p_tenant and k.task_id = p_task),
  m as (select tm.user_id from public.tenant_members tm where tm.tenant_id = p_tenant)
  select m.user_id,
         count(*) filter (where s.level >= n.min_level)::int, (select count(*) from n)::int,
         coalesce(sum(greatest(s.level - n.min_level, 0)) filter (where s.level >= n.min_level), 0)::int,
         coalesce(string_agg(n.skill || ' ' || coalesce(s.level::text, '0') || '/' || n.min_level, ', ' order by n.skill), 'No skills asked for')
    from m left join n on true
    left join projects.rp_person_skills s on s.tenant_id = p_tenant and s.user_id = m.user_id and s.skill = n.skill
   group by m.user_id
$$;

-- Ranked people for one task, with why.
create or replace function projects.rp_match(p_tenant uuid, p_task uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare t projects.tasks; v_from date; v_weeks int; v_mgr boolean;
begin
  perform projects.require_member(p_tenant);
  select * into t from projects.tasks where id = p_task and tenant_id = p_tenant;
  if not found then raise exception 'Task not found'; end if;
  v_mgr := projects.is_manager(p_tenant);
  v_from := date_trunc('week', greatest(coalesce(t.start_date, t.due_date, current_date), current_date))::date;
  v_weeks := least(greatest(((date_trunc('week', greatest(coalesce(t.due_date, v_from), v_from))::date - v_from) / 7) + 1, 1), 12);
  return (
    with g as (select x.user_id, max(x.name) name, sum(x.cap) cap, sum(x.free) free
                 from projects.rp8301_grid(p_tenant, v_from, v_weeks) x group by x.user_id),
    f as (select * from projects.rp8301_fits(p_tenant, p_task)),
    r as (
      select g.*, f.met, f.needed, f.extra, f.why,
             case when v_mgr then projects.hourly_cost(p_tenant, g.user_id) end rate,
             round(case when f.needed = 0 then 50 else 60.0 * f.met / f.needed end
                   + least(f.extra, 3) * 3
                   + case when coalesce(t.estimated_hours, 0) > 0 then 30 * least(g.free / t.estimated_hours, 1)
                          when g.cap > 0 then 30 * g.free / g.cap else 0 end, 0) score
        from g join f on f.user_id = g.user_id)
    select jsonb_build_object(
      'task', jsonb_build_object('id', t.id, 'title', t.title, 'estimate', t.estimated_hours, 'from', v_from, 'weeks', v_weeks,
                                 'assignees', to_jsonb(t.assignees)),
      'needs', coalesce((select jsonb_agg(jsonb_build_object('skill', k.skill, 'min_level', k.min_level))
                           from projects.rp_task_skills k where k.task_id = t.id and k.tenant_id = p_tenant), '[]'::jsonb),
      'people', coalesce(jsonb_agg(jsonb_build_object(
          'user_id', r.user_id, 'name', r.name, 'score', r.score, 'qualified', r.met = r.needed,
          'free_hours', r.free, 'rate', r.rate, 'assigned', r.user_id = any(t.assignees),
          'why', r.why || '. Free ' || r.free || 'h of ' || r.cap || 'h in the task''s weeks'
                 || case when coalesce(t.estimated_hours, 0) > 0 then ' (task needs ' || t.estimated_hours || 'h)' else '' end || '.')
          order by (r.met = r.needed) desc, r.score desc, r.name), '[]'::jsonb))
    from r);
end $$;

-- Forecast, availability, bench, skills gaps and suggested moves in one read.
create or replace function projects.rp_plan(p_tenant uuid, p_weeks int default 8)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_from date := date_trunc('week', current_date)::date; v_mgr boolean; v_out jsonb;
begin
  perform projects.require_member(p_tenant);
  v_mgr := projects.is_manager(p_tenant);
  p_weeks := least(greatest(coalesce(p_weeks, 8), 2), 12);
  with rp_g as materialized (select * from projects.rp8301_grid(p_tenant, v_from, p_weeks)),
  dem as (
    select d.skill, (date_trunc('week', d.week_start))::date wk, sum(d.hours) h, 'planned' src
      from projects.rp_demand d where d.tenant_id = p_tenant and d.week_start >= v_from and d.week_start < v_from + 7 * p_weeks
     group by 1, 2
    union all
    select k.skill, greatest(date_trunc('week', coalesce(t.due_date, t.start_date))::date, v_from), sum(coalesce(t.estimated_hours, 0)), 'unassigned'
      from projects.tasks t join projects.rp_task_skills k on k.task_id = t.id and k.tenant_id = p_tenant
     where t.tenant_id = p_tenant and t.done_at is null and cardinality(coalesce(t.assignees, '{}')) = 0
       and coalesce(t.due_date, t.start_date) < v_from + 7 * p_weeks
     group by 1, 2),
  dm as (select skill, wk, sum(h) h from dem group by 1, 2),
  sup as (select s.skill, g.week wk, sum(g.free) h, count(distinct g.user_id) n
            from rp_g g join projects.rp_person_skills s on s.tenant_id = p_tenant and s.user_id = g.user_id and s.level >= 2
           group by 1, 2),
  fc as (select dm.skill, dm.wk, round(dm.h, 1) demand, round(coalesce(sup.h, 0), 1) supply, coalesce(sup.n, 0) people
           from dm left join sup on sup.skill = dm.skill and sup.wk = dm.wk),
  sk as (select skill from projects.rp_person_skills where tenant_id = p_tenant
         union select skill from projects.rp_task_skills where tenant_id = p_tenant
         union select skill from projects.rp_demand where tenant_id = p_tenant),
  gaps as (
    select sk.skill,
           (select count(*) from projects.rp_person_skills s where s.tenant_id = p_tenant and s.skill = sk.skill and s.level >= 3) strong,
           (select count(*) from projects.rp_person_skills s where s.tenant_id = p_tenant and s.skill = sk.skill and s.level >= 2) able,
           (select count(*) from projects.rp_task_skills k join projects.tasks t on t.id = k.task_id
             where k.tenant_id = p_tenant and k.skill = sk.skill and t.done_at is null) open_tasks,
           (select count(*) from projects.rp_task_skills k join projects.tasks t on t.id = k.task_id
             where k.tenant_id = p_tenant and k.skill = sk.skill and t.done_at is null
               and not exists (select 1 from projects.rp_person_skills s where s.tenant_id = p_tenant and s.skill = k.skill and s.level >= k.min_level)) nobody,
           coalesce((select sum(greatest(fc.demand - fc.supply, 0)) from fc where fc.skill = sk.skill), 0) short_hours
      from sk),
  bench as (
    select g.user_id, max(g.name) name, sum(g.cap) cap, sum(g.booked) booked, sum(g.free) free
      from rp_g g where g.week < v_from + 14 group by g.user_id
    having sum(g.cap) > 0 and sum(g.booked) < 0.5 * sum(g.cap)),
  ob as (
    select g.user_id, g.name, g.week, g.booked - g.cap over_h from rp_g g where g.booked > g.cap + 0.05),
  mv as (
    select o.name from_name, o.week, l.task_id, t.title, round(l.hours, 1) hours, c.user_id to_id, c.name to_name, c.free,
           row_number() over (partition by o.user_id, o.week, l.task_id order by c.free desc) rn
      from ob o
      join projects.rp8301_load(p_tenant, v_from, p_weeks) l on l.user_id = o.user_id and l.week = o.week
      join projects.tasks t on t.id = l.task_id
      join rp_g c on c.week = o.week and c.user_id <> o.user_id and c.free >= l.hours and not (c.user_id = any(t.assignees))
      join projects.rp8301_fits(p_tenant, l.task_id) f on f.user_id = c.user_id and f.met = f.needed)
  select jsonb_build_object(
    'from', v_from, 'weeks', p_weeks, 'is_manager', v_mgr,
    'availability', coalesce((select jsonb_agg(jsonb_build_object('user_id', x.user_id, 'name', x.name, 'weeks',
        (select jsonb_agg(jsonb_build_object('week', g.week, 'cap', g.cap, 'booked', g.booked, 'unplanned', g.unplanned, 'free', g.free,
                 'confidence', case when g.week < v_from + 14 then 'high' when g.week < v_from + 28 then 'medium' else 'low' end)
                 order by g.week) from rp_g g where g.user_id = x.user_id)) order by x.name)
      from (select distinct user_id, name from rp_g) x), '[]'::jsonb),
    'forecast', coalesce((select jsonb_agg(jsonb_build_object('skill', skill, 'week', wk, 'demand', demand, 'supply', supply,
        'people', people, 'short', greatest(demand - supply, 0)) order by skill, wk) from fc), '[]'::jsonb),
    'gaps', coalesce((select jsonb_agg(jsonb_build_object('skill', skill, 'strong', strong, 'able', able, 'open_tasks', open_tasks,
        'no_one_qualified', nobody, 'short_hours', short_hours,
        'level', case when nobody > 0 or (able = 0 and open_tasks > 0) or short_hours > 0 then 'gap'
                      when able = 1 then 'thin' else 'ok' end,
        'why', concat_ws(' ',
          case when nobody > 0 then nobody || ' open task(s) need a level no one has.' end,
          case when short_hours > 0 then 'Demand is ' || short_hours || 'h more than free hours in the next ' || p_weeks || ' weeks.' end,
          case when able = 1 then 'Only one person can do this; if they are away, work stops.' end,
          case when able = 0 then 'No one is level 2 or more.' end,
          case when nobody = 0 and short_hours = 0 and able > 1 then able || ' people can do this and there is enough time.' end))
        order by (nobody > 0 or short_hours > 0) desc, able, skill) from gaps), '[]'::jsonb),
    'bench', coalesce((select jsonb_agg(jsonb_build_object('user_id', b.user_id, 'name', b.name, 'cap', b.cap, 'booked', b.booked,
        'free', b.free, 'booked_pct', round(100 * b.booked / b.cap),
        'idle_cost', case when v_mgr then round(b.free * coalesce(projects.hourly_cost(p_tenant, b.user_id), 0), 2) end,
        'skills', coalesce((select jsonb_agg(s.skill || ' ' || s.level order by s.level desc) from projects.rp_person_skills s
                             where s.tenant_id = p_tenant and s.user_id = b.user_id), '[]'::jsonb),
        'could_take', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'title', t.title))
            from (select t.id, t.title from projects.tasks t join projects.rp8301_fits(p_tenant, t.id) f on f.user_id = b.user_id
                   where t.tenant_id = p_tenant and t.done_at is null and cardinality(coalesce(t.assignees, '{}')) = 0
                     and f.needed > 0 and f.met = f.needed order by t.due_date nulls last limit 5) t), '[]'::jsonb))
        order by b.booked / b.cap, b.name) from bench b), '[]'::jsonb),
    'moves', coalesce((select jsonb_agg(jsonb_build_object('week', week, 'task_id', task_id, 'task', title, 'hours', hours,
        'from', from_name, 'to', to_name,
        'why', from_name || ' is over-booked that week; ' || to_name || ' has ' || free || 'h free and has the skills the task needs.')
        order by week, from_name) from (select * from mv where rn = 1 limit 50) z), '[]'::jsonb))
  into v_out;
  return v_out;
end $$;

-- Cost of people's time over the last N days. Managers only.
create or replace function projects.rp_cost(p_tenant uuid, p_days int default 90)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_from date; v_weeks numeric;
begin
  perform projects.require_member(p_tenant);
  if not projects.is_manager(p_tenant) then raise exception 'Only managers can see people costs' using errcode = '42501'; end if;
  p_days := least(greatest(coalesce(p_days, 90), 7), 365);
  v_from := current_date - p_days + 1; v_weeks := p_days / 7.0;
  return (
    with e as (
      select x.user_id, sum(x.hours) h, sum(x.hours) filter (where coalesce(x.billable, false)) bh
        from projects.time_entries x
       where x.tenant_id = p_tenant and x.status <> 'rejected' and x.entry_date between v_from and current_date
       group by x.user_id),
    p as (
      select m.user_id, coalesce(u.raw_user_meta_data->>'full_name', u.email::text) name,
             coalesce(e.h, 0) h, coalesce(e.bh, 0) bh, projects.hourly_cost(p_tenant, m.user_id) rate
        from public.tenant_members m join auth.users u on u.id = m.user_id
        left join e on e.user_id = m.user_id where m.tenant_id = p_tenant),
    c as (
      select p.*, round(40 * v_weeks, 1) cap, round(p.h * coalesce(p.rate, 0), 2) cost,
             round(p.bh * coalesce(p.rate, 0), 2) billable_cost,
             round(greatest(40 * v_weeks - p.h, 0) * coalesce(p.rate, 0), 2) idle_cost
        from p)
    select jsonb_build_object('from', v_from, 'days', p_days,
      'totals', jsonb_build_object('hours', coalesce(sum(h), 0), 'billable_hours', coalesce(sum(bh), 0),
        'cost', coalesce(sum(cost), 0), 'billable_cost', coalesce(sum(billable_cost), 0), 'idle_cost', coalesce(sum(idle_cost), 0),
        'no_rate', count(*) filter (where rate is null)),
      'people', coalesce(jsonb_agg(jsonb_build_object('user_id', user_id, 'name', name, 'hours', round(h, 1),
        'billable_hours', round(bh, 1), 'billable_pct', case when h > 0 then round(100 * bh / h) end, 'rate', rate,
        'cost', cost, 'non_billable_cost', cost - billable_cost, 'idle_cost', idle_cost,
        'used_pct', case when cap > 0 then round(100 * h / cap) end) order by cost desc, name), '[]'::jsonb))
    from c);
end $$;

revoke all on function projects.rp8301_cap(uuid, date, int), projects.rp8301_load(uuid, date, int),
  projects.rp8301_grid(uuid, date, int), projects.rp8301_fits(uuid, uuid) from public, anon, authenticated;
revoke all on function projects.rp_match(uuid, uuid), projects.rp_plan(uuid, int), projects.rp_cost(uuid, int) from public, anon;
grant execute on function projects.rp_match(uuid, uuid), projects.rp_plan(uuid, int), projects.rp_cost(uuid, int) to authenticated;
