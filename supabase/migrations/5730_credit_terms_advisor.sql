-- 5730 Credit Terms Advisor.
--
-- Credit control (1101 collections, Credit control tab) already stores each customer's terms and limit and holds orders
-- over the limit, and the auto-chase ladder (5300) sends reminders on overdue invoices. Neither says what the terms and
-- limit SHOULD be. This looks at how each customer has actually paid and suggests both, with the rule that produced it.
-- It reads only: invoices, payments, open items (accounting.coll_open_items), the existing terms
-- (accounting.customer_credit_terms.terms_days, else the company default in accounting.collection_settings) and the
-- existing limit (accounting.customers.credit_limit). No new tables, no AI. It never sends anything (that is 5300).
--
-- History = invoices fully paid in the last 24 months (paid day = the last counted payment, else paid_at). A customer
-- needs at least 3 of them before any suggestion is made. Per customer:
--   days to pay    paid day - invoice date (average, 75th percentile = "the habit", spread = standard deviation)
--   days late      paid day - due date, never below zero when averaged; on-time % = paid on or before the due date
-- Rules, first match wins (terms steps are 7, 14, 30, 45, 60, 90; "current" = the terms in use; the habit is the
-- 75th percentile of days to pay):
--   very_late      average days late over 30, or an invoice open more than 60 days overdue
--                  -> terms of at most 14 days; limit = what they owe now (no new credit until they pay down)
--   erratic        days-to-pay spread over 15, or 1 in 10 payments more than 30 days late
--                  -> terms of at most 30 days; limit = 0.75 x sales over the cover period
--   reliable       80% or more on time and the slowest 1 in 10 within 7 days late
--                  -> keep the current terms; limit = 1.5 x sales over the cover period
--   steady_late    pays late but consistently -> terms raised to the next step at or above their habit (whole days),
--                  so "late" stops being a surprise; never shortened; limit = 1.0 x sales over the cover period
--                  (the caps in very_late and erratic make a second tap change nothing)
-- Cover period = suggested terms + average days late. Sales per day = base-currency sales of the last 365 days
-- (customers newer than that: since their first invoice, but at least 90 days). The limit is never below 1.2 x their
-- biggest invoice of the last year (except very_late) and is rounded up to 2 significant figures.
-- A customer already at the suggested terms and within 20% of the suggested limit shows "no change".

create or replace function analytics.ct_step_up(x numeric) returns int language sql immutable set search_path to '' as $$
  select coalesce((select min(s) from unnest(array[7, 14, 30, 45, 60, 90]) s where s >= x), 90)
$$;
create or replace function analytics.ct_round_up(x numeric) returns numeric language sql immutable set search_path to '' as $$
  select case when x is null or x <= 0 then 0
              else ceil(x / power(10, floor(log(x)) - 1)) * power(10, floor(log(x)) - 1) end
$$;

-- One row per customer that has enough payment history or owes money now. No role check (the callers do it).
create or replace function analytics.ct_compute(p_tenant uuid, p_today date default current_date)
returns table (customer_id uuid, name text, paid_n int, avg_days numeric, habit_days int, spread_days numeric, on_time_pct numeric,
               avg_late numeric, p90_late numeric, cur_terms int, terms_source text, cur_limit numeric, exposure numeric,
               open_n int, oldest_overdue int, sales_12m numeric, rule text, sugg_terms int, sugg_limit numeric,
               change_terms boolean, change_limit boolean)
