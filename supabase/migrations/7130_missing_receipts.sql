-- 7130 Missing receipts.
--
-- Company card charges and staff expense claims that still have no receipt, grouped by the person who owes it and by
-- how old it is, so the accountant knows whom to chase first and how much spend has no proof behind it.
--
-- Two sources, rules only (no AI), read only (nothing is changed, nothing is sent to staff):
--   card   spend.card_transactions in status open / matched / posted with no receipt in spend.receipts (txn_id) and no
--          expense claim linked (a charge moved to a claim is checked on the claim instead). Counted once it is older
--          than the company's chase setting (spend.settings.chase_after_days, default 3), the same rule the Receipt
--          chaser agent uses (planning.scan_receipt_chase, 4909). Person = the card holder (spend.cards.employee_id).
--   claim  hr.expense_claims in status submitted / approved / paid with no receipt_path, unless a receipt in
--          spend.receipts is matched to a card charge linked to that claim. Per diem and mileage claims
--          (spend.claim_info.source) never need one. When an active spend policy for the category / department sets
--          receipt_over, only claims above it count (same reading of spend.policies as the expense policy checker, 5890).
-- Window: the last 180 days. Age bands: 0-7, 8-30, 31-60, 61+ days since the charge or expense date.
-- Reused, not rebuilt: the card-charge rule and chase setting (4909 / 1147 spend.receipts_overview "missing" list, which
-- only lists card charges, newest first, with no person, age or claim view), spend.require_handler for access
-- (owners, admins, accountants), spend.policies.receipt_over. New here: only functions, no tables.
-- Prefix mr7130_ for internal functions.

-- Every item still missing its receipt. No role check: callers are missing_receipts (checks) and the daily job.
create or replace function analytics.mr7130_items(p_tenant uuid, p_today date)
returns table (kind text, item_id uuid, ref text, employee_id uuid, person text, merchant text, item_date date,
               amount numeric, age_days int, band text)
language sql stable security definer set search_path to '' as $$
  with cfg as (
    select greatest(coalesce((select s.chase_after_days from spend.settings s where s.tenant_id = p_tenant), 3), 0) grace
  ), card as (
    select 'card'::text kind, t.id, coalesce(c.name, 'Card') || coalesce(' ending ' || c.last4, '') ref, c.employee_id,
           coalesce(nullif(btrim(t.merchant), ''), 'Card payment') merchant, t.txn_date d, abs(t.amount) amount
      from spend.card_transactions t
      join spend.cards c on c.id = t.card_id and c.tenant_id = p_tenant
     where t.tenant_id = p_tenant and t.status in ('open', 'matched', 'posted') and t.claim_id is null
       and t.txn_date >= p_today - 180 and t.txn_date <= p_today - (select grace from cfg)
       and not exists (select 1 from spend.receipts r where r.tenant_id = p_tenant and r.txn_id = t.id)
  ), claim as (
    select 'claim'::text, c.id, 'Claim ' || c.claim_number, c.employee_id,
           coalesce(nullif(btrim(ci.merchant), ''), nullif(btrim(c.description), ''), 'Expense claim'), c.expense_date, c.amount
      from hr.expense_claims c
      join hr.employees e on e.id = c.employee_id and e.tenant_id = p_tenant
      left join spend.claim_info ci on ci.claim_id = c.id
     where c.tenant_id = p_tenant and c.status in ('submitted', 'approved', 'paid') and c.receipt_path is null
       and c.expense_date >= p_today - 180 and c.expense_date <= p_today
       and coalesce(ci.source, 'manual') not in ('per_diem', 'mileage')
       and not exists (select 1 from spend.card_transactions t join spend.receipts r on r.txn_id = t.id and r.tenant_id = p_tenant
                        where t.tenant_id = p_tenant and t.claim_id = c.id)
       and c.amount > coalesce((select min(p.receipt_over) from spend.policies p
                                 where p.tenant_id = p_tenant and p.is_active and p.receipt_over is not null
                                   and (p.category_id is null or p.category_id = c.category_id)
                                   and (p.department_id is null or p.department_id = e.department_id)), 0)
  ), allx as (select * from card union all select * from claim)
  select a.kind, a.id, a.ref, a.employee_id,
         coalesce(nullif(btrim(e.first_name || ' ' || e.last_name), ''), 'No card holder'),
         a.merchant, a.d, a.amount, (p_today - a.d)::int,
         case when p_today - a.d <= 7 then '0-7' when p_today - a.d <= 30 then '8-30'
              when p_today - a.d <= 60 then '31-60' else '61+' end
    from allx a
    left join hr.employees e on e.id = a.employee_id and e.tenant_id = p_tenant
