-- 7260 Unused credit notes.
--
-- Credit notes the business gave customers that were never used: not set against any invoice and not paid back. Each one is
-- money the business owes. Left alone it turns into a complaint, a forgotten liability, or a credit that quietly lapses.
--
-- Where the numbers come from (no new tables, read only, never changes a customer or invoice):
--   on account   accounting.ar_receipts kind 'credit' (credit notes on account, receive payment 871) that are not voided.
--                What is left of each = amount - allocations tied to it (ar_allocations.receipt_id). Credit spent later through
--                ar_apply_credit (no receipt link) and refunds of credit (kind 'refund') are taken off the OLDEST credit first,
--                cash receipts and credit notes together, the same rule as accounting.ar_credit_balance and the 6620 unapplied
--                cash build (analytics.uac_items, build/unapplied-cash). 6620 lists only the cash; it shows credit notes as a
--                single total. This build lists the credit notes one by one, by age and customer.
--   store credit commerce.gift_cards kind 'store_credit' with a balance left (shop refunds given as store credit), aged from
--                the last time the balance moved (commerce.gift_card_ledger).
--   left out     credit notes raised against one invoice (accounting.credit_notes) always reduce that invoice at once
--                (accounting.issue_credit) or are refunds (refund_account_id), so they are never "unused".
-- A credit is "could be used now" when the same customer has open invoices in the company currency.
-- Rule (no AI): a credit unused for more than 60 days is stale. Age buckets 0-30, 31-60, 61-90, 91-180, 181+ days.
-- Owners, admins and accountants (analytics.ceo_role). Daily job at 14:48 UTC tells owners once a week while any credit is stale.
-- Function prefix ucn7260_ is unique to this block.

-- One row per credit on account (kind 'credit') that still has something left. Cash receipts share the oldest-first pool.
create or replace function analytics.ucn7260_items(p_tenant uuid)
returns table (customer_id uuid, receipt_id uuid, number text, entry_date date, amount numeric, left_amount numeric, reason text)
language sql stable security definer set search_path to '' as $$
  with direct as (
    select a.receipt_id rid, coalesce(sum(p.amount), 0) used
      from accounting.ar_allocations a
      join accounting.payments p on p.id = a.payment_id and p.voided_at is null
     where a.tenant_id = p_tenant and a.receipt_id is not null
     group by a.receipt_id
  ), pool as (
    select c.customer_id,
           coalesce((select sum(r.amount) from accounting.ar_receipts r
                      where r.tenant_id = p_tenant and r.customer_id = c.customer_id and r.kind = 'refund' and r.voided_at is null), 0)
         + coalesce((select sum(p.amount) from accounting.ar_allocations a
                       join accounting.payments p on p.id = a.payment_id and p.voided_at is null
                      where a.tenant_id = p_tenant and a.customer_id = c.customer_id and a.receipt_id is null), 0) spent
      from (select distinct r.customer_id from accounting.ar_receipts r
             where r.tenant_id = p_tenant and r.kind = 'credit' and r.voided_at is null) c
  ), items as (
    select r.customer_id, r.id rid, r.kind, r.number, r.entry_date, r.amount, r.reason,
           greatest(r.amount - coalesce(d.used, 0), 0) rem,
           coalesce(sum(greatest(r.amount - coalesce(d.used, 0), 0)) over (
             partition by r.customer_id order by r.entry_date, r.created_at, r.id
             rows between unbounded preceding and 1 preceding), 0) before_rem
      from accounting.ar_receipts r
      join pool pl on pl.customer_id = r.customer_id
      left join direct d on d.rid = r.id
     where r.tenant_id = p_tenant and r.kind in ('receipt', 'credit') and r.voided_at is null and r.direct_payment_id is null
  )
  select i.customer_id, i.rid, i.number, i.entry_date, i.amount,
         i.rem - least(i.rem, greatest(coalesce(pl.spent, 0) - i.before_rem, 0)), i.reason
    from items i join pool pl on pl.customer_id = i.customer_id
   where i.kind = 'credit'
     and i.rem - least(i.rem, greatest(coalesce(pl.spent, 0) - i.before_rem, 0)) > 0