language sql stable security definer set search_path to '' as $$
  with paid as (
    select i.customer_id, coalesce(i.invoice_date, i.created_at::date) inv_d, coalesce(i.due_date, i.invoice_date, i.created_at::date) due_d,
           coalesce((select max(p.payment_date) from accounting.payments p
                      where p.invoice_id = i.id and p.voided_at is null and not coalesce(p.is_write_off, false)), i.paid_at::date) paid_d
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status = 'paid' and i.customer_id is not null and i.amount > 0),
  hist as (
    select customer_id, (paid_d - inv_d) dtp, (paid_d - due_d) late, (due_d - inv_d) given
      from paid
     where paid_d is not null and paid_d >= p_today - 730 and paid_d <= p_today and paid_d >= inv_d),
  h as (
    select customer_id, count(*)::int n, avg(dtp) avg_dtp, (percentile_cont(0.75) within group (order by dtp))::numeric habit,
           coalesce(stddev_samp(dtp), 0) sd, 100.0 * count(*) filter (where late <= 0) / count(*) ontime,
           avg(greatest(late, 0)) avg_late, (percentile_cont(0.9) within group (order by late))::numeric p90late,
           (percentile_cont(0.5) within group (order by given))::numeric given_med
      from hist group by customer_id having count(*) >= 3),
  oi as (
    select o.customer_id, sum(o.base_balance) expo, count(*)::int n, greatest(max(o.days), 0) oldest
      from accounting.coll_open_items(p_tenant) o group by o.customer_id),
  sales as (
    select i.customer_id,
           sum(coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1))) tot,
           max(coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1))) biggest,
           min(coalesce(i.invoice_date, i.created_at::date)) first_d
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.customer_id is not null and i.amount > 0
       and coalesce(i.invoice_date, i.created_at::date) > p_today - 365 and coalesce(i.invoice_date, i.created_at::date) <= p_today
     group by i.customer_id),
  base as (
    select c.id cid, c.name, h.n, h.avg_dtp, h.habit, h.sd, h.ontime, h.avg_late, h.p90late,
           coalesce(ct.terms_days, cs.default_terms_days) set_terms, h.given_med,
           c.credit_limit, coalesce(oi.expo, 0) expo, coalesce(oi.n, 0) open_n, coalesce(oi.oldest, 0) oldest,
           coalesce(s.tot, 0) tot, coalesce(s.biggest, 0) biggest,
           coalesce(s.tot, 0) / greatest(least(365, p_today - coalesce(s.first_d, p_today)), 90) per_day,
           case when ct.terms_days is not null then 'customer' when cs.default_terms_days is not null then 'company default' else 'invoices' end src
      from accounting.customers c
      left join h on h.customer_id = c.id
      left join oi on oi.customer_id = c.id
      left join sales s on s.customer_id = c.id
      left join accounting.customer_credit_terms ct on ct.customer_id = c.id and ct.tenant_id = p_tenant
      left join accounting.collection_settings cs on cs.tenant_id = p_tenant
     where c.tenant_id = p_tenant and (h.customer_id is not null or oi.customer_id is not null)),
  t as (
    select b.*, case when b.n is null then null else coalesce(b.set_terms, round(b.given_med)::int) end cur,
           case when b.n is null then null
                when b.avg_late > 30 or b.oldest > 60 then 'very_late'
                when b.sd > 15 or b.p90late > 30 then 'erratic'
                when b.ontime >= 80 and b.p90late <= 7 then 'reliable'
                else 'steady_late' end rl
      from base b),
  s2 as (
    select t.*, case t.rl
                  when 'very_late' then least(t.cur, 14)
                  when 'erratic' then least(t.cur, 30)
                  when 'reliable' then t.cur
                  when 'steady_late' then least(90, greatest(analytics.ct_step_up(floor(t.habit)), t.cur)) end st
      from t),
  s3 as (
    select s2.*, case s2.rl
                   when 'very_late' then case when s2.expo > 0 then analytics.ct_round_up(s2.expo)
                                              else analytics.ct_round_up(s2.per_day * (s2.st + s2.avg_late) * 0.5) end
                   else analytics.ct_round_up(greatest(
                          s2.per_day * (s2.st + s2.avg_late) * (case s2.rl when 'erratic' then 0.75 when 'reliable' then 1.5 else 1.0 end),
                          s2.biggest * 1.2)) end sl
      from s2)
  select s3.cid, s3.name, s3.n, round(s3.avg_dtp, 1), round(s3.habit)::int, round(s3.sd, 1), round(s3.ontime, 0), round(s3.avg_late, 1),
         round(s3.p90late, 0), s3.cur, s3.src, s3.credit_limit, round(s3.expo, 2), s3.open_n, s3.oldest, round(s3.tot, 2), s3.rl,
         s3.st, case when s3.rl is null then null else s3.sl end,
         s3.rl is not null and s3.st is distinct from s3.cur,
         s3.rl is not null and s3.sl > 0 and (coalesce(s3.credit_limit, 0) <= 0 or abs(s3.sl - s3.credit_limit) / s3.credit_limit > 0.2)
    from s3
