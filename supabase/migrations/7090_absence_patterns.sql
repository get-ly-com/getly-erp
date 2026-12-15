-- 7090 Absence patterns.
--
-- Shows staff whose short sick spells often sit right next to a weekend (the company's rest days) or a public holiday, so a
-- manager can look at them. It is a pattern to review, not a finding: many genuine reasons produce it (a weekly treatment,
-- childcare, a disability, a long-term condition). The card says so.
--
-- Reused, not rebuilt:
--   hr.people_report (Bradford factor)  the same sick leave rule: approved hr.leave_requests whose leave type name matches
--                                       sick|ill|medical|absen|unwell, over the last 52 weeks, and the same access check
--                                       (owners, admins, HR managers). Bradford scores how often; this asks only *when*.
--   hr.overtime_cfg(...).rest_days      the company's rest days, the same ones the people report uses (not a fixed Sat/Sun).
--   hr.holidays                         the company holiday calendar.
-- Not repeated:
--   Leave liability (6030) values unused paid leave; Paid vs Attended (6890) finds paid days with no attendance and no leave;
--   Holiday impact (6140) plans staffing for coming holidays. None of them looks at when sick leave falls.
--
-- Rule, per person, last 52 weeks:
--   short spell     an approved sick request of at most 3 days (longer illness naturally runs into a weekend, so it is left out).
--   next to a break the day before the spell starts or the day after it ends is a rest day or a holiday.
--   expected share  how many of the company's working days in the window sit next to a break (for Mon-Fri with no holidays: 2 of 5,
--                   40%). This is what you would see if sick days fell at random.
--   flagged         3 or more short spells next to a break AND that share is at least 70% and at least 25 points above expected.
-- Rules only, no AI. Read only: no new tables.

-- Short sick spells of one company in a window, each marked next to a break or not. Internal: no role check.
create or replace function hr.ap7090_spells(p_tenant uuid, p_from date, p_to date)
returns table (employee_id uuid, start_date date, end_date date, days numeric, near_break boolean, break_kind text)
language sql stable security definer set search_path to '' as $$
  with rest as (select coalesce((hr.overtime_cfg(p_tenant)).rest_days, array[6, 7]) r),
  s as (
    select l.employee_id, l.start_date, l.end_date, l.days
      from hr.leave_requests l
      join hr.leave_types t on t.id = l.leave_type_id and t.tenant_id = p_tenant and t.name ~* '(sick|ill|medical|absen|unwell)'
     where l.tenant_id = p_tenant and l.status = 'approved'
       and l.start_date between p_from and p_to and l.end_date >= l.start_date and l.days <= 3
  )
  select s.employee_id, s.start_date, s.end_date, s.days,
         (b.before_kind is not null or b.after_kind is not null),
         coalesce(b.before_kind, b.after_kind)
    from s, rest,
    lateral (select
      case when exists (select 1 from hr.holidays h where h.tenant_id = p_tenant and h.holiday_date = s.start_date - 1) then 'holiday'
           when extract(isodow from s.start_date - 1)::int = any (rest.r) then 'weekend' end before_kind,
      case when exists (select 1 from hr.holidays h where h.tenant_id = p_tenant and h.holiday_date = s.end_date + 1) then 'holiday'
           when extract(isodow from s.end_date + 1)::int = any (rest.r) then 'weekend' end after_kind) b
$$;

-- Share of working days in a window that sit next to a rest day or holiday. Internal.
create or replace function hr.ap7090_expected(p_tenant uuid, p_from date, p_to date)
returns numeric language sql stable security definer set search_path to '' as $$
  with rest as (select coalesce((hr.overtime_cfg(p_tenant)).rest_days, array[6, 7]) r),
  d as (
    select g::date d,
      (extract(isodow from g)::int = any (rest.r)
        or exists (select 1 from hr.holidays h where h.tenant_id = p_tenant and h.holiday_date = g::date)) off
      from rest, generate_series(p_from - 1, p_to + 1, interval '1 day') g
  ), w as (
    select d.d, d.off, lag(d.off) over (order by d.d) prev_off, lead(d.off) over (order by d.d) next_off from d
  )
  select case when count(*) filter (where not off) > 0
    then round(100.0 * count(*) filter (where not off and (prev_off or next_off)) / count(*) filter (where not off), 1) end
    from w where w.d between p_from and p_to
