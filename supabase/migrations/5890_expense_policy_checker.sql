-- 5890 Expense policy checker.
--
-- Looks at staff expense claims (hr.expense_claims, last 60 days, submitted / approved / paid) and flags the ones that break
-- policy, so the person who approves them sees why before paying:
--   over_limit       over the item, daily or trip limit of an active spend policy that applies (spend.policies, 155/163), or over
--                    the company-wide default limit set here
--   weekend          spent on a weekend day (days set here, default Sat and Sun) or on a public holiday (hr.holidays), with no
--                    reason given (spend.claim_info.weekend_reason). A spend policy with allow_weekend off also forces the check.
--   duplicate        same person and amount as an earlier claim, on the same day, or at the same merchant / with the same
--                    description within a few days; or two people claiming the same amount at the same merchant on the same day
--   split            two or more claims by one person within a couple of days, each just under the limit (80-100% of it by
--                    default), that together go over it
--   missing_receipt  no receipt on a claim above the receipt threshold (a spend policy's receipt_over, else the default set here).
--                    Per diem and mileage claims never need one.
-- Reused, not rebuilt: limits and receipt/weekend rules are the existing spend policies (the Expense claim agent, 163, reads the
-- same table but only for claims waiting for approval, and has no split, holiday or merchant-duplicate check); merchant and
-- weekend reason are in spend.claim_info; holidays are in hr.holidays. Supplier bill duplicates are the duplicate payment stopper
-- (5660), which is about money going out to suppliers, not staff claims. New here: only the per-company settings table.
-- Rules only, no AI. The claims are only read. Owners, admins and accountants (hr.handles_expenses) read; owners and admins
-- save the settings.

create table if not exists hr.expense_check_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  is_on boolean not null default true,
  check_weekend boolean not null default true,
  check_holidays boolean not null default true,
  weekend_days int[] not null default '{6,7}' check (weekend_days <@ array[1,2,3,4,5,6,7]),
  receipt_over numeric(12,2) not null default 25 check (receipt_over >= 0 and receipt_over < 1e8),
  default_limit numeric(12,2) check (default_limit > 0 and default_limit < 1e8),
  split_window_days int not null default 2 check (split_window_days between 0 and 14),
  split_band_pct int not null default 80 check (split_band_pct between 50 and 99),
  dup_window_days int not null default 7 check (dup_window_days between 0 and 30),
  updated_at timestamptz not null default now()
);
alter table hr.expense_check_settings enable row level security;  -- no policies: functions only
revoke all on hr.expense_check_settings from public, anon, authenticated;

-- Settings with the defaults filled in for companies that never saved any
create or replace function analytics.ec_cfg(p_tenant uuid)
returns table (is_on boolean, check_weekend boolean, check_holidays boolean, weekend_days int[], receipt_over numeric,
               default_limit numeric, split_window_days int, split_band_pct int, dup_window_days int)
language sql stable security definer set search_path to '' as $$
  select coalesce(s.is_on, true), coalesce(s.check_weekend, true), coalesce(s.check_holidays, true),
         coalesce(s.weekend_days, '{6,7}'), coalesce(s.receipt_over, 25), s.default_limit,
         coalesce(s.split_window_days, 2), coalesce(s.split_band_pct, 80), coalesce(s.dup_window_days, 7)
    from (select 1) x left join hr.expense_check_settings s on s.tenant_id = p_tenant
$$;

-- Every claim in the window with the rules it breaks. No role check: callers are expense_check (checks) and the daily job.
create or replace function analytics.ec_scan(p_tenant uuid, p_days int default 60)
returns table (claim_id uuid, claim_number int, employee_id uuid, person text, category text, description text,
               expense_date date, amount numeric, status text, merchant text, has_receipt boolean, flags jsonb, severity int)
