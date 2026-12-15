-- 7250 Leave not taken.
-- Staff who have taken no leave for 6 months or more. Two risks: burnout (nobody rests) and control (someone who never
-- steps away is never covered by a colleague, so mistakes or fraud in their work are never seen by anyone else).
-- Read only, nothing new is typed in, no new tables:
--   hr.employees + hr.departments   who is active, since when, job title and department
--   hr.leave_requests + leave_types leave taken (approved, not sick), leave booked ahead, requests refused
-- The "leave taken" rule is the same as the leave signal in 5620 staff load (approved, non-sick, ended on or before
-- the day). 5620 scores general load; 6030 values unused days as money. This one lists the people with a long leave gap.
-- Rules, no AI:
--   flagged     active, employed 183+ days, and no leave ended in the last 183 days (or none ever on record)
--   control     job title or department reads as money, buying or stock (finance, accounts, cash, payroll, purchasing,
--               procurement, treasury, billing, credit, store, warehouse, inventory)
--   level       high  = 365+ days without leave, or a control role with nothing booked in the next 60 days
--               watch = everyone else flagged
--   booked      approved or pending leave starting in the next 60 days (shown, it lowers the level only for control roles)
-- Owners and admins (HR managers) only. Never changes a staff record.

-- Internal: the list as of a day. No access check, so no grants.
create or replace function hr.lnt7250_calc(p_tenant uuid, p_asof date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  with emp as (
    select e.id, btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')) name, e.job_title,
           coalesce(d.name, 'No department') department, e.start_date,
           (coalesce(e.job_title, '') || ' ' || coalesce(d.name, ''))
             ~* '(financ|account|cash|payroll|purchas|procure|treasur|billing|credit|store|warehouse|inventor)' control_role
      from hr.employees e left join hr.departments d on d.id = e.department_id
     where e.tenant_id = p_tenant
       and (e.end_date is null or e.end_date > p_asof)
       and (e.start_date is null or e.start_date <= p_asof - 183)
  ),
  lv as (
    select l.employee_id,
           max(l.end_date) filter (where l.status = 'approved' and l.end_date <= p_asof
                                     and coalesce(t.name, '') !~* 'sick') last_leave,
           min(l.start_date) filter (where l.status in ('approved', 'pending') and l.start_date > p_asof
                                       and l.start_date <= p_asof + 60 and coalesce(t.name, '') !~* 'sick') booked_from,
           count(*) filter (where l.status = 'rejected' and l.created_at >= p_asof - 183) refused
      from hr.leave_requests l left join hr.leave_types t on t.id = l.leave_type_id
     where l.tenant_id = p_tenant
     group by l.employee_id
  ),
  f as (
    select e.*, l.last_leave, l.booked_from, coalesce(l.refused, 0) refused,
           p_asof - coalesce(l.last_leave, e.start_date) gap_days
      from emp e left join lv l on l.employee_id = e.id
     where l.last_leave is null or l.last_leave < p_asof - 183
  ),
  lvl as (
    select f.*,
           case when coalesce(gap_days, 9999) >= 365 or (control_role and booked_from is null) then 'high' else 'watch' end level
      from f
  )
  select jsonb_build_object(
      'as_of', p_asof,
      'people', coalesce(jsonb_agg(jsonb_build_object(
          'id', id, 'name', name, 'job_title', job_title, 'department', department, 'level', level,
          'last_leave', last_leave, 'days_without_leave', gap_days, 'never_on_record', last_leave is null,
          'control_role', control_role, 'booked_from', booked_from, 'refused_6m', refused,
          'reasons', (select coalesce(jsonb_agg(r), '[]'::jsonb) from unnest(array[
              case when last_leave is null and gap_days is not null then 'no leave on record in ' || gap_days || ' days of service'
                   when last_leave is null then 'no leave on record'
                   else gap_days || ' days since last leave' end,
              case when control_role then 'handles money, buying or stock' end,
              case when refused > 0 then refused || ' leave request(s) refused in 6 months' end,
              case when booked_from is not null then 'leave booked from ' || to_char(booked_from, 'DD Mon') end]) r
              where r is not null))
        order by (level = 'high') desc, gap_days desc nulls first, name), '[]'::jsonb),
      'summary', jsonb_build_object('flagged', count(*), 'high', count(*) filter (where level = 'high'),
          'control', count(*) filter (where control_role), 'over_year', count(*) filter (where coalesce(gap_days, 9999) >= 365),
          'booked', count(*) filter (where booked_from is not null)))
    into v_out
    from lvl;
  return v_out;
end $$;

-- What the card calls. Owners and admins only.
create or replace function hr.lnt7250_leave_not_taken(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if not hr.is_manager(p_tenant) or access.gate(p_tenant, 'hr.view') = 'deny' then
    raise exception 'Only owners and admins can see leave not taken' using errcode = '42501';
  end if;
  return hr.lnt7250_calc(p_tenant, current_date);
end $$;

-- Daily 14:45 UTC: once a month per company, tell owners and admins when anyone is at the high level.
create or replace function hr.lnt7250_warn_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; v jsonb; n int := 0; v_names text;
begin
  for t in select distinct e.tenant_id from hr.employees e
            where e.end_date is null
              and exists (select 1 from public.tenant_members m where m.tenant_id = e.tenant_id and m.role in ('owner', 'admin'))
  loop
    begin
      v := hr.lnt7250_calc(t.tenant_id, current_date);
      continue when coalesce((v->'summary'->>'high')::int, 0) = 0;
      select string_agg(x->>'name', ', ') into v_names
        from (select x from jsonb_array_elements(v->'people') x where x->>'level' = 'high' limit 5) q;
      insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
      select t.tenant_id, m.user_id,
             (v->'summary'->>'high') || ' staff with no leave in a long time',
             left(format('%s of %s people without leave for 6+ months need a break or cover (%s in roles that handle money or stock): %s.',
                  v->'summary'->>'high', v->'summary'->>'flagged', v->'summary'->>'control', v_names), 2000),
             '/dashboard/hr#leave-not-taken', 'lnt7250:' || to_char(current_date, 'YYYY-MM'), 'insights'
        from public.tenant_members m where m.tenant_id = t.tenant_id and m.role in ('owner', 'admin')
      on conflict do nothing;
      n := n + 1;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function hr.lnt7250_calc(uuid, date), hr.lnt7250_warn_all() from public, anon, authenticated;
revoke all on function hr.lnt7250_leave_not_taken(uuid) from public, anon;
grant execute on function hr.lnt7250_leave_not_taken(uuid) to authenticated;

select cron.schedule('leave-not-taken-daily', '45 14 * * *', 'select hr.lnt7250_warn_all()')
 where not exists (select 1 from cron.job where jobname = 'leave-not-taken-daily');
