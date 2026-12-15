-- 5840 Contract renewal radar.
--
-- The contracts already live in revenue.contracts (customer, vendor, partner and other contracts, with end_date, notice_days,
-- auto_renew, renewal_months, value, alert_days). The renewals calendar and revenue.daily_contracts already alert the contract
-- owner on each date. What was missing is the money view: which contracts are about to renew or lapse, what each one is worth
-- a year, which notice dates have already been missed (so the company is now locked in), and when a price rise lands.
-- Not duplicated: Expiry Keeper (5331) covers staff documents, certificates, company key dates and stock lots, not contracts.
--
-- Reused: revenue.contracts and revenue.contract_key_dates logic (notice = end_date - notice_days), analytics.ceo_role.
-- New: analytics.contract_price_terms, one optional row per contract for the yearly price rise (escalation) because the
-- contract table has no column for it.
--
-- Annual value: revenue.contracts.value is the contract value. For a contract running longer than 400 days it is spread over
-- the term (value x 365 / days); for a shorter contract, or one with no start date, the value counts as one year.
-- Contract states, most urgent first:
--   notice_missed  auto-renews, the notice date has passed, the end date has not: locked in for another renewal period
--   notice_soon    auto-renews and the notice date falls inside the warning window: decide now
--   ending         does not auto-renew and ends inside the warning window: renew it or the income / service stops
--   rise_soon      a price rise lands within 60 days
--   later          nothing due yet
-- The warning window is the larger of the contract's own alert_days and 30 days.
-- Rules only, no AI. Owners, admins and accountants (analytics.ceo_role), like the CEO view.

create table if not exists analytics.contract_price_terms (
  contract_id    uuid primary key references revenue.contracts(id) on delete cascade,
  tenant_id      uuid not null references public.tenants(id) on delete cascade,
  escalation_pct numeric(6,2) not null check (escalation_pct > 0 and escalation_pct <= 100),
  escalation_on  date,
  updated_by     uuid,
  updated_at     timestamptz not null default now()
);
create index if not exists contract_price_terms_tenant_idx on analytics.contract_price_terms (tenant_id);
alter table analytics.contract_price_terms enable row level security;
revoke all on analytics.contract_price_terms from public, anon, authenticated;

-- One year of contract value
create or replace function analytics.cr_annual(p_value numeric, p_start date, p_end date)
returns numeric language sql immutable set search_path to '' as $$
  select case
    when p_value is null then 0
    when p_start is null or p_end is null or (p_end - p_start) <= 400 then p_value
    else round(p_value * 365 / (p_end - p_start), 2) end
$$;

-- The first date on or after p_today that falls on the yearly anniversary of p_base (p_base itself if it is still ahead)
create or replace function analytics.cr_next_anniversary(p_base date, p_today date)
returns date language sql immutable set search_path to '' as $$
  select case
    when p_base is null then null
    when p_base >= p_today then p_base
    when (p_base + make_interval(years => extract(year from age(p_today, p_base))::int))::date >= p_today
      then (p_base + make_interval(years => extract(year from age(p_today, p_base))::int))::date
    else (p_base + make_interval(years => extract(year from age(p_today, p_base))::int + 1))::date end
$$;

-- The scan (no login check: called by the checked wrappers and by the daily job)
create or replace function analytics.contract_scan(p_tenant uuid)
returns table (contract_id uuid, number int, title text, counterparty text, kind text, direction text, currency text,
               value numeric, annual_value numeric, start_date date, end_date date, notice_days int, notice_on date,
               auto_renew boolean, renewal_months int, state text, key_on date, days_left int, committed numeric,
               escalation_pct numeric, next_rise_on date, rise_amount numeric, action text)