language sql stable security definer set search_path to '' as $$
  with cfg as (select * from analytics.ec_cfg(p_tenant)),
  base as (
    select c.id, c.claim_number, c.employee_id, btrim(e.first_name || ' ' || e.last_name) person, e.department_id,
      (select tm.role from public.tenant_members tm where tm.tenant_id = p_tenant and tm.user_id = e.user_id limit 1) role,
      c.category_id, ec.name cat, c.description, c.expense_date, c.amount, c.receipt_path, c.status, c.created_at,
      nullif(lower(btrim(ci.merchant)), '') merchant, ci.merchant merchant_raw, coalesce(ci.source, 'manual') source,
      ci.trip_id, nullif(btrim(ci.weekend_reason), '') weekend_reason
    from hr.expense_claims c
    join hr.employees e on e.id = c.employee_id and e.tenant_id = p_tenant
    left join hr.expense_categories ec on ec.id = c.category_id
    left join spend.claim_info ci on ci.claim_id = c.id
    where c.tenant_id = p_tenant and c.status in ('submitted', 'approved', 'paid')
      and c.expense_date >= current_date - (p_days + 30)
  ), pol as (
    select b.*,
      (select min(p.limit_amount) from spend.policies p
        where p.tenant_id = p_tenant and p.is_active and p.period = 'item' and p.limit_amount is not null
          and (p.category_id is null or p.category_id = b.category_id) and (p.department_id is null or p.department_id = b.department_id)
          and (p.role is null or p.role = b.role)) item_pol,
      (select min(p.limit_amount) from spend.policies p
        where p.tenant_id = p_tenant and p.is_active and p.period = 'day' and p.limit_amount is not null
          and (p.category_id is null or p.category_id = b.category_id) and (p.department_id is null or p.department_id = b.department_id)
          and (p.role is null or p.role = b.role)
          and (select sum(o.amount) from base o where o.employee_id = b.employee_id and o.expense_date = b.expense_date
                 and (p.category_id is null or o.category_id = p.category_id)) > p.limit_amount) day_over,
      (select min(p.limit_amount) from spend.policies p
        where p.tenant_id = p_tenant and p.is_active and p.period = 'trip' and p.limit_amount is not null and b.trip_id is not null
          and (p.category_id is null or p.category_id = b.category_id) and (p.department_id is null or p.department_id = b.department_id)
          and (p.role is null or p.role = b.role)
          and (select sum(o.amount) from base o join spend.claim_info oi on oi.claim_id = o.id
                where oi.trip_id = b.trip_id and (p.category_id is null or o.category_id = p.category_id)) > p.limit_amount) trip_over,
      (select min(p.receipt_over) from spend.policies p
        where p.tenant_id = p_tenant and p.is_active and p.receipt_over is not null
          and (p.category_id is null or p.category_id = b.category_id) and (p.department_id is null or p.department_id = b.department_id)
          and (p.role is null or p.role = b.role)) receipt_pol,
      exists (select 1 from spend.policies p
        where p.tenant_id = p_tenant and p.is_active and not p.allow_weekend
          and (p.category_id is null or p.category_id = b.category_id) and (p.department_id is null or p.department_id = b.department_id)
          and (p.role is null or p.role = b.role)) no_weekend,
      (select h.name from hr.holidays h where h.tenant_id = p_tenant and h.holiday_date = b.expense_date) holiday
    from base b
    where b.expense_date >= current_date - p_days
  ), lim as (
    select p.*, coalesce(p.item_pol, (select default_limit from cfg)) lim from pol p
  ), sp as (
    select l.*,
      case when l.lim is not null and l.amount <= l.lim and l.amount >= l.lim * (select split_band_pct from cfg) / 100.0 then
        (select jsonb_build_object('n', count(*), 'sum', sum(o.amount), 'lo', min(o.amount), 'hi', max(o.amount)) from base o
          where o.employee_id = l.employee_id and abs(o.expense_date - l.expense_date) <= (select split_window_days from cfg)
            and (o.category_id = l.category_id or (l.merchant is not null and o.merchant = l.merchant))
            and o.amount <= l.lim and o.amount >= l.lim * (select split_band_pct from cfg) / 100.0)
      end split,
      (select o.claim_number || case when o.employee_id <> l.employee_id then ' (' || o.person || ')' else '' end
         from base o, cfg
        where o.id <> l.id and o.amount = l.amount and (o.created_at, o.id::text) < (l.created_at, l.id::text)
          and ((o.employee_id = l.employee_id and (o.expense_date = l.expense_date
                  or (abs(o.expense_date - l.expense_date) <= cfg.dup_window_days
                      and ((l.merchant is not null and o.merchant = l.merchant) or lower(btrim(o.description)) = lower(btrim(l.description))))))
            or (o.employee_id <> l.employee_id and l.merchant is not null and o.merchant = l.merchant and o.expense_date = l.expense_date))
        order by o.claim_number limit 1) dup_of
    from lim l
  ), fl as (
    select s.*, cfg.*,
      array_remove(array[
        case when s.dup_of is not null then jsonb_build_object('code', 'duplicate', 'severity', 3,
          'text', 'Looks like a duplicate of claim ' || s.dup_of) end,
        case when (s.split->>'n')::int >= 2 and (s.split->>'sum')::numeric > s.lim then jsonb_build_object('code', 'split', 'severity', 3,
          'text', (s.split->>'n') || ' claims within ' || cfg.split_window_days || ' days, each just under the limit of ' || trim_scale(s.lim)
                  || ', add up to ' || trim_scale((s.split->>'sum')::numeric)) end,
        case when s.lim is not null and s.amount > s.lim then jsonb_build_object('code', 'over_limit', 'severity', 2,
          'text', 'Claimed ' || trim_scale(s.amount) || ', over the ' || case when s.item_pol is null then 'company' else 'policy' end
                  || ' limit of ' || trim_scale(s.lim)) end,
        case when s.day_over is not null then jsonb_build_object('code', 'over_limit', 'severity', 2,
          'text', 'Claims that day add up to more than the daily limit of ' || trim_scale(s.day_over)) end,
        case when s.trip_over is not null then jsonb_build_object('code', 'over_limit', 'severity', 2,
          'text', 'Claims for this trip add up to more than the trip limit of ' || trim_scale(s.trip_over)) end,
        case when s.receipt_path is null and s.source not in ('per_diem', 'mileage') and s.amount > coalesce(s.receipt_pol, cfg.receipt_over)
          then jsonb_build_object('code', 'missing_receipt', 'severity', 2,
          'text', 'No receipt (needed over ' || trim_scale(coalesce(s.receipt_pol, cfg.receipt_over)) || ')') end,
        case when s.weekend_reason is null and cfg.check_holidays and s.holiday is not null then jsonb_build_object('code', 'weekend', 'severity', 1,
          'text', 'Spent on a public holiday (' || s.holiday || '), no reason given')
        when s.weekend_reason is null and ((cfg.check_weekend and extract(isodow from s.expense_date)::int = any(cfg.weekend_days))
            or (s.no_weekend and extract(isodow from s.expense_date)::int in (6, 7)))
          then jsonb_build_object('code', 'weekend', 'severity', 1,
          'text', 'Spent on a ' || trim(to_char(s.expense_date, 'Day')) || ', no reason given') end
      ] , null) arr
    from sp s, cfg
  )
  select f.id, f.claim_number, f.employee_id, f.person, f.cat, f.description, f.expense_date, f.amount, f.status, f.merchant_raw,
    f.receipt_path is not null, to_jsonb(f.arr), coalesce((select max((x->>'severity')::int) from unnest(f.arr) x), 0)
  from fl f
  where f.is_on
