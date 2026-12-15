-- 6330 Rent & lease renewal clock.
--
-- The leases the company PAYS (premises, vehicles, equipment) already live in the IFRS 16 register: accounting.leases, with the
-- monthly schedule in accounting.lease_periods and every change of payment in accounting.lease_modifications. What was missing is
-- the calendar: when each lease ends, by what date the landlord must be told, and how much the rent rose against last year.
--
-- Not duplicated: the contract radar (5840) covers customer and supplier contracts in revenue.contracts. Leases are not there,
-- they have their own register, so nothing here reads revenue.contracts. Asset care (5870) covers maintenance, not leases.
-- Rental income (accounting.rental_leases) is the lessor side and is left alone.
--
-- Reused: accounting.leases / lease_periods / lease_modifications (payment, start, term, end), accounting.base_currency,
-- analytics.ceo_role (owners, admins and accountants, like the CEO view), crm.notifications with deduplication.
-- New: analytics.lease_terms, one optional row per lease for the notice period and whether the lease renews by itself, because
-- the lease register has no column for either.
--
-- Rules, no AI:
--   end date      last scheduled period end, or start date + term when no schedule exists yet
--   notice date   end date - notice days (only when notice days are recorded)
--   rent now      accounting.leases.payment (a month)
--   rent a year ago  the payment before the first change made in the last 365 days (the lease payment if there was no change)
--   rise          rent now - rent a year ago, when positive
-- States, most urgent first:
--   holding_over  the end date has passed and the lease is still active: still paying with no agreed term
--   notice_missed renews by itself, the notice date has passed, the end date has not: locked in for another period
--   notice_soon   the notice date falls in the next 60 days: tell the landlord whether you stay
--   ending        no notice date ahead and the lease ends within 120 days
--   rose          the monthly rent went up in the last 365 days
--   later         nothing due
-- A lease that was terminated (a terminate row in lease_modifications) or has status ended is left out.
-- The register is monthly (one payment a month), so a year is 12 payments.

create table if not exists analytics.lease_terms (
  lease_id       uuid primary key references accounting.leases(id) on delete cascade,
  tenant_id      uuid not null references public.tenants(id) on delete cascade,
  notice_days    int not null check (notice_days between 0 and 730),
  auto_renew     boolean not null default false,
  renewal_months int not null default 12 check (renewal_months between 1 and 120),
  updated_by     uuid,
  updated_at     timestamptz not null default now()
);
create index if not exists lease_terms_tenant_idx on analytics.lease_terms (tenant_id);
alter table analytics.lease_terms enable row level security;
revoke all on analytics.lease_terms from public, anon, authenticated;

-- What sort of lease it is, from the name and the lessor
create or replace function analytics.lc_kind(p_name text, p_lessor text)
returns text language sql immutable set search_path to '' as $$
  select case
    when h ~* '(car park|parking)' then 'premises'
    when h ~* '\m(vehicles?|vans?|trucks?|lorry|lorries|cars?|fleet|trailers?|pickup|motorbikes?|minibus|bus|tractor)\M' then 'vehicle'
    when h ~* '(equipment|machine|machinery|printer|copier|forklift|generator|compressor|scanner|plant|tools?|laptops?|computers?|servers?)' then 'equipment'
    when h ~* '(rent|office|shop|store|warehouse|premises|building|land|unit|showroom|studio|factory|workshop|depot|property|floor|suite)' then 'premises'
    else 'other' end
  from (select coalesce(p_name, '') || ' ' || coalesce(p_lessor, '') h) x
$$;

-- The scan (no login check: called by the checked wrappers and by the daily job)
create or replace function analytics.lease_scan(p_tenant uuid)
returns table (lease_id uuid, name text, lessor text, kind text, currency text, payment numeric, last_year_payment numeric,
               rise_amount numeric, rise_pct numeric, last_rise_on date, start_date date, end_date date, notice_days int,
               notice_on date, auto_renew boolean, renewal_months int, has_terms boolean, state text, key_on date,
               days_left int, committed numeric, action text)
