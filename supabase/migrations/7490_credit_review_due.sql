-- 7490 Credit review due.
--
-- Which customers have a credit limit that nobody has looked at in 12 months? A limit set two years ago was sized for
-- a customer who may now buy three times as much, or pay twice as slowly. This lists every trading customer with a
-- credit limit whose last review is 365+ days old, so the owner can look again before it bites.
--
--   last review   the newest of: the limit being set or changed (accounting.audit_log, written by the audit_row trigger
--                 on accounting.customers: an insert with a limit, or an update whose changes include credit_limit),
--                 a note from the 6310 credit limit advisor or the 5730 credit terms advisor (they apply a reviewed
--                 limit), or a "Credit limit review" note left from this card when the limit was checked and kept.
--                 No record at all: the customer's created date stands in (source "created"), the limit is at least
--                 that old.
--   due           a limit above zero, last review 365+ days ago, and the customer trades (an invoice in the last 12
--                 months) or owes money now. Dormant customers are left out.
--   priority      high when they owe 80%+ of the limit now, an invoice is 60+ days overdue, or the 6800 payment habit
--                 shift flags them as paying much slower than usual (when 6800 is applied); otherwise normal.
--
-- Reused, not rebuilt: accounting.audit_log + accounting.customers.credit_limit for when the limit changed;
-- accounting.followup_notes (041) for advisor and review notes; accounting.coll_open_items (credit control) for what
-- is owed; analytics.cl_compute (6310) for a suggested limit and analytics.ps6800_compute (6800) for the slow-payer
-- flag, each only when that migration is applied; analytics.ceo_role / accounting.ar_manager for access;
-- crm.notifications for the daily nudge. Report only: no customer record is ever changed. The one write is the
-- "reviewed, kept" note in follow-up history. No new tables, rules only, no AI.

-- Optional figures from 6310 and 6800, as {"sugg": {customer: limit}, "shift": {customer: strength}}.
create or replace function analytics.cr7490_extras(p_tenant uuid, p_today date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_sugg jsonb; v_shift jsonb;
begin
  if to_regprocedure('analytics.cl_compute(uuid,date)') is not null then
    execute 'select jsonb_object_agg(v.customer_id, v.sugg_limit) from analytics.cl_compute($1, $2) v where v.sugg_limit is not null'
      into v_sugg using p_tenant, p_today;
  end if;
  if to_regprocedure('analytics.ps6800_compute(uuid,date)') is not null then
    execute 'select jsonb_object_agg(v.customer_id, v.strength) from analytics.ps6800_compute($1, $2) v where v.shifted'
      into v_shift using p_tenant, p_today;
  end if;
  return jsonb_build_object('sugg', coalesce(v_sugg, '{}'::jsonb), 'shift', coalesce(v_shift, '{}'::jsonb));
end $$;

-- One row per trading customer with a credit limit. No role check (the callers do it).
create or replace function analytics.cr7490_compute(p_tenant uuid, p_today date default current_date)
returns table (customer_id uuid, name text, cur_limit numeric, last_review date, source text, days_since int, due boolean,
               owed numeric, used_pct numeric, oldest_overdue int, sales_12m numeric, last_invoice date,
               sugg_limit numeric, pay_shift text, priority text)
language plpgsql stable security definer set search_path to '' as $$
declare v_x jsonb := analytics.cr7490_extras(p_tenant, p_today);
begin
  return query
  with c as (
    select k.id, k.name, k.credit_limit lim, k.created_at::date created_d
      from accounting.customers k where k.tenant_id = p_tenant and k.credit_limit > 0),
  ch as (
    select a.row_id, max(a.created_at)::date d
      from accounting.audit_log a
     where a.tenant_id = p_tenant and a.schema_name = 'accounting' and a.table_name = 'customers'
       and a.created_at::date <= p_today
       and ((a.action = 'update' and a.changes ? 'credit_limit')
            or (a.action = 'insert' and coalesce(nullif(a.changes->>'credit_limit', '')::numeric, 0) > 0))
     group by a.row_id),
  nt as (
    select n.customer_id, max(n.created_at)::date d
      from accounting.followup_notes n
     where n.tenant_id = p_tenant and n.level_name in ('Credit limit advisor', 'Credit terms advisor', 'Credit limit review')
       and n.created_at::date <= p_today
     group by n.customer_id),
  oi as (
    select o.customer_id, sum(o.base_balance) owed, greatest(max(o.days) filter (where not o.disputed), 0) oldest
      from accounting.coll_open_items(p_tenant) o group by o.customer_id),
  s as (
    select i.customer_id,
           sum(coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1))) tot,
           max(coalesce(i.invoice_date, i.created_at::date)) last_d
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.customer_id is not null and i.amount > 0
       and coalesce(i.invoice_date, i.created_at::date) > p_today - 365 and coalesce(i.invoice_date, i.created_at::date) <= p_today
     group by i.customer_id),
  r as (
    select c.*, greatest(ch.d, nt.d) rev,
           case when ch.d is null and nt.d is null then 'created'
                when nt.d is null or ch.d >= nt.d then 'limit changed' else 'reviewed' end src,
           coalesce(oi.owed, 0) owed, coalesce(oi.oldest, 0) oldest, coalesce(s.tot, 0) tot, s.last_d
      from c
      left join ch on ch.row_id = c.id::text
      left join nt on nt.customer_id = c.id
      left join oi on oi.customer_id = c.id
      left join s on s.customer_id = c.id
     where s.customer_id is not null or coalesce(oi.owed, 0) > 0),
  f as (select r.*, coalesce(r.rev, r.created_d) lr from r)
  select f.id, f.name, f.lim, f.lr, f.src, (p_today - f.lr)::int, (p_today - f.lr) >= 365,
         round(f.owed, 2), round(100 * f.owed / f.lim, 0), f.oldest, round(f.tot, 2), f.last_d,
         (v_x->'sugg'->>f.id::text)::numeric, v_x->'shift'->>f.id::text,
         case when f.owed >= 0.8 * f.lim or f.oldest > 60 or (v_x->'shift') ? f.id::text then 'high' else 'normal' end
    from f;