$$;

-- The whole answer for one company. Internal: callers are absence_patterns (checks access) and the daily job.
create or replace function hr.ap7090_build(p_tenant uuid, p_today date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_from date := p_today - 364; v_exp numeric; v_people jsonb; v_n int; v_short int; v_sentence text;
begin
  v_exp := coalesce(hr.ap7090_expected(p_tenant, v_from, p_today), 40);

  with s as (select * from hr.ap7090_spells(p_tenant, v_from, p_today)),
  p as (
    select s.employee_id, count(*) spells, count(*) filter (where s.near_break) near,
           count(*) filter (where s.break_kind = 'weekend') near_weekend, count(*) filter (where s.break_kind = 'holiday') near_holiday,
           sum(s.days) days, round(100.0 * count(*) filter (where s.near_break) / count(*), 1) pct,
           (array_agg(s.start_date order by s.start_date desc) filter (where s.near_break))[1:5] recent
      from s group by s.employee_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'employee_id', p.employee_id, 'name', btrim(e.first_name || ' ' || coalesce(e.last_name, '')), 'job_title', e.job_title,
           'short_spells', p.spells, 'near_break', p.near, 'near_weekend', p.near_weekend, 'near_holiday', p.near_holiday,
           'days', p.days, 'pct', p.pct, 'recent', to_jsonb(p.recent))
           order by p.near desc, p.pct desc, e.first_name), '[]'::jsonb),
         count(*)
    into v_people, v_n
    from p join hr.employees e on e.id = p.employee_id and e.tenant_id = p_tenant
   where p.near >= 3 and p.pct >= 70 and p.pct >= v_exp + 25
     and (e.end_date is null or e.end_date >= p_today);

  select count(*) into v_short from hr.ap7090_spells(p_tenant, v_from, p_today);

  v_sentence := case
    when v_short = 0 then 'No short sick spells in the last 52 weeks.'
    when v_n = 0 then format('No pattern stands out: %s short sick %s in the last 52 weeks, none clustering next to weekends or holidays.',
                             v_short, case when v_short = 1 then 'spell' else 'spells' end)
    else format('%s %s short sick spells that mostly fall next to a weekend or holiday (by chance you would expect about %s%%). Worth a supportive conversation, not a conclusion.',
                v_n, case when v_n = 1 then 'person has' else 'people have' end, trim_scale(v_exp)) end;

  return jsonb_build_object('from', v_from, 'to', p_today, 'expected_pct', v_exp, 'short_spells', v_short,
    'people', v_people, 'count', v_n, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function hr.absence_patterns(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform access.check(p_tenant, true, hr.overtime_role(p_tenant) = 'hr', 'Only owners, admins and HR managers can see absence patterns');
  return hr.ap7090_build(p_tenant, current_date);
end $$;

-- Daily: tell owners and admins once a month when anyone shows the pattern. No names in the notification.
create or replace function hr.ap7090_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct l.tenant_id from hr.leave_requests l
      join hr.leave_types lt on lt.id = l.leave_type_id and lt.name ~* '(sick|ill|medical|absen|unwell)'
     where l.status = 'approved' and l.start_date >= current_date - 60
  loop
    begin
      g := hr.ap7090_build(t.tenant_id, current_date);
      if (g->>'count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Absence patterns to review', g->>'sentence',
               '/dashboard/hr/reports#absence-patterns', 'absence_patterns:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role in ('owner', 'admin')
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function hr.ap7090_spells(uuid, date, date), hr.ap7090_expected(uuid, date, date),
  hr.ap7090_build(uuid, date), hr.ap7090_notify_all() from public, anon, authenticated;
revoke all on function hr.absence_patterns(uuid) from public, anon;
grant execute on function hr.absence_patterns(uuid) to authenticated;

select cron.schedule('absence-patterns-daily', '57 13 * * *', 'select hr.ap7090_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'absence-patterns-daily');