language sql stable security definer set search_path to '' as $$
  with base as (
    select c.id, c.number, c.title, c.counterparty, c.kind,
           case c.kind when 'customer' then 'income' when 'vendor' then 'cost' else 'other' end direction,
           coalesce(c.currency, accounting.base_currency(c.tenant_id)) currency,
           coalesce(c.value, 0) value, analytics.cr_annual(c.value, c.start_date, c.end_date) annual,
           c.start_date, c.end_date, c.notice_days,
           case when c.notice_days > 0 then c.end_date - c.notice_days end notice_on,
           c.auto_renew, c.renewal_months, greatest(c.alert_days, 30) win,
           p.escalation_pct,
           analytics.cr_next_anniversary(coalesce(p.escalation_on, (c.start_date + interval '1 year')::date), current_date) rise_on
    from revenue.contracts c
    left join analytics.contract_price_terms p on p.contract_id = c.id
    where c.tenant_id = p_tenant and c.status = 'active' and c.kind in ('customer', 'vendor', 'partner', 'other')
      and c.end_date is not null and c.end_date >= current_date
  ),
  s as (
    select b.*,
           (b.escalation_pct is not null and b.rise_on is not null and (b.auto_renew or b.rise_on <= b.end_date)) has_rise,
           case
             when b.auto_renew and b.notice_on < current_date then 'notice_missed'
             when b.auto_renew and b.notice_on is not null and b.notice_on <= current_date + b.win then 'notice_soon'
             when b.auto_renew and b.notice_on is null and b.end_date <= current_date + b.win then 'notice_soon'
             when not b.auto_renew and b.end_date <= current_date + b.win then 'ending'
             else 'later' end st
    from base b
  ),
  t as (
    select s.*, case when s.has_rise and s.rise_on <= current_date + 60 then true else false end rise_near
    from s
  )
  select t.id, t.number, t.title, t.counterparty, t.kind, t.direction, t.currency, t.value, t.annual,
         t.start_date, t.end_date, t.notice_days, t.notice_on, t.auto_renew, t.renewal_months,
         case when t.st = 'later' and t.rise_near then 'rise_soon' else t.st end,
         case t.st when 'notice_missed' then t.end_date when 'notice_soon' then coalesce(t.notice_on, t.end_date)
                   when 'ending' then t.end_date else coalesce(case when t.rise_near then t.rise_on end, t.notice_on, t.end_date) end,
         (case t.st when 'notice_missed' then t.end_date when 'notice_soon' then coalesce(t.notice_on, t.end_date)
                    when 'ending' then t.end_date else coalesce(case when t.rise_near then t.rise_on end, t.notice_on, t.end_date) end) - current_date,
         case when t.auto_renew then round(t.annual * t.renewal_months / 12.0, 2) end,
         case when t.has_rise then t.escalation_pct end,
         case when t.has_rise then t.rise_on end,
         case when t.has_rise then round(t.annual * t.escalation_pct / 100, 2) end,
         case
           when t.st = 'notice_missed' and t.direction = 'cost' then
             'The notice date (' || to_char(t.notice_on, 'FMDD Mon') || ') has passed, so this renews on ' || to_char(t.end_date, 'FMDD Mon YYYY')
             || ' for ' || t.renewal_months || ' months, about ' || to_char(round(t.annual * t.renewal_months / 12.0), 'FM999,999,999,990') || ' '
             || t.currency || '. Ask the supplier for an exit or a better price, and put the next notice date in your diary.'
           when t.st = 'notice_missed' then
             'The notice date (' || to_char(t.notice_on, 'FMDD Mon') || ') has passed, so this renews on ' || to_char(t.end_date, 'FMDD Mon YYYY')
             || ' for ' || t.renewal_months || ' months. Plan the price conversation for the next renewal.'
           when t.st = 'notice_soon' and t.direction = 'cost' then
             'Decide by ' || to_char(coalesce(t.notice_on, t.end_date), 'FMDD Mon YYYY') || ' whether to keep this. After that it renews for '
             || t.renewal_months || ' months. Compare suppliers or ask for a lower price before the date.'
           when t.st = 'notice_soon' and t.direction = 'income' then
             'Speak to the customer before ' || to_char(coalesce(t.notice_on, t.end_date), 'FMDD Mon YYYY') || ' to confirm they will renew, and agree any price change in time.'
           when t.st = 'notice_soon' then
             'Decide by ' || to_char(coalesce(t.notice_on, t.end_date), 'FMDD Mon YYYY') || ' whether to keep this. After that it renews for ' || t.renewal_months || ' months.'
           when t.st = 'ending' and t.direction = 'income' then
             'Ends on ' || to_char(t.end_date, 'FMDD Mon YYYY') || ' and does not renew by itself. Agree a renewal with the customer or this income stops.'
           when t.st = 'ending' and t.direction = 'cost' then
             'Ends on ' || to_char(t.end_date, 'FMDD Mon YYYY') || ' and does not renew by itself. Renew it or line up a replacement so there is no gap.'
           when t.st = 'ending' then
             'Ends on ' || to_char(t.end_date, 'FMDD Mon YYYY') || ' and does not renew by itself. Renew it or let it go on purpose.'
           when t.rise_near and t.direction = 'cost' then
             'The price goes up ' || trim_scale(t.escalation_pct) || '% on ' || to_char(t.rise_on, 'FMDD Mon YYYY') || ', about '
             || to_char(round(t.annual * t.escalation_pct / 100), 'FM999,999,999,990') || ' ' || t.currency || ' more a year. Budget for it or negotiate before then.'
           when t.rise_near then
             'The price goes up ' || trim_scale(t.escalation_pct) || '% on ' || to_char(t.rise_on, 'FMDD Mon YYYY') || ', about '
             || to_char(round(t.annual * t.escalation_pct / 100), 'FM999,999,999,990') || ' ' || t.currency || ' more a year. Tell the customer in good time.'
           else '' end
  from t