$$;

create or replace function analytics.ucn7260_bucket(p_days int)
returns text language sql immutable set search_path to '' as $$
  select case when p_days <= 30 then '0-30' when p_days <= 60 then '31-60' when p_days <= 90 then '61-90'
              when p_days <= 180 then '91-180' else '181+' end
$$;

-- Both sources as one list: source, customer, number, date, amount left, age
create or replace function analytics.ucn7260_all(p_tenant uuid, p_today date)
returns table (source text, customer_id uuid, ref text, since date, amount numeric, left_amount numeric, note text, age int)
language sql stable security definer set search_path to '' as $$
  select 'credit_note', i.customer_id, i.number, i.entry_date, i.amount, i.left_amount, i.reason, greatest(p_today - i.entry_date, 0)
    from analytics.ucn7260_items(p_tenant) i
  union all
  select 'store_credit', g.customer_id, g.code, m.last_move, g.initial_balance, g.current_balance, g.note,
         greatest(p_today - m.last_move, 0)
    from commerce.gift_cards g
    cross join lateral (select coalesce(max(l.created_at), g.created_at)::date last_move
                          from commerce.gift_card_ledger l where l.gift_card_id = g.id and l.tenant_id = p_tenant) m
   where g.tenant_id = p_tenant and g.kind = 'store_credit' and g.current_balance > 0 and g.customer_id is not null
     and g.status = 'active' and (g.expires_on is null or g.expires_on >= p_today)
$$;

-- The rows list kept as jsonb inside ucn7260_build, read back as a table
create or replace function analytics.ucn7260_rows(p_rows jsonb)
returns table (source text, customer_id uuid, ref text, since date, amount numeric, left_amount numeric, note text, age int, open_owed numeric)
language sql immutable set search_path to '' as $$
  select * from jsonb_to_recordset(coalesce(p_rows, '[]'::jsonb))
    as r(source text, customer_id uuid, ref text, since date, amount numeric, left_amount numeric, note text, age int, open_owed numeric)
$$;

-- The whole answer for one company. No role check: callers are unused_credit_notes (checks) and the daily job.
create or replace function analytics.ucn7260_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_stale constant int := 60;
  c_list constant int := 10;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_total numeric; v_n int; v_stale numeric; v_nstale int; v_oldest int; v_usable numeric; v_nusable int;
  v_cn numeric; v_sc numeric; v_rows jsonb; v_buckets jsonb; v_customers jsonb; v_items jsonb; v_sentence text;
