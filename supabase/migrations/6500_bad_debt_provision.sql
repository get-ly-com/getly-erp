-- 6500 Bad debt provision.
--
-- The company already has an expected-credit-loss engine (accounting.ecl_rates, ecl_preview, run_ecl, allowance account 1290,
-- expense 6310). Its rates are typed in by hand, or the starter set 1% / 3% / 10% / 25% / 50%. This asks the question the
-- rates should come from: "of the money that was this old and unpaid, how much did we really end up writing off?"
--
-- How the history is read (no new tables, nothing is booked, nothing is changed):
--   * Month-ends from 24 months back to 7 months back are taken as snapshots (7 months, so every snapshot has a full 180
--     days of outcome behind it). At each snapshot the open invoices are rebuilt with accounting.open_items_at, and sorted by
--     days past due into: not yet due, 1-30, 31-60, 61-90, 91-180, over 180.
--   * The loss for an open invoice is what was written off on it (accounting.payments with is_write_off, not voided) in the
--     180 days after the snapshot, capped at what was open. Loss rate = written off / was open, by bucket, all snapshots together.
--   * A bucket uses the company's own history only when at least 20 different invoices passed through it. With fewer, the rate
--     comes from the company's current ECL rates (or the starter set if it has none) and the card says so: 'thin_history'.
--   * Provision needed = what is owed today in each bucket x that bucket's rate. It is set against the allowance actually in the
--     ledger (account 1290) and against what the company's own ECL rates would give today. The gap is the provision to book.
--     Booking stays with the existing run_ecl, after the rates are saved.
-- Caveat: credit notes issued after a snapshot are not added back by open_items_at, so old exposure can read slightly low.
-- Rules only, no AI. Read only. Owners, admins and accountants (analytics.ceo_role), like the CEO view.

-- Which bucket a number of days past due falls in (the lower bound of the bucket)
create or replace function analytics.bdp_bucket(p_days int)
returns int language sql immutable set search_path to '' as $$
  select case when p_days <= 0 then 0 when p_days <= 30 then 1 when p_days <= 60 then 31
              when p_days <= 90 then 61 when p_days <= 180 then 91 else 181 end
$$;

create or replace function analytics.bdp_label(p_min int)
returns text language sql immutable set search_path to '' as $$
  select case p_min when 0 then 'Not yet due' when 1 then '1-30 days past due' when 31 then '31-60 days past due'
                    when 61 then '61-90 days past due' when 91 then '91-180 days past due' else 'Over 180 days past due' end
$$;

-- The rate the company uses today for a bucket: its own ECL rates, else the starter set the ECL engine installs
create or replace function analytics.bdp_current_rate(p_tenant uuid, p_min int)
returns numeric language sql stable security definer set search_path to '' as $$
  select coalesce(
    (select r.rate from accounting.ecl_rates r where r.tenant_id = p_tenant and r.min_days <= p_min order by r.min_days desc limit 1),
    case when exists (select 1 from accounting.ecl_rates r where r.tenant_id = p_tenant) then 0
         else case p_min when 0 then 0.01 when 1 then 0.03 when 31 then 0.10 when 61 then 0.25 else 0.50 end end)
$$;

-- What happened to open invoices in the past: per bucket, how many invoices, how much was open, how much was written off after
create or replace function analytics.bdp_history(p_tenant uuid, p_today date)
returns table (min_days int, invoices int, exposure numeric, loss numeric)
language sql stable security definer set search_path to '' as $$
  with snaps as (
    select ((date_trunc('month', p_today) - make_interval(months => n))::date - 1) as s from generate_series(7, 24) n
  ), items as (
    select o.doc_id, analytics.bdp_bucket(greatest(sn.s - o.due_date, 0)) as b, o.base_open,
           least(o.base_open, coalesce((select sum(p.control_amount) from accounting.payments p
              where p.invoice_id = o.doc_id and p.is_write_off and p.voided_at is null
                and p.payment_date > sn.s and p.payment_date <= sn.s + 180), 0)) as lost
      from snaps sn
      cross join lateral accounting.open_items_at(p_tenant, 'receivable', sn.s) o
     where o.base_open > 0.004
  )
  select b, count(distinct doc_id)::int, round(sum(base_open), 2), round(sum(lost), 2) from items group by b
