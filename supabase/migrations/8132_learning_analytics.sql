-- 8132 Learning analytics.
--
-- How training is going, from data already kept (learning.assignments, learning.attempts, learning.certificates,
-- learning.courses, hr.departments from 066/023): totals, on-time completion rate, overdue, average quiz score and
-- first-try pass rate, completions per month for the last 12 months, and the same figures per course and per
-- department. Read only, rules only, no new tables. Owners and admins only.

create or replace function learning.analytics(p_tenant uuid, p_months int default 12)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_from date := (date_trunc('month', current_date) - make_interval(months => greatest(1, least(coalesce(p_months, 12), 36)) - 1))::date;
begin
  perform learning.require_manager(p_tenant);
  return (
    with a as (
      select x.*, (x.status = 'completed') done,
             (x.status = 'completed' and x.completed_at::date <= x.due_date) on_time,
             (x.status = 'assigned' and x.due_date < current_date) overdue
        from learning.assignments x where x.tenant_id = p_tenant and x.status <> 'cancelled'),
    tries as (
      select t.assignment_id, t.score, t.passed, row_number() over (partition by t.assignment_id order by t.taken_at) n
        from learning.attempts t where t.tenant_id = p_tenant)
    select jsonb_build_object(
      'from', v_from,
      'totals', (select jsonb_build_object(
          'given', count(*), 'done', count(*) filter (where done), 'open', count(*) filter (where status = 'assigned'),
          'overdue', count(*) filter (where overdue),
          'on_time_pct', case when count(*) filter (where done) > 0
                              then round(100.0 * count(*) filter (where on_time) / count(*) filter (where done)) end,
          'avg_days', round(avg(extract(epoch from (completed_at - assigned_at)) / 86400) filter (where done), 1))
        from a),
      'quiz', (select jsonb_build_object('attempts', count(*), 'avg_score', round(avg(score)),
          'first_try_pass_pct', case when count(*) filter (where n = 1) > 0
                                     then round(100.0 * count(*) filter (where n = 1 and passed) / count(*) filter (where n = 1)) end)
        from tries),
      'certificates_active', (select count(*) from learning.certificates c
        where c.tenant_id = p_tenant and (c.expires_on is null or c.expires_on >= current_date)),
      'by_month', coalesce((select jsonb_agg(jsonb_build_object('month', to_char(m, 'YYYY-MM'),
          'done', (select count(*) from a where done and date_trunc('month', completed_at) = m),
          'given', (select count(*) from a where date_trunc('month', assigned_at) = m)) order by m)
        from generate_series(v_from::timestamp, date_trunc('month', current_date)::timestamp, interval '1 month') m), '[]'::jsonb),
      'by_course', coalesce((select jsonb_agg(r order by r->>'title') from (
          select jsonb_build_object('id', co.id, 'title', co.title, 'given', count(a.id), 'done', count(a.id) filter (where a.done),
                 'overdue', count(a.id) filter (where a.overdue),
                 'done_pct', case when count(a.id) > 0 then round(100.0 * count(a.id) filter (where a.done) / count(a.id)) end,
                 'avg_score', (select round(avg(t.score)) from tries t join a a2 on a2.id = t.assignment_id where a2.course_id = co.id)) r
            from learning.courses co left join a on a.course_id = co.id
           where co.tenant_id = p_tenant and co.status <> 'archived'
           group by co.id, co.title) q), '[]'::jsonb),
      'by_department', coalesce((select jsonb_agg(r order by r->>'department') from (
          select jsonb_build_object('department', coalesce(d.name, 'No department'), 'given', count(*),
                 'done', count(*) filter (where a.done), 'overdue', count(*) filter (where a.overdue),
                 'done_pct', round(100.0 * count(*) filter (where a.done) / count(*))) r
            from a join hr.employees e on e.id = a.employee_id left join hr.departments d on d.id = e.department_id
           group by d.name) q), '[]'::jsonb));
end $$;

revoke all on function learning.analytics(uuid, int) from public, anon;
grant execute on function learning.analytics(uuid, int) to authenticated;