$$;

-- What the card reads. Owners, admins and accountants only (same gate as the CEO view and the other analytics cards).
create or replace function analytics.credit_terms_advisor(p_tenant uuid, p_limit int default 300)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  p_limit := least(greatest(coalesce(p_limit, 300), 1), 1000);
  with c as (
    select v.*, (v.cur_limit > 0 and v.exposure > v.cur_limit) over_limit,
           row_number() over (order by (v.cur_limit > 0 and v.exposure > v.cur_limit) desc,
                              (v.rule = 'very_late') desc, (v.change_terms or v.change_limit) desc nulls last,
                              v.exposure desc, v.customer_id) rn
      from analytics.ct_compute(p_tenant, current_date) v)
  select jsonb_build_object(
    'base', accounting.base_currency(p_tenant), 'as_of', current_date,
    'totals', jsonb_build_object('customers', count(*),
        'with_suggestion', count(*) filter (where rule is not null and (change_terms or change_limit)),
        'over_limit', count(*) filter (where over_limit),
        'very_late', count(*) filter (where rule = 'very_late'),
        'no_history', count(*) filter (where rule is null)),
    'customers', coalesce(jsonb_agg(jsonb_build_object(
        'id', customer_id, 'name', name, 'paid_invoices', paid_n, 'avg_days_to_pay', avg_days, 'habit_days', habit_days,
        'spread_days', spread_days, 'on_time_pct', on_time_pct, 'avg_days_late', avg_late, 'slowest_tenth_late', p90_late,
        'current_terms', cur_terms, 'terms_source', terms_source, 'current_limit', cur_limit, 'exposure', exposure,
        'open_invoices', open_n, 'oldest_overdue_days', oldest_overdue, 'over_limit', over_limit,
        'over_by', case when over_limit then round(exposure - cur_limit, 2) end, 'sales_12m', sales_12m,
        'rule', rule, 'suggested_terms', sugg_terms, 'suggested_limit', sugg_limit,
        'change_terms', coalesce(change_terms, false), 'change_limit', coalesce(change_limit, false)) order by rn)
        filter (where rn <= p_limit), '[]'::jsonb))
  into v_out from c;
  return v_out;
end $$;

