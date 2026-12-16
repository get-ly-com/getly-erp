-- 8020 Customer credit score (competitor gap: "customer credit scoring AI", "collections management scoring").
--
-- A 0-100 score per trading customer, built only from the company's own records, with every point explained (Why?).
-- Rules only, no AI, read only: nothing is written and no customer record is changed.
--
--   start 100, then take points off:
--     paying late      average days paid after the due date on invoices paid in the last 12 months:
--                      1-7 days -5, 8-30 -15, 31-60 -25, over 60 -35
--     overdue now      share of what they owe that is past due: x 25 (all overdue = -25)
--     oldest overdue   an invoice 90+ days overdue -15, 60-89 days -8
--     limit used       owed above 100% of credit limit -10, 80-100% -5 (only when a limit is set)
--     disputes         an open dispute -5 each, at most -10
--     new customer     first invoice under 90 days ago -5 (little history to go on)
--   band  80+ good, 60-79 watch, 40-59 risky, under 40 high risk.
--   chase score  for the collections list: owed overdue x (100 - score) / 100, so big balances with poor scores rise first.
--
-- Reused: accounting.coll_open_items (credit control) for what is owed now, accounting.payments for when invoices
-- were paid, accounting.invoice_disputes for open disputes, analytics.ceo_role for access (owners, admins, accountants).

create or replace function analytics.cs8020_compute(p_tenant uuid, p_today date default current_date)
returns table (customer_id uuid, name text, score int, band text, owed numeric, overdue numeric, avg_late numeric,
               oldest_days int, limit_used_pct numeric, disputes int, chase_score numeric, why jsonb)
language plpgsql stable security definer set search_path to '' as $$
begin
  return query
  with oi as (
    select o.customer_id, sum(o.base_balance) owed,
           coalesce(sum(o.base_balance) filter (where o.days > 0 and not o.disputed), 0) od,
           coalesce(max(o.days) filter (where o.days > 0 and not o.disputed), 0) oldest,
           count(*) filter (where o.disputed)::int disp
      from accounting.coll_open_items(p_tenant) o group by o.customer_id),
  paid as (
    select i.customer_id, avg(greatest(pd.d - coalesce(i.due_date, i.invoice_date), 0)) late, count(*) n
      from accounting.invoices i
      join lateral (select max(p.payment_date) d from accounting.payments p
                     where p.invoice_id = i.id and p.voided_at is null) pd on pd.d is not null
     where i.tenant_id = p_tenant and i.status = 'paid' and i.customer_id is not null
       and pd.d > p_today - 365 and pd.d <= p_today
     group by i.customer_id),
  first_inv as (
    select i.customer_id, min(coalesce(i.invoice_date, i.created_at::date)) f
      from accounting.invoices i where i.tenant_id = p_tenant and i.customer_id is not null
       and i.status in ('sent', 'partial', 'paid') group by i.customer_id),
  c as (
    select k.id, k.name, k.credit_limit lim, coalesce(oi.owed, 0) owed, coalesce(oi.od, 0) od, coalesce(oi.oldest, 0) oldest,
           coalesce(oi.disp, 0) disp, paid.late, fi.f
      from accounting.customers k
      left join oi on oi.customer_id = k.id
      left join paid on paid.customer_id = k.id
      left join first_inv fi on fi.customer_id = k.id
     where k.tenant_id = p_tenant and (oi.customer_id is not null or paid.customer_id is not null)),
  p as (
    select c.*,
      case when c.late is null or c.late < 1 then 0 when c.late <= 7 then 5 when c.late <= 30 then 15
           when c.late <= 60 then 25 else 35 end p_late,
      case when c.owed > 0 then round(25 * c.od / c.owed) else 0 end::int p_od,
      case when c.oldest >= 90 then 15 when c.oldest >= 60 then 8 else 0 end p_old,
      case when coalesce(c.lim, 0) <= 0 then 0 when c.owed > c.lim then 10 when c.owed >= 0.8 * c.lim then 5 else 0 end p_lim,
      least(5 * c.disp, 10) p_disp,
      case when c.f is not null and c.f > p_today - 90 then 5 else 0 end p_new
    from c),
  s as (select p.*, greatest(0, 100 - p_late - p_od - p_old - p_lim - p_disp - p_new)::int sc from p)
  select s.id, s.name, s.sc,
         case when s.sc >= 80 then 'good' when s.sc >= 60 then 'watch' when s.sc >= 40 then 'risky' else 'high risk' end,
         round(s.owed, 2), round(s.od, 2), round(s.late, 1), s.oldest,
         case when coalesce(s.lim, 0) > 0 then round(100 * s.owed / s.lim, 0) end, s.disp,
         round(s.od * (100 - s.sc) / 100.0, 2),
         (select coalesce(jsonb_agg(x) filter (where (x->>'points')::int > 0), '[]'::jsonb) from (values
           (jsonb_build_object('points', s.p_late, 'reason', 'Pays on average ' || coalesce(round(s.late), 0) || ' days after the due date')),
           (jsonb_build_object('points', s.p_od, 'reason', round(100 * s.od / nullif(s.owed, 0)) || '% of what they owe is overdue')),
           (jsonb_build_object('points', s.p_old, 'reason', 'Oldest unpaid invoice is ' || s.oldest || ' days overdue')),
           (jsonb_build_object('points', s.p_lim, 'reason', 'Owes ' || round(100 * s.owed / nullif(s.lim, 0)) || '% of their credit limit')),
           (jsonb_build_object('points', s.p_disp, 'reason', s.disp || ' invoice(s) in open dispute')),
           (jsonb_build_object('points', s.p_new, 'reason', 'New customer, little payment history yet'))) v(x))
    from s;
end $$;

-- What the screen reads. Owners, admins and accountants only.
create or replace function analytics.cs8020_scores(p_tenant uuid, p_limit int default 300)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  p_limit := least(greatest(coalesce(p_limit, 300), 1), 1000);
  with d as (select v.*, row_number() over (order by v.chase_score desc, v.owed desc, v.customer_id) rn
               from analytics.cs8020_compute(p_tenant, current_date) v)
  select jsonb_build_object(
    'base', accounting.base_currency(p_tenant), 'as_of', current_date,
    'totals', jsonb_build_object('customers', count(*),
       'good', count(*) filter (where band = 'good'), 'watch', count(*) filter (where band = 'watch'),
       'risky', count(*) filter (where band = 'risky'), 'high_risk', count(*) filter (where band = 'high risk'),
       'owed', coalesce(sum(owed), 0), 'overdue', coalesce(sum(overdue), 0),
       'owed_at_risk', coalesce(sum(owed) filter (where score < 60), 0)),
    'customers', coalesce(jsonb_agg(jsonb_build_object(
       'id', customer_id, 'name', name, 'score', score, 'band', band, 'owed', owed, 'overdue', overdue,
       'avg_late_days', avg_late, 'oldest_days', oldest_days, 'limit_used_pct', limit_used_pct,
       'disputes', disputes, 'chase_score', chase_score, 'why', why) order by rn) filter (where rn <= p_limit), '[]'::jsonb))
  into v_out from d;
  return v_out;
end $$;

revoke all on function analytics.cs8020_compute(uuid, date) from public, anon, authenticated;
revoke all on function analytics.cs8020_scores(uuid, int) from public, anon;
grant execute on function analytics.cs8020_scores(uuid, int) to authenticated;