$$;

-- The whole answer for one company. No role check: callers are bad_debt_provision (checks) and the daily job.
create or replace function analytics.bdp_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_min_sample constant int := 20;
  c_material constant numeric := 0.10;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_rows jsonb; v_cust jsonb; v_status text; v_sentence text;
  v_recv numeric; v_req numeric; v_now numeric; v_held numeric; v_gap numeric; v_thr numeric; v_wo numeric; v_wo_n int;
  v_thin int;
begin
  with bdp_h as (
    select * from analytics.bdp_history(p_tenant, p_today)
  ), today_items as (
    select o.doc_id, analytics.bdp_bucket(greatest(p_today - o.due_date, 0)) b, o.base_open
      from accounting.open_items_at(p_tenant, 'receivable', p_today) o where o.base_open > 0.004
  ), buckets as (
    select m as min_days from unnest(array[0, 1, 31, 61, 91, 181]) m
  ), rated as (
    select bk.min_days,
           coalesce(h.invoices, 0) hist_invoices, coalesce(h.exposure, 0) hist_exposure, coalesce(h.loss, 0) hist_loss,
           analytics.bdp_current_rate(p_tenant, bk.min_days) set_rate,
           case when coalesce(h.invoices, 0) >= c_min_sample and h.exposure > 0 then round(h.loss / h.exposure, 4)
                else analytics.bdp_current_rate(p_tenant, bk.min_days) end use_rate,
           case when coalesce(h.invoices, 0) >= c_min_sample and h.exposure > 0 then 'history' else 'thin_history' end basis,
           coalesce((select sum(t.base_open) from today_items t where t.b = bk.min_days), 0) owed,
           (select count(*) from today_items t where t.b = bk.min_days) n
      from buckets bk left join bdp_h h on h.min_days = bk.min_days
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'min_days', min_days, 'label', analytics.bdp_label(min_days), 'invoices', n, 'owed', round(owed, 2),
           'rate', use_rate, 'rate_now', set_rate, 'basis', basis,
           'sample_invoices', hist_invoices, 'sample_exposure', hist_exposure, 'sample_written_off', hist_loss,
           'provision', round(owed * use_rate, 2), 'provision_at_your_rates', round(owed * set_rate, 2)) order by min_days), '[]'::jsonb),
         coalesce(sum(owed), 0), coalesce(sum(owed * use_rate), 0), coalesce(sum(owed * set_rate), 0),
         count(*) filter (where basis = 'thin_history' and owed > 0)::int
    into v_rows, v_recv, v_req, v_now, v_thin
    from rated;
  v_req := round(v_req, 2); v_now := round(v_now, 2);

  select coalesce(sum(p.control_amount), 0), count(*)::int into v_wo, v_wo_n
    from accounting.payments p join accounting.invoices i on i.id = p.invoice_id
   where p.tenant_id = p_tenant and p.is_write_off and p.voided_at is null and i.status <> 'void'
     and p.payment_date > p_today - 730 and p.payment_date <= p_today;

  v_held := round(-accounting.account_balance_at(p_tenant, '1290', p_today), 2);
  v_gap := round(v_req - v_held, 2);
  v_thr := greatest(1, c_material * v_req);
  v_status := case when v_recv <= 0 then 'no_receivables' when v_gap > v_thr then 'under' when v_gap < -v_thr then 'over' else 'ok' end;

  select coalesce(jsonb_agg(jsonb_build_object('customer', q.name, 'owed', q.owed, 'oldest_days', q.oldest, 'provision', q.prov) order by q.prov desc), '[]'::jsonb)
    into v_cust from (
    select c.name, round(sum(t.base_open), 2) owed, max(greatest(p_today - t.due_date, 0)) oldest,
           round(sum(t.base_open * (select (e->>'rate')::numeric from jsonb_array_elements(v_rows) e
                                     where (e->>'min_days')::int = analytics.bdp_bucket(greatest(p_today - t.due_date, 0)))), 2) prov
      from accounting.open_items_at(p_tenant, 'receivable', p_today) t
      join accounting.invoices i on i.id = t.doc_id join accounting.customers c on c.id = i.customer_id
     where t.base_open > 0.004
     group by c.id, c.name
     order by 4 desc limit 5) q where q.prov > 0;

  v_sentence := case v_status
    when 'no_receivables' then 'Nothing is owed to you right now, so no provision is needed.'
    when 'under' then format('Based on what you have really written off, about %s of the %s owed may not be collected. The allowance in your books is %s, so about %s more is needed.',
        to_char(v_req, 'FM999,999,999,990'), to_char(v_recv, 'FM999,999,999,990'), to_char(v_held, 'FM999,999,999,990'), to_char(v_gap, 'FM999,999,999,990'))
    when 'over' then format('Based on what you have really written off, about %s of the %s owed may not be collected. The allowance in your books is %s, which is %s more than needed.',
        to_char(v_req, 'FM999,999,999,990'), to_char(v_recv, 'FM999,999,999,990'), to_char(v_held, 'FM999,999,999,990'), to_char(-v_gap, 'FM999,999,999,990'))
    else format('Based on what you have really written off, about %s of the %s owed may not be collected. The allowance in your books (%s) covers it.',
        to_char(v_req, 'FM999,999,999,990'), to_char(v_recv, 'FM999,999,999,990'), to_char(v_held, 'FM999,999,999,990')) end
    || case when v_status = 'no_receivables' then ''
            when v_thin > 0 then format(' %s age band%s with money owed ha%s too little history, so %s used your saved loss rates.', v_thin, case when v_thin = 1 then '' else 's' end, case when v_thin = 1 then 's' else 've' end, case when v_thin = 1 then 'it' else 'they' end)
            when v_wo_n = 0 then ' You have not written off any invoice in the last two years, so the rates are zero.'
            else '' end;

  return jsonb_build_object(
    'currency', v_cur, 'as_of', p_today, 'status', v_status,
    'receivables', round(v_recv, 2), 'provision_needed', v_req, 'provision_at_your_rates', v_now,
    'allowance_booked', v_held, 'to_book', v_gap,
    'written_off_last_2y', round(v_wo, 2), 'write_offs_last_2y', v_wo_n,
    'buckets', v_rows, 'customers', v_cust, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.bad_debt_provision(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.bdp_build(p_tenant, current_date);
end $$;

-- Daily at 11:00 UTC: tell the owners once a month when the allowance in the books is clearly short
create or replace function analytics.bdp_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m2.tenant_id from public.tenant_members m2
     where m2.role = 'owner'
       and exists (select 1 from accounting.invoices i where i.tenant_id = m2.tenant_id and i.status in ('sent', 'partial'))
  loop
    begin
      g := analytics.bdp_build(t.tenant_id, current_date);
      if g->>'status' = 'under' then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Bad debt allowance looks short', g->>'sentence',
               '/dashboard/accounting/collections#bad-debt', 'baddebt:under:' || v_key, 'insights'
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

revoke all on function analytics.bdp_bucket(int), analytics.bdp_label(int), analytics.bdp_current_rate(uuid, int),
  analytics.bdp_history(uuid, date), analytics.bdp_build(uuid, date), analytics.bdp_notify_all() from public, anon, authenticated;
revoke all on function analytics.bad_debt_provision(uuid) from public, anon;
grant execute on function analytics.bad_debt_provision(uuid) to authenticated;

select cron.schedule('bad-debt-provision-daily', '0 11 * * *', 'select analytics.bdp_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'bad-debt-provision-daily');