end $$;

-- What the card reads. Owners, admins and accountants only (same gate as the CEO view and the other analytics cards).
create or replace function analytics.cr7490_credit_review(p_tenant uuid, p_limit int default 200)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  p_limit := least(greatest(coalesce(p_limit, 200), 1), 1000);
  with d as (
    select v.*, row_number() over (order by (v.priority = 'high') desc, v.owed desc, v.days_since desc, v.customer_id) rn
      from analytics.cr7490_compute(p_tenant, current_date) v)
  select jsonb_build_object(
    'base', accounting.base_currency(p_tenant), 'as_of', current_date,
    'totals', jsonb_build_object('with_limit', count(*), 'due', count(*) filter (where due),
        'high', count(*) filter (where due and priority = 'high'),
        'never_recorded', count(*) filter (where due and source = 'created'),
        'owed_due', coalesce(sum(owed) filter (where due), 0),
        'limits_due', coalesce(sum(cur_limit) filter (where due), 0)),
    'customers', coalesce(jsonb_agg(jsonb_build_object(
        'id', customer_id, 'name', name, 'current_limit', cur_limit, 'last_review', last_review, 'source', source,
        'days_since', days_since, 'owed', owed, 'used_pct', used_pct, 'oldest_overdue_days', oldest_overdue,
        'sales_12m', sales_12m, 'last_invoice', last_invoice, 'suggested_limit', sugg_limit, 'pay_shift', pay_shift,
        'priority', priority) order by rn) filter (where due and rn <= p_limit), '[]'::jsonb))
  into v_out from d;
  return v_out;
end $$;

-- "Reviewed, keep it": leaves a note in the customer's follow-up history so the limit counts as reviewed today.
-- The customer record itself is not touched; to change the limit use the customer screen or the 6310 advisor.
create or replace function analytics.cr7490_mark_reviewed(p_tenant uuid, p_customer uuid, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_lim numeric;
begin
  perform analytics.ceo_role(p_tenant);
  if not accounting.ar_manager(p_tenant) then
    raise exception 'Only an owner, admin or accountant can review a credit limit' using errcode = '42501';
  end if;
  select credit_limit into v_lim from accounting.customers where id = p_customer and tenant_id = p_tenant;
  if not found then raise exception 'Customer not found'; end if;
  if coalesce(v_lim, 0) <= 0 then raise exception 'This customer has no credit limit to review'; end if;
  insert into accounting.followup_notes (tenant_id, customer_id, level_name, note, action, created_by, created_by_email)
  values (p_tenant, p_customer, 'Credit limit review',
          left('Credit limit reviewed and kept at ' || round(v_lim) || '.'
               || coalesce(' ' || nullif(btrim(p_note), ''), ''), 2000),
          'note', auth.uid(), (select email from auth.users where id = auth.uid()));
  return jsonb_build_object('reviewed', true, 'limit', v_lim, 'on', current_date);
end $$;

-- Daily: tell owners about overdue reviews, high priority and biggest balance first, up to five per company. Each
-- customer is announced once per review cycle (the key holds the last review date), so a nudge repeats only after
-- a review that is itself 12 months old again.
create or replace function analytics.cr7490_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; c record; n int := 0; k int; failed int := 0; v_base text;
begin
  for t in select distinct k.tenant_id from accounting.customers k where k.credit_limit > 0 loop
    begin
      v_base := accounting.base_currency(t.tenant_id);
      for c in
        select v.* from analytics.cr7490_compute(t.tenant_id, current_date) v
         where v.due order by (v.priority = 'high') desc, v.owed desc, v.days_since desc limit 5
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'Credit limit review due: ' || left(c.name, 150),
               left(c.name || '''s credit limit of ' || round(c.cur_limit) || ' ' || v_base || ' was last '
                    || case c.source when 'created' then 'set when the customer was added' when 'reviewed' then 'reviewed'
                       else 'changed' end || ' ' || c.days_since || ' days ago. They owe ' || round(c.owed) || ' ' || v_base
                    || ' now (' || c.used_pct || '% of the limit).'
                    || case when c.pay_shift is not null then ' They are paying much slower than usual.' else '' end
                    || case when c.sugg_limit is not null then ' The suggested limit from their habit is ' || round(c.sugg_limit) || '.'
                       else '' end, 2000),
               '/dashboard/accounting/collections#credit-review',
               'credreview:' || c.customer_id || ':' || c.last_review, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end loop;
    exception when others then
      failed := failed + 1;
      raise warning 'cr7490_tick: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'cr7490_tick: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.cr7490_extras(uuid, date), analytics.cr7490_compute(uuid, date), analytics.cr7490_tick()
  from public, anon, authenticated;
revoke all on function analytics.cr7490_credit_review(uuid, int), analytics.cr7490_mark_reviewed(uuid, uuid, text) from public, anon;
grant execute on function analytics.cr7490_credit_review(uuid, int), analytics.cr7490_mark_reviewed(uuid, uuid, text) to authenticated;

select cron.schedule('credit-review-daily', '57 15 * * *', 'select analytics.cr7490_tick()')
 where not exists (select 1 from cron.job where jobname = 'credit-review-daily');
