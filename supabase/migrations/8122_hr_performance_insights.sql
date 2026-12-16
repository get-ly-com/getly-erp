-- 8122 Performance insights: calibration, trends and the link to pay.
--
-- Read-only rules over appraisals (721), goals (133) and pay (023 hr.compensation). Nothing is changed.
--
-- Calibration (one review cycle, owners and admins): per reviewer, how their completed manager ratings compare with
-- everyone else's in the same cycle.
--   gap        reviewer average minus the average of all other reviewers' ratings.
--   flag       "generous" when gap >= +0.5, "tough" when gap <= -0.5, "all the same" when 3+ ratings have no spread
--              (every person got the same score), else "in line". Needs 3+ completed ratings to flag at all.
--   self gap   average of (self rating - manager rating) for their people: large gaps mean expectations differ.
--
-- Trends (owners and admins see everyone, managers see their reports): each person's manager rating over their last
-- three closed or open cycles, plus goals done in the last 12 months.
--   trend      up when the latest rating is 1+ above the one before, down when 1+ below, else steady.
--   watch      down, or two cycles in a row at 2 or lower.
--
-- Pay link (one cycle, owners and admins): a suggested raise from a simple merit grid, shown next to where the
-- person's pay sits against others with the same job title.
--   position   pay / median pay for the same job title and pay type (needs 2+ people with that title).
--   grid       rating 5: 6%, 4: 4%, 3: 2.5%, 2: 0%, 1: 0%; plus 1 point when position < 0.9 and rating >= 4,
--              minus 1 point (not below 0) when position > 1.1. A suggestion only, never applied.