language sql stable security definer set search_path to '' as $$
  with base as (
    select l.id, l.name, l.lessor, analytics.lc_kind(l.name, l.lessor) kind,
           accounting.base_currency(l.tenant_id) currency, l.payment, l.start_date,
           coalesce((select max(p.period_end) from accounting.lease_periods p where p.lease_id = l.id),
                    (l.start_date + make_interval(months => l.term_months) - interval '1 day')::date) end_date,
           coalesce((select m.old_payment from accounting.lease_modifications m
                      where m.lease_id = l.id and m.kind = 'modify' and m.mod_date > current_date - 365
                      order by m.mod_date, m.created_at limit 1), l.payment) last_year,
           (select max(m.mod_date) from accounting.lease_modifications m
             where m.lease_id = l.id and m.kind = 'modify' and m.mod_date > current_date - 365
               and m.new_payment > m.old_payment) rise_on,
           t.notice_days, coalesce(t.auto_renew, false) auto_renew, coalesce(t.renewal_months, 12) renewal_months,
           (t.lease_id is not null) has_terms
    from accounting.leases l
    left join analytics.lease_terms t on t.lease_id = l.id
    where l.tenant_id = p_tenant and l.status = 'active'
      and not exists (select 1 from accounting.lease_modifications m where m.lease_id = l.id and m.kind = 'terminate')
  ),
  s as (
    select b.*, case when b.notice_days is not null then b.end_date - b.notice_days end notice_on,
           greatest(b.payment - b.last_year, 0) rise
    from base b
  ),
  t as (
    select s.*,
           case
             when s.end_date < current_date then 'holding_over'
             when s.auto_renew and s.notice_on is not null and s.notice_on < current_date then 'notice_missed'
             when s.notice_on is not null and s.notice_on between current_date and current_date + 60 then 'notice_soon'
             when s.end_date <= current_date + 120 then 'ending'
             when s.rise > 0 then 'rose'
             else 'later' end st
    from s
  ),
  k as (
    select t.*,
           case t.st when 'notice_soon' then t.notice_on
                     when 'rose' then t.rise_on
                     when 'later' then case when t.notice_on >= current_date then t.notice_on else t.end_date end
                     else t.end_date end key
    from t
  )
  select k.id, k.name, k.lessor, k.kind, k.currency, k.payment, k.last_year,
         case when k.rise > 0 then k.rise end,
         case when k.rise > 0 and k.last_year > 0 then round(k.rise * 100 / k.last_year, 1) end,
         k.rise_on, k.start_date, k.end_date, k.notice_days, k.notice_on, k.auto_renew, k.renewal_months, k.has_terms,
         k.st, k.key, k.key - current_date,
         case when k.st = 'notice_missed' then round(k.payment * k.renewal_months, 2) end,
         case
           when k.st = 'holding_over' then
             'The term ended on ' || to_char(k.end_date, 'FMDD Mon YYYY') || ' but you are still paying '
             || to_char(round(k.payment), 'FM999,999,999,990') || ' ' || k.currency || ' a month. Agree a new term or an exit date in writing.'
           when k.st = 'notice_missed' then
             'The notice date (' || to_char(k.notice_on, 'FMDD Mon YYYY') || ') has passed, so this renews for ' || k.renewal_months
             || ' months from ' || to_char(k.end_date + 1, 'FMDD Mon YYYY') || ', about '
             || to_char(round(k.payment * k.renewal_months), 'FM999,999,999,990') || ' ' || k.currency
             || '. Ask for a better rent or an early exit, and diary the next notice date.'
           when k.st = 'notice_soon' and k.auto_renew then
             'Tell ' || coalesce(nullif(k.lessor, ''), 'the landlord') || ' by ' || to_char(k.notice_on, 'FMDD Mon YYYY')
             || ' if you want to leave. After that it renews for ' || k.renewal_months || ' months at '
             || to_char(round(k.payment), 'FM999,999,999,990') || ' ' || k.currency || ' a month.'
           when k.st = 'notice_soon' then
             'Tell ' || coalesce(nullif(k.lessor, ''), 'the landlord') || ' by ' || to_char(k.notice_on, 'FMDD Mon YYYY')
             || ' whether you are renewing or leaving. The lease ends on ' || to_char(k.end_date, 'FMDD Mon YYYY') || '.'
           when k.st = 'ending' and k.notice_days is null then
             'Ends on ' || to_char(k.end_date, 'FMDD Mon YYYY') || '. Record the notice period so the deadline shows here, then speak to '
             || coalesce(nullif(k.lessor, ''), 'the landlord') || ' about renewing or leaving.'
           when k.st = 'ending' then
             'Ends on ' || to_char(k.end_date, 'FMDD Mon YYYY') || ' and the notice date has passed. Agree a renewal or an exit with '
             || coalesce(nullif(k.lessor, ''), 'the landlord') || ' now so there is no gap.'
           when k.st = 'rose' then
             'The monthly rent went from ' || to_char(round(k.last_year), 'FM999,999,999,990') || ' to '
             || to_char(round(k.payment), 'FM999,999,999,990') || ' ' || k.currency || ' (up '
             || to_char(round(k.rise * 100 / nullif(k.last_year, 0), 1), 'FM990.0') || '%) in the last year, '
             || to_char(round(k.rise * 12), 'FM999,999,999,990') || ' ' || k.currency || ' more a year.'
           else '' end
  from k
