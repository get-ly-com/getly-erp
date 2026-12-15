-- 7430 Pay Equity Gaps.
--
-- "Are people doing the same job on the same grade paid fairly against each other?" Current staff are put in peer groups
-- by job title, grade and employment type (full-time is never compared with part-time). Each group of 3 or more shows the
-- lowest, middle (median) and highest annual pay and the spread, and anyone paid more than 20% below or above the group
-- median is listed to review. Groups of 1-2 are skipped: there is no fair middle to compare with, and it would expose one
-- person's pay against one other.
--
-- Fairness by design: only role, grade and employment type are used. No gender, nationality, age, religion, marital
-- status or any other protected attribute is read, joined or shown. Rules only, no AI. Report only: nothing is changed.
--
-- Reuses what exists (no new tables):
--   comp.people        annual pay (comp.annual: hourly x hours x 52), grade from comp.positions or the job level, band
--   comp.require_payroll  owners and admins (HR), plus accountants when the company lets them run payroll
--   crm.notifications  deduplicated once a month per person
-- Related but different: the compensation page (comp.people compa/penetration) compares each person with the grade BAND
-- someone typed in; this compares people with their actual PEERS and works without any bands. 7320 minimum wage checks pay
-- against the country floor; 6540 payroll bridge explains run-to-run change. All functions here are comp.pe7430_*.

-- Peer groups: one row per current employee with pay, with their group's figures
create or replace function comp.pe7430_rows(p_tenant uuid)
returns table (employee_id uuid, name text, job_title text, grade_code text, employment_type text, group_key text,
               annual numeric, n int, low numeric, median numeric, high numeric, gap_pct numeric)
language sql stable security definer set search_path to '' as $$
  with p as (
    select x.employee_id, x.name, btrim(regexp_replace(x.job_title, '\s+', ' ', 'g')) job_title, x.grade_code,
           coalesce(nullif(lower(btrim(x.employment_type)), ''), 'full_time') employment_type, x.annual,
           lower(btrim(regexp_replace(x.job_title, '\s+', ' ', 'g'))) || '|' || coalesce(x.grade_id::text, '') || '|'
             || coalesce(nullif(lower(btrim(x.employment_type)), ''), 'full_time') group_key
      from comp.people(p_tenant) x
     where (x.end_date is null or x.end_date >= current_date)
       and nullif(btrim(x.job_title), '') is not null and x.annual > 0
  ), g as (
    select group_key, count(*)::int n, min(annual) low, max(annual) high,
           percentile_cont(0.5) within group (order by annual)::numeric median
      from p group by group_key having count(*) >= 3
  )
  select p.employee_id, p.name, p.job_title, p.grade_code, p.employment_type, p.group_key, p.annual,
         g.n, g.low, round(g.median, 2), g.high, round(100 * (p.annual - g.median) / g.median, 1)
    from p join g on g.group_key = p.group_key
$$;

-- The whole answer for one company. No role check: callers are pe7430_pay_equity (checks) and the daily job.
create or replace function comp.pe7430_build(p_tenant uuid, p_limit_pct numeric default 20)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_groups jsonb; v_out jsonb; v_n_groups int; v_n_people int; v_n_out int; v_wide int; v_sentence text;
begin
  select coalesce(jsonb_agg(jsonb_build_object(
           'role', t.job_title, 'grade', t.grade_code, 'employment_type', t.employment_type, 'people', t.n,
           'low', t.low, 'median', t.median, 'high', t.high,
           'spread_pct', round(100 * (t.high - t.low) / nullif(t.low, 0), 1), 'outliers', t.outs)
           order by (t.high - t.low) / nullif(t.low, 0) desc nulls last), '[]'::jsonb),
         count(*), coalesce(sum(t.n), 0), count(*) filter (where t.high > t.low * (1 + p_limit_pct / 50))
    into v_groups, v_n_groups, v_n_people, v_wide
    from (select group_key, min(job_title) job_title, min(grade_code) grade_code, min(employment_type) employment_type,
                 max(n) n, max(low) low, max(median) median, max(high) high,
                 count(*) filter (where abs(gap_pct) > p_limit_pct)::int outs
            from comp.pe7430_rows(p_tenant) group by group_key) t;

  select coalesce(jsonb_agg(jsonb_build_object(
           'employee_id', r.employee_id, 'name', r.name, 'role', r.job_title, 'grade', r.grade_code,
           'annual', r.annual, 'median', r.median, 'gap_pct', r.gap_pct, 'peers', r.n - 1,
           'side', case when r.gap_pct < 0 then 'below' else 'above' end) order by abs(r.gap_pct) desc), '[]'::jsonb),
         count(*)
    into v_out, v_n_out
    from comp.pe7430_rows(p_tenant) r where abs(r.gap_pct) > p_limit_pct;

  v_sentence := case
    when v_n_groups = 0 then 'No role has 3 or more current people with pay set, so there is no peer group to compare yet.'
    when v_n_out = 0 then format('All %s people in %s peer group%s are paid within %s%% of the middle for their role and grade.',
                                 v_n_people, v_n_groups, case when v_n_groups = 1 then '' else 's' end, p_limit_pct)
    else format('%s of %s people are paid more than %s%% away from the middle for the same role and grade. Worth a review.',
                v_n_out, v_n_people, p_limit_pct) end;

  return jsonb_build_object('currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'limit_pct', p_limit_pct,
    'groups_count', v_n_groups, 'people_count', v_n_people, 'outliers_count', v_n_out, 'wide_groups', v_wide,
    'groups', v_groups, 'outliers', v_out, 'sentence', v_sentence);
end $$;

-- What the card calls: owners, admins and payroll accountants only (salary data)
create or replace function comp.pe7430_pay_equity(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform comp.require_payroll(p_tenant);
  return comp.pe7430_build(p_tenant, 20);
end $$;

-- Daily: tell owners and admins once a month if anyone is outside the limit. No names or amounts in the message.
create or replace function comp.pe7430_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := 'payequity:' || to_char(current_date, 'YYYY-MM');
begin
  for t in
    select c.tenant_id from hr.compensation c group by c.tenant_id having count(*) >= 3
  loop
    begin
      g := comp.pe7430_build(t.tenant_id, 20);
      if (g->>'outliers_count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'Pay gaps to review in the same role',
               (g->>'outliers_count') || ' people are paid more than 20% away from others in the same role and grade.',
               '/dashboard/compensation#pay-equity', v_key, 'insights'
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

revoke all on function comp.pe7430_rows(uuid), comp.pe7430_build(uuid, numeric), comp.pe7430_notify_all()
  from public, anon, authenticated;
revoke all on function comp.pe7430_pay_equity(uuid) from public, anon;
grant execute on function comp.pe7430_pay_equity(uuid) to authenticated;

select cron.schedule('pay-equity-gaps-daily', '39 15 * * *', 'select comp.pe7430_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'pay-equity-gaps-daily');
