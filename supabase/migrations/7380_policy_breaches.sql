-- 7380 Expense policy breaches: the pattern view on top of the expense policy checker (5890).
--
-- 5890 already finds each staff claim that breaks policy (over a category / item / day / trip limit from spend.policies or the
-- company default, spent on a weekend or holiday with no reason, no receipt over the threshold, duplicates, split claims) and
-- shows them one claim at a time. This build does not rebuild any of those rules: it reads analytics.ec_scan (5890) and adds
-- what the claim list cannot show:
--   by category  which expense categories break policy most often, and with which rule
--   by person    who breaks policy, how often (breach rate), which rules, and repeat breakers (3+ breached claims in the period)
--   trend        breaches this period against the period before, so the owner can see whether policy is being followed better
-- Requires 5890 (merged into this branch). Rules only, no AI. Claims, staff and settings are only read, never changed.
-- Owners, admins and accountants read (same gate as 5890, analytics.ec_role). Daily job at 15:24 UTC tells owners about new
-- repeat breakers, once per set.

-- Claims of this period and the period before, with their breach codes. Internal: no role check.
create or replace function analytics.pb7380_rows(p_tenant uuid, p_days int)
returns table (claim_id uuid, employee_id uuid, person text, category text, amount numeric, status text,
               is_current boolean, codes text[])
language sql stable security definer set search_path to '' as $$
  select s.claim_id, s.employee_id, s.person, coalesce(s.category, 'No category'), s.amount, s.status,
         s.expense_date >= current_date - p_days,
         coalesce((select array_agg(distinct f->>'code' order by f->>'code') from jsonb_array_elements(s.flags) f), '{}')
    from analytics.ec_scan(p_tenant, p_days * 2) s
$$;

-- What the card calls
create or replace function analytics.pb7380_report(p_tenant uuid, p_days int default 90)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := analytics.ec_role(p_tenant); v_days int := least(greatest(coalesce(p_days, 90), 30), 180); out jsonb;
begin
  with pb7380_tmp as materialized (select * from analytics.pb7380_rows(p_tenant, v_days))
  select jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'days', v_days,
    'is_on', (select c.is_on from analytics.ec_cfg(p_tenant) c),
    'claims', (select count(*) from pb7380_tmp where is_current),
    'breached', (select count(*) from pb7380_tmp where is_current and cardinality(codes) > 0),
    'breached_amount', (select coalesce(sum(amount), 0) from pb7380_tmp where is_current and cardinality(codes) > 0),
    'prev_claims', (select count(*) from pb7380_tmp where not is_current),
    'prev_breached', (select count(*) from pb7380_tmp where not is_current and cardinality(codes) > 0),
    'by_code', coalesce((select jsonb_object_agg(code, n) from (
        select c code, count(*) n from pb7380_tmp, unnest(codes) c where is_current group by 1) t), '{}'::jsonb),
    'by_category', coalesce((select jsonb_agg(to_jsonb(t) order by t.breached desc, t.amount desc) from (
        select category, count(*) claims, count(*) filter (where cardinality(codes) > 0) breached,
               coalesce(sum(amount) filter (where cardinality(codes) > 0), 0) amount,
               (select c from pb7380_tmp x, unnest(x.codes) c where x.is_current and x.category = r.category
                 group by c order by count(*) desc, c limit 1) top_rule
          from pb7380_tmp r where is_current group by category
         having count(*) filter (where cardinality(codes) > 0) > 0 limit 20) t), '[]'::jsonb),
    'by_person', coalesce((select jsonb_agg(to_jsonb(t) order by t.breached desc, t.amount desc) from (
        select employee_id, person, count(*) claims, count(*) filter (where cardinality(codes) > 0) breached,
               coalesce(sum(amount) filter (where cardinality(codes) > 0), 0) amount,
               (select coalesce(jsonb_object_agg(c, n), '{}'::jsonb) from (select c, count(*) n from pb7380_tmp x, unnest(x.codes) c
                  where x.is_current and x.employee_id = r.employee_id group by c) z) rules,
               (select count(*) filter (where cardinality(x.codes) > 0) from pb7380_tmp x
                 where not x.is_current and x.employee_id = r.employee_id) prev_breached,
               count(*) filter (where cardinality(codes) > 0) >= 3 repeat
          from pb7380_tmp r where is_current group by employee_id, person
         having count(*) filter (where cardinality(codes) > 0) > 0 limit 25) t), '[]'::jsonb))
  into out;
  return out;
end $$;

-- Daily: tell owners about repeat breakers (3+ breached claims in 90 days). One note per owner each time the set changes.
create or replace function analytics.pb7380_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; v_key text; v_n int; v_names text; n int := 0;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from hr.expense_claims c where c.tenant_id = m.tenant_id and c.expense_date >= current_date - 90
                     and c.status in ('submitted', 'approved', 'paid'))
  loop
    begin
      select string_agg(employee_id::text || ':' || k, ',' order by employee_id), count(*),
             string_agg(person, ', ' order by k desc, person)
        into v_key, v_n, v_names
        from (select r.employee_id, r.person, count(*) k from analytics.pb7380_rows(t.tenant_id, 90) r
               where r.is_current and cardinality(r.codes) > 0 group by 1, 2 having count(*) >= 3) p;
      if v_n > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               v_n || ' staff member' || case when v_n = 1 then '' else 's' end || ' keep breaking expense policy',
               left(v_names, 200) || ' (3 or more claims in 90 days)',
               '/dashboard/hr/expenses#policy-breaches', 'pb7380:' || left(md5(v_key), 12), 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.pb7380_rows(uuid, int), analytics.pb7380_notify_all() from public, anon, authenticated;
revoke all on function analytics.pb7380_report(uuid, int) from public, anon;
grant execute on function analytics.pb7380_report(uuid, int) to authenticated;

select cron.schedule('policy-breaches-daily', '24 15 * * *', 'select analytics.pb7380_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'policy-breaches-daily');