create or replace function hr.pi8122_calibration(p_tenant uuid, p_cycle uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not hr.is_manager(p_tenant) then raise exception 'Only owners and admins can see calibration' using errcode = '42501'; end if;
  if not exists (select 1 from hr.review_cycles where id = p_cycle and tenant_id = p_tenant) then raise exception 'That review cycle was not found'; end if;
  return coalesce((
    with a as (
      select coalesce(a.reviewer_id, e.manager_id) rid, a.manager_rating mr, a.self_rating sr
        from hr.appraisals a join hr.employees e on e.id = a.employee_id
       where a.tenant_id = p_tenant and a.cycle_id = p_cycle and a.manager_rating is not null),
    r as (
      select a.rid, count(*) n, round(avg(a.mr), 2) avg_r, min(a.mr) lo, max(a.mr) hi,
             round(avg(a.sr - a.mr) filter (where a.sr is not null), 2) self_gap,
             (select round(avg(b.mr), 2) from a b where b.rid is distinct from a.rid) others
        from a group by a.rid),
    f as (
      select r.*, round(r.avg_r - r.others, 2) gap,
             case when r.n < 3 or r.others is null then 'too_few'
                  when r.lo = r.hi then 'flat'
                  when r.avg_r - r.others >= 0.5 then 'generous'
                  when r.avg_r - r.others <= -0.5 then 'tough' else 'in_line' end flag
        from r)
    select jsonb_build_object(
      'overall', (select round(avg(mr), 2) from a), 'rated', (select count(*) from a),
      'spread', (select jsonb_object_agg(x.mr, x.n) from (select mr, count(*) n from a group by mr) x),
      'reviewers', coalesce(jsonb_agg(jsonb_build_object('reviewer', coalesce(hr.person_name(f.rid), 'No reviewer'), 'rated', f.n,
        'average', f.avg_r, 'others', f.others, 'gap', f.gap, 'self_gap', f.self_gap, 'flag', f.flag,
        'why', case f.flag
          when 'too_few' then 'Fewer than 3 finished ratings, or no one else to compare with, so no flag.'
          when 'flat' then 'All ' || f.n || ' people got the same score (' || f.lo || '). Check the ratings tell people apart.'
          when 'generous' then 'Average ' || f.avg_r || ' against ' || f.others || ' from other reviewers: ' || f.gap || ' higher.'
          when 'tough' then 'Average ' || f.avg_r || ' against ' || f.others || ' from other reviewers: ' || abs(f.gap) || ' lower.'
          else 'Average ' || f.avg_r || ' is close to the ' || f.others || ' from other reviewers.' end ||
          case when abs(coalesce(f.self_gap, 0)) >= 1 then ' People rated themselves ' || abs(f.self_gap) ||
            case when f.self_gap > 0 then ' higher' else ' lower' end || ' on average, so talk about expectations.' else '' end)
        order by abs(coalesce(f.gap, 0)) desc), '[]'::jsonb))
    from f), jsonb_build_object('overall', null, 'rated', 0, 'spread', null, 'reviewers', '[]'::jsonb));
end $$;

create or replace function hr.pi8122_trends(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_admin boolean := hr.is_manager(p_tenant); v_me uuid;
begin
  if not hr.is_member(p_tenant) then raise exception 'You are not a member of this workspace' using errcode = '42501'; end if;
  select id into v_me from hr.employees where tenant_id = p_tenant and user_id = auth.uid() limit 1;
  return coalesce((
    with p as (
      select e.id, e.job_title from hr.employees e
       where e.tenant_id = p_tenant and e.end_date is null and (v_admin or (v_me is not null and e.manager_id = v_me))),
    h as (
      select a.employee_id, c.name cycle, c.period_end, a.manager_rating r,
             row_number() over (partition by a.employee_id order by c.period_end desc) rn
        from hr.appraisals a join hr.review_cycles c on c.id = a.cycle_id
       where a.tenant_id = p_tenant and c.status <> 'draft' and a.manager_rating is not null and a.employee_id in (select id from p)),
    g as (
      select g.employee_id, count(*) filter (where g.status = 'done') done, count(*) total
        from hr.goals g where g.tenant_id = p_tenant and g.created_at > now() - interval '12 months' and g.employee_id in (select id from p)
       group by g.employee_id),
    t as (
      select p.id, p.job_title,
             (select jsonb_agg(jsonb_build_object('cycle', h.cycle, 'rating', h.r) order by h.period_end) from h where h.employee_id = p.id and h.rn <= 3) hist,
             (select h.r from h where h.employee_id = p.id and h.rn = 1) last_r,
             (select h.r from h where h.employee_id = p.id and h.rn = 2) prev_r,
             coalesce(g.done, 0) done, coalesce(g.total, 0) total
        from p left join g on g.employee_id = p.id)
    select jsonb_agg(jsonb_build_object('id', t.id, 'name', hr.person_name(t.id), 'job_title', t.job_title, 'history', coalesce(t.hist, '[]'::jsonb),
      'latest', t.last_r, 'goals_done', t.done, 'goals_total', t.total,
      'trend', case when t.prev_r is null then 'new' when t.last_r - t.prev_r >= 1 then 'up' when t.prev_r - t.last_r >= 1 then 'down' else 'steady' end,
      'watch', (t.prev_r is not null and (t.prev_r - t.last_r >= 1 or (t.last_r <= 2 and t.prev_r <= 2))),
      'why', case when t.last_r is null then 'No finished appraisal yet.'
                  when t.prev_r is null then 'One rating so far (' || t.last_r || ' of 5).'
                  else 'Rated ' || t.prev_r || ' then ' || t.last_r || ' of 5.' end ||
             case when t.total > 0 then ' ' || t.done || ' of ' || t.total || ' goals done in the last 12 months.' else '' end)
      order by (t.prev_r is not null and (t.prev_r - t.last_r >= 1 or (t.last_r <= 2 and t.prev_r <= 2))) desc, hr.person_name(t.id))
    from t), '[]'::jsonb);
end $$;

create or replace function hr.pi8122_pay_link(p_tenant uuid, p_cycle uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not hr.is_manager(p_tenant) then raise exception 'Only owners and admins can see pay' using errcode = '42501'; end if;
  if not exists (select 1 from hr.review_cycles where id = p_cycle and tenant_id = p_tenant) then raise exception 'That review cycle was not found'; end if;
  return coalesce((
    with base as (
      select e.id, e.job_title, c.pay_type, c.amount, a.manager_rating r
        from hr.appraisals a join hr.employees e on e.id = a.employee_id
        left join hr.compensation c on c.employee_id = e.id and c.tenant_id = p_tenant
       where a.tenant_id = p_tenant and a.cycle_id = p_cycle and a.manager_rating is not null and e.end_date is null),
    med as (
      select e.job_title, c.pay_type, count(*) n, percentile_cont(0.5) within group (order by c.amount) m
        from hr.employees e join hr.compensation c on c.employee_id = e.id
       where e.tenant_id = p_tenant and e.end_date is null and c.amount > 0 and e.job_title is not null
       group by e.job_title, c.pay_type),
    x as (
      select b.*, case when md.n >= 2 and md.m > 0 and b.amount > 0 then round((b.amount / md.m)::numeric, 2) end pos,
             (case b.r when 5 then 6 when 4 then 4 when 3 then 2.5 else 0 end)::numeric grid
        from base b left join med md on md.job_title = b.job_title and md.pay_type = b.pay_type),
    y as (
      select x.*, greatest(0, x.grid + case when x.pos < 0.9 and x.r >= 4 then 1 when x.pos > 1.1 then -1 else 0 end) pct from x)
    select jsonb_agg(jsonb_build_object('id', y.id, 'name', hr.person_name(y.id), 'job_title', y.job_title, 'rating', y.r,
      'pay_type', y.pay_type, 'pay', y.amount, 'position', y.pos, 'suggested_pct', y.pct,
      'suggested_pay', case when y.amount > 0 then round(y.amount * (1 + y.pct / 100), 2) end,
      'why', 'Rated ' || y.r || ' of 5, so the grid gives ' || y.grid || '%.' ||
        case when y.amount is null or y.amount = 0 then ' No pay recorded, so no amount is suggested.'
             when y.pos is null then ' Too few people share the job title to compare pay.'
             when y.pos < 0.9 and y.r >= 4 then ' Pay is ' || round((1 - y.pos) * 100) || '% below others in the same job, so 1 point added.'
             when y.pos > 1.1 then ' Pay is ' || round((y.pos - 1) * 100) || '% above others in the same job, so 1 point taken off.'
             else ' Pay is in line with others in the same job.' end)
      order by y.pct desc, hr.person_name(y.id))
    from y), '[]'::jsonb);
end $$;

revoke all on function hr.pi8122_calibration(uuid, uuid), hr.pi8122_trends(uuid), hr.pi8122_pay_link(uuid, uuid) from public, anon;
grant execute on function hr.pi8122_calibration(uuid, uuid), hr.pi8122_trends(uuid), hr.pi8122_pay_link(uuid, uuid) to authenticated;