-- One tap: write the suggestion into the existing columns. The numbers are recomputed here, never taken from the
-- screen. Terms go to customer_credit_terms.terms_days (only that column; discount and hold settings are kept) and
-- the limit to customers.credit_limit, each only when that column exists. A note is left on the customer's follow-up
-- history so the change can be seen and undone by hand.
create or replace function analytics.credit_terms_apply(p_tenant uuid, p_customer uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  r record; v_wrote jsonb := '{}'::jsonb; v_old_limit numeric; v_old_terms int;
  v_has_terms boolean; v_has_limit boolean;
begin
  perform analytics.ceo_role(p_tenant);
  if not accounting.ar_manager(p_tenant) then
    raise exception 'Only an owner, admin or accountant can change credit terms' using errcode = '42501';
  end if;
  select * into r from analytics.ct_compute(p_tenant, current_date) v where v.customer_id = p_customer;
  if not found or r.rule is null then raise exception 'Not enough payment history for a suggestion'; end if;
  if not (r.change_terms or r.change_limit) then return jsonb_build_object('applied', false, 'reason', 'no change needed'); end if;

  select exists (select 1 from information_schema.columns where table_schema = 'accounting' and table_name = 'customer_credit_terms' and column_name = 'terms_days') into v_has_terms;
  select exists (select 1 from information_schema.columns where table_schema = 'accounting' and table_name = 'customers' and column_name = 'credit_limit') into v_has_limit;

  if r.change_terms and v_has_terms then
    select terms_days into v_old_terms from accounting.customer_credit_terms where customer_id = p_customer and tenant_id = p_tenant;
    insert into accounting.customer_credit_terms as t (customer_id, tenant_id, terms_days, updated_by, updated_at)
    values (p_customer, p_tenant, r.sugg_terms, auth.uid(), now())
    on conflict (customer_id) do update set terms_days = excluded.terms_days, updated_by = excluded.updated_by, updated_at = now();
    v_wrote := v_wrote || jsonb_build_object('terms_days', jsonb_build_object('from', coalesce(v_old_terms, r.cur_terms), 'to', r.sugg_terms));
  end if;
  if r.change_limit and v_has_limit then
    select credit_limit into v_old_limit from accounting.customers where id = p_customer and tenant_id = p_tenant;
    update accounting.customers set credit_limit = r.sugg_limit where id = p_customer and tenant_id = p_tenant;
    v_wrote := v_wrote || jsonb_build_object('credit_limit', jsonb_build_object('from', v_old_limit, 'to', r.sugg_limit));
  end if;
  if v_wrote = '{}'::jsonb then return jsonb_build_object('applied', false, 'reason', 'columns not available'); end if;

  insert into accounting.followup_notes (tenant_id, customer_id, level_name, note, action, created_by, created_by_email)
  values (p_tenant, p_customer, 'Credit terms advisor',
          left('Applied suggestion (' || r.rule || '): ' || v_wrote::text, 2000), 'note', auth.uid(),
          (select email from auth.users where id = auth.uid()));
  return jsonb_build_object('applied', true, 'rule', r.rule, 'wrote', v_wrote);
end $$;

-- Daily: warn owners once a month per customer when a customer is over their credit limit, or pays very late and still
-- owes money. (The chase list only shows these when someone opens it.)
create or replace function analytics.credit_terms_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; c record; n int := 0; k int; failed int := 0;
begin
  for t in select distinct o.tenant_id from accounting.invoices o where o.status in ('sent', 'partial') and o.amount > 0 loop
    begin
      for c in
        select v.customer_id, v.name, v.exposure, v.cur_limit, v.oldest_overdue, v.avg_late, v.sugg_terms, v.sugg_limit,
               case when v.cur_limit > 0 and v.exposure > v.cur_limit then 'over' else 'late' end kind
          from analytics.ct_compute(t.tenant_id, current_date) v
         where (v.cur_limit > 0 and v.exposure > v.cur_limit) or (v.rule = 'very_late' and v.exposure > 0)
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               case c.kind when 'over' then 'Over credit limit: ' else 'Pays very late: ' end || left(c.name, 150),
               left(case c.kind
                      when 'over' then c.name || ' owes ' || round(c.exposure) || ', over the credit limit of ' || round(c.cur_limit) || '. Review their terms before selling more on credit.'
                      else c.name || ' pays about ' || round(c.avg_late) || ' days late on average and owes ' || round(c.exposure)
                           || '. The advisor suggests ' || c.sugg_terms || '-day terms and a limit of ' || round(c.sugg_limit) || '.'
                    end, 2000),
               '/dashboard/accounting/collections',
               'credterms:' || c.customer_id || ':' || c.kind || ':' || to_char(current_date, 'YYYY-MM'), 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end loop;
    exception when others then
      failed := failed + 1;
      raise warning 'credit_terms_tick: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'credit_terms_tick: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.ct_step_up(numeric), analytics.ct_round_up(numeric),
  analytics.ct_compute(uuid, date), analytics.credit_terms_tick() from public, anon, authenticated;
revoke all on function analytics.credit_terms_advisor(uuid, int), analytics.credit_terms_apply(uuid, uuid) from public, anon;
grant execute on function analytics.credit_terms_advisor(uuid, int), analytics.credit_terms_apply(uuid, uuid) to authenticated;

select cron.schedule('credit-terms-daily', '45 6 * * *', 'select analytics.credit_terms_tick()')
 where not exists (select 1 from cron.job where jobname = 'credit-terms-daily');
