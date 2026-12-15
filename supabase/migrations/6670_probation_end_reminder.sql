-- 6670 Probation end reminder.
--
-- Staff whose probation ends in the next 30 days, or whose probation has already ended and nobody decided anything.
-- Reuses hr.employment_terms.probation_end_date (set from the employee page by hr.set_probation) and hr.employees.
-- hr.upcoming_dates already lists "probation ends" inside the "Coming up" table, but only forward, and it never says that a
-- date has gone by with no decision; this adds the overdue half, the default for people with no record, and a notification.
--
-- What "decision recorded" means. There is no confirm/extend table. The two decisions both change the same field:
--   confirm  = the owner clears the probation end date (hr.set_probation with an empty date)
--   extend   = the owner moves the date to a later day
-- so a date that is still set and is already in the past means nobody decided. A row that exists with an empty date is a
-- recorded "no probation / confirmed" and is never listed.
--
-- People with no hr.employment_terms row at all have never had probation looked at. For them the end is worked out as hire
-- date + the default probation length (hr.prb_default_months(): 3 months). There is no country-pack probation field in the
-- schema, so the one default is used for every country; change that one function to change it. Those inferred rows are only
-- shown from 30 days before the inferred end until 30 days after it (older ones are not nagged), and are marked basis
-- 'hire_date_default'. Recorded dates that passed are shown for up to 365 days. People who have left are never listed.
-- Rules only, no AI. Owners and admins only.

create or replace function hr.prb_default_months() returns int
language sql immutable set search_path to '' as $$ select 3 $$;

-- The whole answer for one company. No role check: callers are probation_end_reminder (checks) and the daily job.
create or replace function hr.prb_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_m int := hr.prb_default_months();
  v_people jsonb; v_soon int; v_late int; v_sentence text;
begin
  with c as (
    select e.id, btrim(e.first_name || ' ' || e.last_name) as name, e.job_title,
           coalesce(t.probation_end_date, (e.start_date + make_interval(months => v_m))::date) as ends_on,
           case when t.employee_id is null then 'hire_date_default' else 'recorded' end as basis
      from hr.employees e
      left join hr.employment_terms t on t.employee_id = e.id and t.tenant_id = p_tenant
     where e.tenant_id = p_tenant
       and e.start_date <= p_today
       and (e.end_date is null or e.end_date >= p_today)
       and (t.employee_id is null or t.probation_end_date is not null)
  ), f as (
    select c.*, c.ends_on - p_today as days_left,
           case when c.ends_on >= p_today then 'ending_soon' else 'overdue' end as status
      from c
     where (c.basis = 'recorded' and c.ends_on between p_today - 365 and p_today + 30)
        or (c.basis = 'hire_date_default' and c.ends_on between p_today - 30 and p_today + 30)
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'employee_id', id, 'name', name, 'job_title', job_title, 'probation_end', ends_on,
           'days_left', days_left, 'status', status, 'basis', basis)
         order by (status = 'overdue') desc, ends_on, name) filter (where rn <= 50), '[]'::jsonb),
         count(*) filter (where status = 'ending_soon')::int,
         count(*) filter (where status = 'overdue')::int
    into v_people, v_soon, v_late
    from (select f.*, row_number() over (order by (status = 'overdue') desc, ends_on, name) rn from f) f;

  v_sentence := case
    when v_soon + v_late = 0 then 'No probation periods are ending or waiting for a decision.'
    else concat_ws(' ',
      case when v_late > 0 then format('%s probation period%s already ended with no decision recorded.', v_late, case when v_late = 1 then '' else 's' end) end,
      case when v_soon > 0 then format('%s ending in the next 30 days.', v_soon) end) end;

  return jsonb_build_object('as_of', p_today, 'default_months', v_m, 'ending_soon', v_soon, 'overdue', v_late,
                            'sentence', v_sentence, 'people', v_people);
end $$;

-- What the card calls
create or replace function hr.probation_end_reminder(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if not hr.is_manager(p_tenant) then
    raise exception 'Only owners and admins can do that';
  end if;
  return hr.prb_build(p_tenant, current_date);
end $$;

-- Daily: one note a week to the owners and admins of each company that has something to decide (not repeated each day).
create or replace function hr.prb_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := 'prb:' || to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct e.tenant_id from hr.employees e
     where e.start_date <= current_date and (e.end_date is null or e.end_date >= current_date)
       and exists (select 1 from public.tenant_members m where m.tenant_id = e.tenant_id and m.role in ('owner', 'admin'))
  loop
    begin
      g := hr.prb_build(t.tenant_id, current_date);
      if (g->>'ending_soon')::int + (g->>'overdue')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               case when (g->>'overdue')::int > 0 then 'Probation needs a decision' else 'Probation ending soon' end,
               g->>'sentence', '/dashboard/hr#probation', v_key, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role in ('owner', 'admin')
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function hr.prb_default_months(), hr.prb_build(uuid, date), hr.prb_notify_all() from public, anon, authenticated;
revoke all on function hr.probation_end_reminder(uuid) from public, anon;
grant execute on function hr.probation_end_reminder(uuid) to authenticated;

select cron.schedule('probation-end-reminder-daily', '51 11 * * *', 'select hr.prb_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'probation-end-reminder-daily');