$$;

-- What the card shows: money per currency, then the contracts that need attention first
create or replace function analytics.contract_radar(p_tenant uuid, p_limit int default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return (
    with s as (select * from analytics.contract_scan(p_tenant)),
    shown as (
      select * from s
      where state <> 'later' or end_date <= current_date + 365 or next_rise_on is not null
      order by case state when 'notice_missed' then 1 when 'notice_soon' then 2 when 'ending' then 3 when 'rise_soon' then 4 else 5 end,
               key_on, annual_value desc, number
      limit least(greatest(coalesce(p_limit, 30), 1), 200)
    )
    select jsonb_build_object(
      'total', (select count(*) from s where state <> 'later'),
      'tracked', (select count(*) from s),
      'by_state', (select jsonb_build_object('notice_missed', count(*) filter (where state = 'notice_missed'),
                                            'notice_soon', count(*) filter (where state = 'notice_soon'),
                                            'ending', count(*) filter (where state = 'ending'),
                                            'rise_soon', count(*) filter (where state = 'rise_soon')) from s),
      'money', coalesce((
        select jsonb_agg(jsonb_build_object(
                 'currency', m.currency,
                 'income_in_play', m.income_in_play, 'cost_in_play', m.cost_in_play,
                 'locked_in_cost', m.locked_in_cost, 'rise_cost', m.rise_cost, 'rise_income', m.rise_income)
               order by m.income_in_play + m.cost_in_play desc)
        from (
          select currency,
                 coalesce(sum(annual_value) filter (where direction = 'income' and state in ('notice_missed', 'notice_soon', 'ending')), 0) income_in_play,
                 coalesce(sum(annual_value) filter (where direction = 'cost' and state in ('notice_missed', 'notice_soon', 'ending')), 0) cost_in_play,
                 coalesce(sum(committed) filter (where direction = 'cost' and state = 'notice_missed'), 0) locked_in_cost,
                 coalesce(sum(rise_amount) filter (where direction = 'cost' and next_rise_on <= current_date + 90), 0) rise_cost,
                 coalesce(sum(rise_amount) filter (where direction = 'income' and next_rise_on <= current_date + 90), 0) rise_income
          from s group by currency
        ) m where m.income_in_play + m.cost_in_play + m.rise_cost + m.rise_income > 0), '[]'::jsonb),
      'contracts', coalesce((select jsonb_agg(to_jsonb(shown) || jsonb_build_object('href', '/dashboard/docs/contracts/' || shown.contract_id)
                              order by case shown.state when 'notice_missed' then 1 when 'notice_soon' then 2 when 'ending' then 3 when 'rise_soon' then 4 else 5 end,
                                       shown.key_on, shown.annual_value desc, shown.number) from shown), '[]'::jsonb)));
  end;
$$;

-- Set or clear the yearly price rise on one contract
create or replace function analytics.contract_price_save(p_tenant uuid, p_contract uuid, p_pct numeric, p_on date default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if not exists (select 1 from revenue.contracts c where c.id = p_contract and c.tenant_id = p_tenant) then
    raise exception 'Contract not found' using errcode = 'P0002';
  end if;
  if coalesce(p_pct, 0) <= 0 then
    delete from analytics.contract_price_terms where contract_id = p_contract and tenant_id = p_tenant;
  else
    if p_pct > 100 then raise exception 'A yearly price rise above 100%% looks like a mistake'; end if;
    insert into analytics.contract_price_terms (contract_id, tenant_id, escalation_pct, escalation_on, updated_by)
    values (p_contract, p_tenant, round(p_pct, 2), p_on, (select auth.uid()))
    on conflict (contract_id) do update
      set escalation_pct = excluded.escalation_pct, escalation_on = excluded.escalation_on,
          updated_by = excluded.updated_by, updated_at = now();
  end if;
  return analytics.contract_radar(p_tenant, 30);
end $$;

-- Daily at 07:38 UTC: tell each owner about the biggest contracts that need a decision (three a day at most, each only once):
-- a missed notice date (now locked in), a notice date within 14 days, or a price rise within 30 days.
-- revenue.daily_contracts already sends the plain date alert to the contract owner; this adds the money.
create or replace function analytics.contract_radar_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t uuid; r record; n int := 0; v_rows int;
begin
  for t in select distinct c.tenant_id from revenue.contracts c
            where c.status = 'active' and c.end_date between current_date and current_date + 800 loop
    begin
      for r in
        select * from (
          select s.*,
                 case when s.state = 'notice_missed' then 'missed:' || s.contract_id || ':' || s.end_date
                      when s.state = 'notice_soon' and s.days_left <= 14 then 'notice:' || s.contract_id || ':' || s.key_on
                      when s.next_rise_on <= current_date + 30 then 'rise:' || s.contract_id || ':' || s.next_rise_on end dk
          from analytics.contract_scan(t) s
        ) x
        where x.dk is not null
          and not exists (select 1 from crm.notifications nn where nn.tenant_id = t and nn.dedupe_key = 'cradar:' || x.dk)
        order by x.annual_value desc limit 3
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t, m.user_id,
               left(case when r.dk like 'missed:%' then 'Locked in: ' || r.title
                         when r.dk like 'notice:%' then 'Decide by ' || to_char(r.key_on, 'FMDD Mon') || ': ' || r.title
                         else 'Price rise coming: ' || r.title end, 200),
               left(r.counterparty || ' (' || to_char(round(r.annual_value), 'FM999,999,999,990') || ' ' || r.currency || E' a year). ' || r.action, 2000),
               '/dashboard/crm#contracts', 'cradar:' || r.dk, 'insights'
        from public.tenant_members m where m.tenant_id = t and m.role = 'owner'
        on conflict do nothing;
        get diagnostics v_rows = row_count;
        n := n + v_rows;
      end loop;
    exception when others then
      raise warning 'contract radar % failed: %', t, sqlerrm;
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.cr_annual(numeric, date, date), analytics.cr_next_anniversary(date, date),
  analytics.contract_scan(uuid), analytics.contract_radar_tick() from public, anon, authenticated;
revoke all on function analytics.contract_radar(uuid, int), analytics.contract_price_save(uuid, uuid, numeric, date) from public, anon;
grant execute on function analytics.contract_radar(uuid, int), analytics.contract_price_save(uuid, uuid, numeric, date) to authenticated;

select cron.schedule('contract-radar-daily', '38 7 * * *', 'select analytics.contract_radar_tick()')
 where not exists (select 1 from cron.job where jobname = 'contract-radar-daily');