begin
  -- every unused credit once, with what the same customer still owes on open invoices
  select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) into v_rows
    from (select a.*, coalesce((select sum(i.amount - i.amount_paid - i.amount_credited) from accounting.invoices i
                                 where i.tenant_id = p_tenant and i.customer_id = a.customer_id and i.status in ('sent', 'partial')
                                   and i.currency = v_cur), 0) open_owed
            from analytics.ucn7260_all(p_tenant, p_today) a) x;

  select coalesce(sum(left_amount), 0), count(*), max(age),
         coalesce(sum(left_amount) filter (where age > c_stale), 0), count(*) filter (where age > c_stale),
         coalesce(sum(least(left_amount, open_owed)) filter (where open_owed > 0), 0), count(*) filter (where open_owed > 0),
         coalesce(sum(left_amount) filter (where source = 'credit_note'), 0), coalesce(sum(left_amount) filter (where source = 'store_credit'), 0)
    into v_total, v_n, v_oldest, v_stale, v_nstale, v_usable, v_nusable, v_cn, v_sc
    from analytics.ucn7260_rows(v_rows);

  select jsonb_agg(jsonb_build_object('label', b.label, 'amount', round(coalesce(t.amt, 0), 2), 'count', coalesce(t.n, 0)) order by b.ord)
    into v_buckets
    from (values (1, '0-30'), (2, '31-60'), (3, '61-90'), (4, '91-180'), (5, '181+')) b(ord, label)
    left join (select analytics.ucn7260_bucket(age) bucket, sum(left_amount) amt, count(*) n from analytics.ucn7260_rows(v_rows) group by 1) t
      on t.bucket = b.label;

  select coalesce(jsonb_agg(x.j order by x.total desc) filter (where x.rn <= c_list), '[]'::jsonb) into v_customers
    from (select sum(r.left_amount) total, row_number() over (order by sum(r.left_amount) desc) rn,
                 jsonb_build_object('id', r.customer_id, 'name', coalesce(nullif(c.name, ''), 'Customer'),
                   'total', round(sum(r.left_amount), 2), 'credits', count(*), 'oldest_days', max(r.age),
                   'open_invoices', round(max(r.open_owed), 2)) j
            from analytics.ucn7260_rows(v_rows) r left join accounting.customers c on c.id = r.customer_id
           group by r.customer_id, c.name) x;

  select coalesce(jsonb_agg(jsonb_build_object('source', r.source, 'ref', r.ref, 'customer', coalesce(nullif(c.name, ''), 'Customer'),
           'since', r.since, 'left', round(r.left_amount, 2), 'age', r.age, 'stale', r.age > c_stale,
           'usable_now', r.open_owed > 0, 'note', left(r.note, 120)) order by r.age desc, r.left_amount desc), '[]'::jsonb)
    into v_items
    from (select * from analytics.ucn7260_rows(v_rows) order by age desc, left_amount desc limit c_list) r
    left join accounting.customers c on c.id = r.customer_id;

  v_sentence := case
    when v_n = 0 then 'Every credit note given to a customer has been used or paid back.'
    else format('%s unused credit%s worth %s. %s%s', v_n, case when v_n = 1 then '' else 's' end,
           to_char(v_total, 'FM999,999,999,990.00'),
           case when v_nstale = 0 then 'None is older than 60 days. '
                else format('%s (%s) unused for more than 60 days. ', v_nstale, to_char(v_stale, 'FM999,999,999,990.00')) end,
           case when v_nusable = 0 then 'None of these customers has an open invoice to set them against.'
                else format('%s could be set against open invoices now (up to %s).', v_nusable, to_char(v_usable, 'FM999,999,999,990.00')) end)
    end;

  return jsonb_build_object(
    'currency', v_cur, 'as_of', p_today, 'stale_days', c_stale,
    'total', round(v_total, 2), 'count', v_n, 'oldest_days', v_oldest,
    'stale', round(v_stale, 2), 'stale_count', v_nstale, 'usable_now', round(v_usable, 2), 'usable_count', v_nusable,
    'credit_notes', round(v_cn, 2), 'store_credit', round(v_sc, 2),
    'buckets', v_buckets, 'customers', v_customers, 'items', v_items, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.unused_credit_notes(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.ucn7260_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a week while any credit has sat unused for more than 60 days.
create or replace function analytics.ucn7260_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from accounting.ar_receipts r where r.tenant_id = m.tenant_id and r.kind = 'credit' and r.voided_at is null)
            or exists (select 1 from commerce.gift_cards g where g.tenant_id = m.tenant_id and g.kind = 'store_credit' and g.current_balance > 0))
  loop
    begin
      g := analytics.ucn7260_build(t.tenant_id, current_date);
      if (g->>'stale_count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               (g->>'stale_count') || ' customer credit' || case when (g->>'stale_count')::int = 1 then '' else 's' end
                 || ' unused for over 60 days', g->>'sentence',
               '/dashboard/accounting/receive-payment#unused-credit-notes', 'ucn7260:' || v_key, 'insights'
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

revoke all on function analytics.ucn7260_items(uuid), analytics.ucn7260_bucket(int), analytics.ucn7260_all(uuid, date), analytics.ucn7260_rows(jsonb),
  analytics.ucn7260_build(uuid, date), analytics.ucn7260_notify_all() from public, anon, authenticated;
revoke all on function analytics.unused_credit_notes(uuid) from public, anon;
grant execute on function analytics.unused_credit_notes(uuid) to authenticated;

select cron.schedule('unused-credit-notes-daily', '48 14 * * *', 'select analytics.ucn7260_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'unused-credit-notes-daily');