$$;

-- Who may read: owners, admins and accountants, same as the claims list
create or replace function analytics.ec_role(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null or r not in ('owner', 'admin', 'accountant') then
    raise exception 'Only the owner, admins and accountants can open the expense check' using errcode = '42501';
  end if;
  return r;
end $$;

-- What the card calls
create or replace function analytics.expense_check(p_tenant uuid, p_days int default 60)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := analytics.ec_role(p_tenant); v_days int := least(greatest(coalesce(p_days, 60), 7), 180); out jsonb;
begin
  select jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'days', v_days, 'can_edit', v_role in ('owner', 'admin'),
    'settings', (select to_jsonb(c) from analytics.ec_cfg(p_tenant) c),
    'checked', (select count(*) from analytics.ec_scan(p_tenant, v_days)),
    'flagged', (select count(*) from analytics.ec_scan(p_tenant, v_days) where severity > 0),
    'open_flagged', (select count(*) from analytics.ec_scan(p_tenant, v_days) where severity > 0 and status = 'submitted'),
    'by_code', coalesce((select jsonb_object_agg(code, n) from (
        select f->>'code' code, count(distinct s.claim_id) n from analytics.ec_scan(p_tenant, v_days) s, jsonb_array_elements(s.flags) f
         group by 1) t), '{}'::jsonb),
    'claims', coalesce((select jsonb_agg(jsonb_build_object('id', t.claim_id, 'number', t.claim_number, 'employee_id', t.employee_id,
        'person', t.person, 'category', t.category, 'description', t.description, 'date', t.expense_date, 'amount', t.amount,
        'status', t.status, 'merchant', t.merchant, 'has_receipt', t.has_receipt, 'flags', t.flags, 'severity', t.severity)
        order by (t.status = 'submitted') desc, t.severity desc, t.expense_date desc)
      from (select * from analytics.ec_scan(p_tenant, v_days) where severity > 0
             order by (status = 'submitted') desc, severity desc, expense_date desc limit 50) t), '[]'::jsonb))
  into out;
  return out;
end $$;

