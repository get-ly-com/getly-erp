-- 6640 Credit note ratio.
--
-- Credit notes given to customers as a share of sales over the last 90 days, by the user who issued them and by customer, with
-- the ones far above the company average flagged. A high ratio on one person or one customer is where discounts-by-the-back-door,
-- mistakes and favours show up first.
--
-- Where the numbers come from (no new tables, read only):
--   sales    accounting.invoices that are not draft or void, by invoice_date (base currency: base_amount, else amount x rate)
--   credits  accounting.credit_notes that are not voided, by credit_date (same base currency rule)
--   issuer   credit notes and invoices have no created_by column, so the person is read from the row's own insert record in
--            accounting.audit_log (user_id, user_email). A note with no recorded person (import, system) is grouped as "Not recorded".
--   customer the customer of the invoice the credit note was issued against
-- A person's ratio is the credit notes they issued over the invoices they issued. A customer's ratio is credit notes against that
-- customer's invoices over the same 90 days.
-- Flag rule (rules only, no AI): the company ratio is the average; a person (at least 3 credit notes) or customer (at least 2) is an
-- outlier when their ratio is at least double the company ratio AND at least 2 percentage points above it.
-- Owners, admins and accountants (analytics.ceo_role). Daily job (11:42 UTC) tells owners once a week when outliers exist.

-- The whole answer for one company. No role check: callers are credit_note_ratio (checks) and the daily job.
create or replace function analytics.cnr_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_days constant int := 90;
  c_min_user_notes constant int := 3;
  c_min_customer_notes constant int := 2;
  c_multiple constant numeric := 2;       -- at least this many times the company ratio
  c_gap constant numeric := 0.02;         -- and at least this far above it (2 percentage points)
  c_list constant int := 8;
  v_from date := p_today - (c_days - 1);
  v_sales numeric; v_credits numeric; v_notes int; v_ratio numeric;
  v_users jsonb; v_customers jsonb; v_flag_u int; v_flag_c int; v_sentence text; v_cur text;