$$;

-- What the card shows
create or replace function analytics.lease_clock(p_tenant uuid, p_limit int default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  with s as (select * from analytics.lease_scan(p_tenant)),
  shown as (
    select * from s
    where state <> 'later' or end_date <= current_date + 365 or rise_amount is not null
    order by case state when 'holding_over' then 1 when 'notice_missed' then 2 when 'notice_soon' then 3 when 'ending' then 4
                        when 'rose' then 5 else 6 end, key_on, payment desc, name
    limit least(greatest(coalesce(p_limit, 30), 1), 200)
  ),
  tot as (
    select coalesce(sum(payment), 0) monthly, coalesce(sum(last_year_payment), 0) monthly_last_year,
           coalesce(sum(rise_amount), 0) rise_monthly, count(*) tracked,
           count(*) filter (where rise_amount is not null) rise_count,
           count(*) filter (where state in ('holding_over', 'notice_missed', 'notice_soon', 'ending')) due,
           count(*) filter (where not has_terms and end_date <= current_date + 365) missing_terms,
           coalesce(max(currency), accounting.base_currency(p_tenant)) currency
    from s
  )
  select jsonb_build_object(
    'currency', tot.currency, 'tracked', tot.tracked, 'due', tot.due,
    'monthly_total', tot.monthly, 'yearly_total', tot.monthly * 12,
    'monthly_last_year', tot.monthly_last_year,
    'rise_monthly', tot.rise_monthly, 'rise_yearly', tot.rise_monthly * 12, 'rise_count', tot.rise_count,
    'rise_pct', case when tot.monthly_last_year > 0 and tot.rise_monthly > 0 then round(tot.rise_monthly * 100 / tot.monthly_last_year, 1) end,
    'missing_terms', tot.missing_terms,
    'by_state', (select jsonb_build_object(
        'holding_over', count(*) filter (where state = 'holding_over'), 'notice_missed', count(*) filter (where state = 'notice_missed'),
        'notice_soon', count(*) filter (where state = 'notice_soon'), 'ending', count(*) filter (where state = 'ending'),
        'rose', count(*) filter (where state = 'rose')) from s),
    'by_kind', coalesce((select jsonb_agg(jsonb_build_object('kind', x.kind, 'count', x.n, 'monthly', x.m) order by x.m desc)
                           from (select kind, count(*) n, sum(payment) m from s group by kind) x), '[]'::jsonb),
    'sentence',
      case when tot.tracked = 0 then 'No active leases on record.'
      else 'You pay ' || to_char(round(tot.monthly), 'FM999,999,999,990') || ' ' || tot.currency || ' a month across ' || tot.tracked
           || case when tot.tracked = 1 then ' lease' else ' leases' end || ' (' || to_char(round(tot.monthly * 12), 'FM999,999,999,990') || ' a year).'
           || case when tot.due > 0 then ' ' || tot.due || case when tot.due = 1 then ' needs' else ' need' end || ' a decision now.' else '' end
           || case when tot.rise_monthly > 0 then ' Rent is up ' || to_char(round(tot.rise_monthly), 'FM999,999,999,990') || ' a month on last year'
                || case when tot.monthly_last_year > 0 then ' (' || to_char(round(tot.rise_monthly * 100 / tot.monthly_last_year, 1), 'FM990.0') || '%).' else '.' end
              else '' end
      end,
    'leases', coalesce((select jsonb_agg(to_jsonb(shown) order by case shown.state when 'holding_over' then 1 when 'notice_missed' then 2
                          when 'notice_soon' then 3 when 'ending' then 4 when 'rose' then 5 else 6 end, shown.key_on, shown.payment desc, shown.name)
                        from shown), '[]'::jsonb))
  into v from tot;
  return v;
end $$;

-- Record the notice period and renewal terms of one lease (empty notice days clears them)
create or replace function analytics.lease_terms_save(p_tenant uuid, p_lease uuid, p_notice_days int,
                                                      p_auto_renew boolean default false, p_renewal_months int default 12)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if not exists (select 1 from accounting.leases l where l.id = p_lease and l.tenant_id = p_tenant) then
    raise exception 'Lease not found' using errcode = 'P0002';
  end if;
  if p_notice_days is null then
    delete from analytics.lease_terms where lease_id = p_lease and tenant_id = p_tenant;
  else
    if p_notice_days < 0 or p_notice_days > 730 then raise exception 'Notice period must be between 0 and 730 days'; end if;
    if coalesce(p_renewal_months, 12) < 1 or coalesce(p_renewal_months, 12) > 120 then
      raise exception 'Renewal period must be between 1 and 120 months';
    end if;
    insert into analytics.lease_terms (lease_id, tenant_id, notice_days, auto_renew, renewal_months, updated_by)
    values (p_lease, p_tenant, p_notice_days, coalesce(p_auto_renew, false), coalesce(p_renewal_months, 12), (select auth.uid()))
    on conflict (lease_id) do update
      set notice_days = excluded.notice_days, auto_renew = excluded.auto_renew,
          renewal_months = excluded.renewal_months, updated_by = excluded.updated_by, updated_at = now();
  end if;
  return analytics.lease_clock(p_tenant, 30);
end $$;

-- Daily at 10:06 UTC: tell each owner about the biggest leases that need a decision (three a day at most, each only once):
-- holding over, notice date missed (now locked in), notice date within 30 days, or a rent rise in the last 30 days.
create or replace function analytics.lease_clock_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t uuid; r record; n int := 0; v_rows int;
begin
  for t in select distinct l.tenant_id from accounting.leases l where l.status = 'active' loop
    begin
      for r in
        select * from (
          select s.*,
                 case when s.state = 'holding_over' then 'over:' || s.lease_id || ':' || s.end_date
                      when s.state = 'notice_missed' then 'missed:' || s.lease_id || ':' || s.end_date
                      when s.state = 'notice_soon' and s.days_left <= 30 then 'notice:' || s.lease_id || ':' || s.notice_on
                      when s.rise_amount is not null and s.last_rise_on >= current_date - 30 then 'rise:' || s.lease_id || ':' || s.last_rise_on end dk
          from analytics.lease_scan(t) s
        ) x
        where x.dk is not null
          and not exists (select 1 from crm.notifications nn where nn.tenant_id = t and nn.dedupe_key = 'lclock:' || x.dk)
        order by x.payment desc limit 3
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t, m.user_id,
               left(case when r.dk like 'over:%' then 'Lease past its end date: ' || r.name
                         when r.dk like 'missed:%' then 'Lease locked in: ' || r.name
                         when r.dk like 'notice:%' then 'Tell the landlord by ' || to_char(r.notice_on, 'FMDD Mon') || ': ' || r.name
                         else 'Rent went up: ' || r.name end, 200),
               left(coalesce(nullif(r.lessor, ''), 'Lease') || ' (' || to_char(round(r.payment), 'FM999,999,999,990') || ' ' || r.currency
                    || E' a month). ' || r.action, 2000),
               '/dashboard/accounting/assets#leaseclock', 'lclock:' || r.dk, 'insights'
        from public.tenant_members m where m.tenant_id = t and m.role = 'owner'
        on conflict do nothing;
        get diagnostics v_rows = row_count;
        n := n + v_rows;
      end loop;
    exception when others then
      raise warning 'lease clock % failed: %', t, sqlerrm;
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.lc_kind(text, text), analytics.lease_scan(uuid), analytics.lease_clock_tick()
  from public, anon, authenticated;
revoke all on function analytics.lease_clock(uuid, int), analytics.lease_terms_save(uuid, uuid, int, boolean, int) from public, anon;
grant execute on function analytics.lease_clock(uuid, int), analytics.lease_terms_save(uuid, uuid, int, boolean, int) to authenticated;

select cron.schedule('lease-clock-daily', '6 10 * * *', 'select analytics.lease_clock_tick()')
 where not exists (select 1 from cron.job where jobname = 'lease-clock-daily');