-- Save the company's settings (owners and admins). Only the keys sent are changed.
create or replace function analytics.expense_check_save(p_tenant uuid, p_data jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  v_role text := analytics.ec_role(p_tenant);
  c record; d jsonb := coalesce(p_data, '{}'::jsonb);
  v_days int[]; v_limit numeric;
begin
  if v_role not in ('owner', 'admin') then
    raise exception 'Only the owner and admins can change the expense check rules' using errcode = '42501';
  end if;
  select * into c from analytics.ec_cfg(p_tenant);
  if d ? 'weekend_days' then
    select coalesce(array_agg(distinct x::int order by x::int), '{}') into v_days from jsonb_array_elements_text(d->'weekend_days') x;
    if exists (select 1 from unnest(v_days) x where x not between 1 and 7) then
      raise exception 'Weekend days must be 1 (Monday) to 7 (Sunday)' using errcode = '22023';
    end if;
  else v_days := c.weekend_days; end if;
  v_limit := case when d ? 'default_limit' then nullif(d->>'default_limit', '')::numeric else c.default_limit end;
  if v_limit is not null and (v_limit <= 0 or v_limit >= 1e8) then raise exception 'The limit must be above zero' using errcode = '22023'; end if;

  if (d ? 'receipt_over' and ((d->>'receipt_over')::numeric < 0 or (d->>'receipt_over')::numeric >= 1e8))
     or (d ? 'split_window_days' and (d->>'split_window_days')::int not between 0 and 14)
     or (d ? 'split_band_pct' and (d->>'split_band_pct')::int not between 50 and 99)
     or (d ? 'dup_window_days' and (d->>'dup_window_days')::int not between 0 and 30) then
    raise exception 'One of the values is out of range (receipt amount 0 or more, split window 0-14 days, split band 50-99 percent, duplicate window 0-30 days)' using errcode = '22023';
  end if;

  insert into hr.expense_check_settings as s (tenant_id, is_on, check_weekend, check_holidays, weekend_days, receipt_over, default_limit,
                                              split_window_days, split_band_pct, dup_window_days, updated_at)
  values (p_tenant,
    coalesce((d->>'is_on')::boolean, c.is_on), coalesce((d->>'check_weekend')::boolean, c.check_weekend),
    coalesce((d->>'check_holidays')::boolean, c.check_holidays), v_days,
    coalesce((d->>'receipt_over')::numeric, c.receipt_over), v_limit,
    coalesce((d->>'split_window_days')::int, c.split_window_days), coalesce((d->>'split_band_pct')::int, c.split_band_pct),
    coalesce((d->>'dup_window_days')::int, c.dup_window_days), now())
  on conflict (tenant_id) do update set is_on = excluded.is_on, check_weekend = excluded.check_weekend,
    check_holidays = excluded.check_holidays, weekend_days = excluded.weekend_days, receipt_over = excluded.receipt_over,
    default_limit = excluded.default_limit, split_window_days = excluded.split_window_days,
    split_band_pct = excluded.split_band_pct, dup_window_days = excluded.dup_window_days, updated_at = now();
  return (select to_jsonb(x) from analytics.ec_cfg(p_tenant) x);
end $$;

-- Daily: tell the owners when claims waiting for approval have flags. One note per owner each time the set of flagged claims changes.
create or replace function analytics.expense_check_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; v_ids text; v_n int; v_dup int; v_split int; v_over int; v_rec int; v_wk int; v_body text; n int := 0;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from hr.expense_claims c where c.tenant_id = m.tenant_id and c.status = 'submitted' and c.expense_date >= current_date - 60)
  loop
    begin
      select string_agg(s.claim_id::text, ',' order by s.claim_id), count(*),
             count(*) filter (where s.flags @> '[{"code":"duplicate"}]'), count(*) filter (where s.flags @> '[{"code":"split"}]'),
             count(*) filter (where s.flags @> '[{"code":"over_limit"}]'), count(*) filter (where s.flags @> '[{"code":"missing_receipt"}]'),
             count(*) filter (where s.flags @> '[{"code":"weekend"}]')
        into v_ids, v_n, v_dup, v_split, v_over, v_rec, v_wk
        from analytics.ec_scan(t.tenant_id, 60) s where s.status = 'submitted' and s.severity > 0;
      if v_n > 0 then
        v_body := array_to_string(array_remove(array[
          case when v_dup > 0 then v_dup || ' possible duplicate' || case when v_dup = 1 then '' else 's' end end,
          case when v_split > 0 then v_split || ' split claim' || case when v_split = 1 then '' else 's' end end,
          case when v_over > 0 then v_over || ' over the limit' end,
          case when v_rec > 0 then v_rec || ' without a receipt' end,
          case when v_wk > 0 then v_wk || ' on a weekend or holiday' end], null), ', ');
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               v_n || ' expense claim' || case when v_n = 1 then '' else 's' end || ' waiting for approval break' || case when v_n = 1 then 's' else '' end || ' policy',
               v_body, '/dashboard/hr/expenses#policy-check', 'expensecheck:' || left(md5(v_ids), 12), 'insights'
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

revoke all on function analytics.ec_cfg(uuid), analytics.ec_scan(uuid, int), analytics.ec_role(uuid),
  analytics.expense_check_notify_all() from public, anon, authenticated;
revoke all on function analytics.expense_check(uuid, int), analytics.expense_check_save(uuid, jsonb) from public, anon;
grant execute on function analytics.expense_check(uuid, int), analytics.expense_check_save(uuid, jsonb) to authenticated;

select cron.schedule('expense-check-daily', '48 7 * * *', 'select analytics.expense_check_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'expense-check-daily');