begin
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');

  select coalesce(sum(coalesce(nullif(i.base_amount, 0), i.amount * i.exchange_rate)), 0) into v_sales
    from accounting.invoices i
   where i.tenant_id = p_tenant and i.status not in ('draft', 'void') and i.invoice_date between v_from and p_today;

  select coalesce(sum(coalesce(nullif(c.base_amount, 0), c.amount * i.exchange_rate)), 0), count(*)::int into v_credits, v_notes
    from accounting.credit_notes c join accounting.invoices i on i.id = c.invoice_id
   where c.tenant_id = p_tenant and c.voided_at is null and c.credit_date between v_from and p_today;

  v_ratio := case when v_sales > 0 then v_credits / v_sales end;

  -- by the person who issued them
  with sales as (
    select al.user_id, coalesce(max(al.user_email), '') email, count(*) n,
           sum(coalesce(nullif(i.base_amount, 0), i.amount * i.exchange_rate)) amt
      from accounting.invoices i
      left join accounting.audit_log al on al.tenant_id = p_tenant and al.schema_name = 'accounting' and al.table_name = 'invoices'
                                        and al.action = 'insert' and al.row_id = i.id::text
     where i.tenant_id = p_tenant and i.status not in ('draft', 'void') and i.invoice_date between v_from and p_today
     group by al.user_id),
  cr as (
    select al.user_id, coalesce(max(al.user_email), '') email, count(*) n,
           sum(coalesce(nullif(c.base_amount, 0), c.amount * i.exchange_rate)) amt
      from accounting.credit_notes c join accounting.invoices i on i.id = c.invoice_id
      left join accounting.audit_log al on al.tenant_id = p_tenant and al.schema_name = 'accounting' and al.table_name = 'credit_notes'
                                        and al.action = 'insert' and al.row_id = c.id::text
     where c.tenant_id = p_tenant and c.voided_at is null and c.credit_date between v_from and p_today
     group by al.user_id),
  j as (
    select cr.user_id, coalesce(nullif(cr.email, ''), nullif(s.email, ''), 'Not recorded') label, cr.n notes, cr.amt credits,
           coalesce(s.amt, 0) sales, coalesce(s.n, 0) invoices
      from cr left join sales s on s.user_id is not distinct from cr.user_id),
  r as (
    select j.*, case when j.sales > 0 then j.credits / j.sales end ratio,
           (j.user_id is not null and j.notes >= c_min_user_notes and j.sales > 0 and v_ratio is not null
            and j.credits / j.sales >= c_multiple * v_ratio and j.credits / j.sales - v_ratio >= c_gap) flagged
      from j)
  select coalesce(jsonb_agg(jsonb_build_object('label', label, 'notes', notes, 'credits', round(credits, 2), 'sales', round(sales, 2),
           'invoices', invoices, 'ratio_pct', round(100 * ratio, 1),
           'times_avg', case when ratio is not null and v_ratio > 0 then round(ratio / v_ratio, 1) end, 'flagged', flagged)
           order by flagged desc, credits desc) filter (where rn <= c_list), '[]'::jsonb),
         count(*) filter (where flagged)::int
    into v_users, v_flag_u
    from (select r.*, row_number() over (order by flagged desc, credits desc) rn from r) r;

  -- by customer
  with s as (
    select i.customer_id, max(i.customer_name) name, count(*) n, sum(coalesce(nullif(i.base_amount, 0), i.amount * i.exchange_rate)) amt
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status not in ('draft', 'void') and i.invoice_date between v_from and p_today
     group by i.customer_id),
  cr as (
    select i.customer_id, max(i.customer_name) name, count(*) n, sum(coalesce(nullif(c.base_amount, 0), c.amount * i.exchange_rate)) amt
      from accounting.credit_notes c join accounting.invoices i on i.id = c.invoice_id
     where c.tenant_id = p_tenant and c.voided_at is null and c.credit_date between v_from and p_today
     group by i.customer_id),
  j as (
    select cr.customer_id, coalesce(nullif(cr.name, ''), 'Customer') label, cr.n notes, cr.amt credits, coalesce(s.amt, 0) sales,
           coalesce(s.n, 0) invoices
      from cr left join s on s.customer_id = cr.customer_id),
  r as (
    select j.*, case when j.sales > 0 then j.credits / j.sales end ratio,
           (j.notes >= c_min_customer_notes and j.sales > 0 and v_ratio is not null
            and j.credits / j.sales >= c_multiple * v_ratio and j.credits / j.sales - v_ratio >= c_gap) flagged
      from j)
  select coalesce(jsonb_agg(jsonb_build_object('label', label, 'notes', notes, 'credits', round(credits, 2), 'sales', round(sales, 2),
           'invoices', invoices, 'ratio_pct', round(100 * ratio, 1),
           'times_avg', case when ratio is not null and v_ratio > 0 then round(ratio / v_ratio, 1) end, 'flagged', flagged)
           order by flagged desc, credits desc) filter (where rn <= c_list), '[]'::jsonb),
         count(*) filter (where flagged)::int
    into v_customers, v_flag_c
    from (select r.*, row_number() over (order by flagged desc, credits desc) rn from r) r;

  v_sentence := case
    when v_notes = 0 then 'No credit notes were issued in the last 90 days.'
    when v_sales <= 0 then format('%s credit note%s issued in the last 90 days but no sales to compare them with.', v_notes, case when v_notes = 1 then '' else 's' end)
    else format('Credit notes were %s%% of sales over the last 90 days (%s of %s). %s',
           to_char(round(100 * v_ratio, 1), 'FM990.0'), to_char(v_credits, 'FM999,999,999,990'), to_char(v_sales, 'FM999,999,999,990'),
           case when v_flag_u + v_flag_c = 0 then 'Nobody stands out.'
                else format('%s %s and %s %s are well above that.', v_flag_u, case when v_flag_u = 1 then 'person' else 'people' end,
                            v_flag_c, case when v_flag_c = 1 then 'customer' else 'customers' end) end)
    end;

  return jsonb_build_object(
    'currency', v_cur, 'from', v_from, 'to', p_today, 'days', c_days,
    'sales', round(v_sales, 2), 'credits', round(v_credits, 2), 'notes', v_notes,
    'ratio_pct', case when v_ratio is not null then round(100 * v_ratio, 1) end,
    'flagged_users', v_flag_u, 'flagged_customers', v_flag_c, 'flagged', v_flag_u + v_flag_c,
    'users', v_users, 'customers', v_customers, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.credit_note_ratio(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.cnr_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a week while somebody stands out.
create or replace function analytics.cnr_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.credit_notes c where c.tenant_id = m.tenant_id and c.credit_date >= current_date - 90)
  loop
    begin
      g := analytics.cnr_build(t.tenant_id, current_date);
      if (g->>'flagged')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Credit notes stand out for ' || (g->>'flagged') || ' ' ||
               case when (g->>'flagged')::int = 1 then 'person or customer' else 'people or customers' end, g->>'sentence',
               '/dashboard/accounting#credit-note-ratio', 'cnr:' || v_key, 'insights'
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

revoke all on function analytics.cnr_build(uuid, date), analytics.cnr_notify_all() from public, anon, authenticated;
revoke all on function analytics.credit_note_ratio(uuid) from public, anon;
grant execute on function analytics.credit_note_ratio(uuid) to authenticated;

select cron.schedule('credit-note-ratio-daily', '42 11 * * *', 'select analytics.cnr_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'credit-note-ratio-daily');