$$;

-- The whole report as one object
create or replace function analytics.mr7130_build(p_tenant uuid, p_today date)
returns jsonb language sql stable security definer set search_path to '' as $$
  with i as (select * from analytics.mr7130_items(p_tenant, p_today))
  select jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'today', p_today,
    'count', (select count(*) from i),
    'amount', (select coalesce(sum(amount), 0) from i),
    'card_count', (select count(*) from i where kind = 'card'),
    'claim_count', (select count(*) from i where kind = 'claim'),
    'over_30_count', (select count(*) from i where age_days > 30),
    'over_30_amount', (select coalesce(sum(amount), 0) from i where age_days > 30),
    'by_age', (select jsonb_agg(jsonb_build_object('band', b.band,
                 'count', (select count(*) from i where i.band = b.band),
                 'amount', (select coalesce(sum(amount), 0) from i where i.band = b.band)) order by b.n)
                 from (values (1, '0-7'), (2, '8-30'), (3, '31-60'), (4, '61+')) b(n, band)),
    'by_person', coalesce((select jsonb_agg(x order by (x->>'amount')::numeric desc) from (
        select jsonb_build_object('employee_id', employee_id, 'person', person, 'count', count(*), 'amount', sum(amount),
               'cards', count(*) filter (where kind = 'card'), 'claims', count(*) filter (where kind = 'claim'),
               'oldest_days', max(age_days)) x
          from i group by employee_id, person order by sum(amount) desc limit 30) p), '[]'::jsonb),
    'items', coalesce((select jsonb_agg(jsonb_build_object('kind', kind, 'id', item_id, 'ref', ref, 'person', person,
               'merchant', merchant, 'date', item_date, 'amount', amount, 'age_days', age_days, 'band', band)
               order by age_days desc, amount desc)
          from (select * from i order by age_days desc, amount desc limit 50) t), '[]'::jsonb))
$$;

-- What the card calls: owners, admins and accountants, same as the Receipts screen
create or replace function analytics.missing_receipts(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform spend.require_handler(p_tenant);
  return analytics.mr7130_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners when items over 30 days old have no receipt. One note per owner each time that set changes.
create or replace function analytics.mr7130_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; v_ids text; v_n int; v_amt numeric; v_cur text; n int := 0;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from spend.card_transactions c where c.tenant_id = m.tenant_id and c.txn_date >= current_date - 180)
         or exists (select 1 from hr.expense_claims c where c.tenant_id = m.tenant_id and c.expense_date >= current_date - 180))
  loop
    begin
      select string_agg(i.item_id::text, ',' order by i.item_id), count(*), sum(i.amount)
        into v_ids, v_n, v_amt
        from analytics.mr7130_items(t.tenant_id, current_date) i where i.age_days > 30;
      if v_n > 0 then
        v_cur := coalesce(accounting.base_currency(t.tenant_id), 'USD');
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               v_n || case when v_n = 1 then ' payment has' else ' payments have' end || ' had no receipt for over 30 days',
               'Card charges and expense claims worth ' || trim_scale(round(v_amt, 2)) || ' ' || v_cur
                 || ' have no receipt attached. See who owes them on the Receipts screen.',
               '/dashboard/spend/receipts#missing-receipts', 'missingreceipts:' || left(md5(v_ids), 12), 'insights'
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

revoke all on function analytics.mr7130_items(uuid, date), analytics.mr7130_build(uuid, date),
  analytics.mr7130_notify_all() from public, anon, authenticated;
revoke all on function analytics.missing_receipts(uuid) from public, anon;
grant execute on function analytics.missing_receipts(uuid) to authenticated;

select cron.schedule('missing-receipts-daily', '9 14 * * *', 'select analytics.mr7130_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'missing-receipts-daily');
