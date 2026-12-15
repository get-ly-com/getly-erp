-- 7370 Split Purchase Watch.
--
-- A purchase over an approval limit needs a person to approve it. The easy way round is to cut it into pieces that each sit
-- just under the limit: three bills of 4,800 from one supplier in two days instead of one of 14,400. This finds those.
--
-- Approval limits are read from what the company already set up, never invented:
--   bill   accounting.ap_approval_rules.min_amount (AP bill approvals, migration 098; a supplier-specific rule counts only
--          for that supplier, like accounting.ap_rule_for)
--   po     procure.approval_rules.min_amount (purchase request and order approvals, migration 069)
--   engine core_automation.approval_rules amount_threshold / amount_threshold_min / amount_threshold_max of active policies
--          (approval engine 4600/4610), applied to bills and orders. Read only when that schema exists.
-- The rule, per kind (bills, purchase orders), supplier and limit L:
--   * pieces are bills or orders in the last p_days whose base-currency amount is under L but at least 20% of L
--     (smaller pieces are ordinary small buys, not a split);
--   * pieces for one supplier are chained when each is within p_gap days of the one before;
--   * a chain of 2 or more pieces whose total reaches L is flagged.
--   Bills raised against a purchase order are left out (several bills against one order are normal partial billing; the order
--   itself was already approved). Void, draft-only and cancelled documents are left out.
--   When a chain is flagged at more than one limit, only the highest limit it beats is shown.
-- Suppliers are matched by tax number, else by cleaned name, the same rule as the duplicate payment stopper (5660), so two
-- vendor records for one supplier still count as one. Overlap: 5660 finds the same bill twice; this finds different bills that
-- together dodge a limit. 6290 / 7050 measure how long approvals wait; this shows purchases that never asked.
-- Rules only, no AI. Report only: it changes no bill, order, supplier or approval. Owners, admins and accountants
-- (analytics.ceo_role). Daily job at 15:21 tells owners and admins once per flagged chain.

create or replace function analytics.sp7370_party(p_tax text, p_name text)
returns text language sql immutable set search_path to '' as $$
  select coalesce(nullif(regexp_replace(lower(coalesce(p_tax, '')), '[^a-z0-9]', '', 'g'), ''),
                  regexp_replace(lower(coalesce(p_name, '')), '[^a-z0-9]', '', 'g'))
$$;

-- Every approval limit of the company: kind ('bill' | 'po'), limit, supplier (null = all), where it comes from.
create or replace function analytics.sp7370_limits(p_tenant uuid)
returns table (kind text, limit_amount numeric, vendor_id uuid, source text)
language plpgsql stable security definer set search_path to '' as $$
begin
  return query
    select 'bill'::text, r.min_amount, r.vendor_id, 'bill_approval_rule'::text
      from accounting.ap_approval_rules r
     where r.tenant_id = p_tenant and r.is_active and r.min_amount > 0
    union
    select 'po', r.min_amount, null::uuid, 'purchase_approval_rule'
      from procure.approval_rules r
     where r.tenant_id = p_tenant and r.min_amount > 0;

  if to_regclass('core_automation.approval_rules') is not null and to_regclass('core_automation.approval_policies') is not null then
    return query execute $q$
      select k.kind, v.amt, null::uuid, 'approval_engine'::text
        from core_automation.approval_rules r
        join core_automation.approval_policies p on p.id = r.policy_id and p.is_active
        cross join lateral (values (r.condition->>'amount_threshold'), (r.condition->>'amount_threshold_min'),
                                   (r.condition->>'amount_threshold_max')) t(x)
        cross join lateral (select case when t.x ~ '^[0-9]+(\.[0-9]+)?$' then t.x::numeric end amt) v
        cross join (values ('bill'), ('po')) k(kind)
       where r.tenant_id = $1 and r.is_active and v.amt > 0
       group by k.kind, v.amt $q$ using p_tenant;
  end if;
end $$;

-- Purchase documents that could be pieces: bills not raised from an order, and purchase orders.
create or replace function analytics.sp7370_docs(p_tenant uuid, p_from date)
returns table (kind text, id uuid, ref text, doc_date date, base_amount numeric, vendor_id uuid, vendor text, party text,
               raised_by uuid, created_at timestamp)
language sql stable security definer set search_path to '' as $$
  select 'bill'::text, b.id, coalesce(nullif(b.bill_number, ''), b.vendor_ref), b.bill_date,
         round(coalesce(b.base_amount, b.amount * coalesce(nullif(b.exchange_rate, 0), 1)), 2),
         b.vendor_id, v.name, analytics.sp7370_party(v.tax_number, v.name), ap.created_by, b.created_at
    from accounting.bills b
    join accounting.vendors v on v.id = b.vendor_id
    left join accounting.ap_bill_approvals ap on ap.bill_id = b.id
   where b.tenant_id = p_tenant and b.bill_date >= p_from and b.status not in ('void', 'draft') and b.po_id is null
  union all
  select 'po', o.id, o.po_number, o.order_date,
         round(o.amount * coalesce(nullif(o.exchange_rate, 0), 1), 2),
         o.vendor_id, v.name, analytics.sp7370_party(v.tax_number, v.name), o.requested_by, o.created_at
    from accounting.purchase_orders o
    join accounting.vendors v on v.id = o.vendor_id
   where o.tenant_id = p_tenant and o.order_date >= p_from and o.status not in ('cancelled', 'void', 'draft', 'rejected')
$$;

-- Flagged chains: one row per chain, at the highest limit it beats.
create or replace function analytics.sp7370_chains(p_tenant uuid, p_days int, p_gap int)
returns table (kind text, party text, vendor text, limit_amount numeric, source text, pieces int, total numeric,
               largest numeric, first_date date, last_date date, same_person boolean, doc_ids uuid[], docs jsonb)
language sql stable security definer set search_path to '' as $$
  with d as (
    select * from analytics.sp7370_docs(p_tenant, current_date - p_days) where party <> ''
  ), l as (
    select kind, limit_amount, vendor_id, min(source) source from analytics.sp7370_limits(p_tenant) group by 1, 2, 3
  ), c as (  -- each document under each limit that applies to it
    select d.*, l.limit_amount lim, l.source
      from d join l on l.kind = d.kind and (l.vendor_id is null or l.vendor_id = d.vendor_id)
     where d.base_amount < l.limit_amount and d.base_amount >= 0.2 * l.limit_amount
  ), g as (
    select c.*, case when doc_date - lag(doc_date) over w <= p_gap then 0 else 1 end brk
      from c window w as (partition by kind, party, lim order by doc_date, created_at, id)
  ), i as (
    select g.*, sum(brk) over (partition by kind, party, lim order by doc_date, created_at, id) isl from g
  ), ch as (
    select kind, party, lim, isl, min(vendor) vendor, min(source) source, count(*)::int pieces, sum(base_amount) total,
           max(base_amount) largest, min(doc_date) first_date, max(doc_date) last_date,
           count(distinct raised_by) = 1 and count(raised_by) = count(*) same_person,
           array_agg(id order by id) doc_ids,
           jsonb_agg(jsonb_build_object('id', id, 'ref', ref, 'date', doc_date, 'amount', base_amount) order by doc_date, created_at) docs
      from i group by kind, party, lim, isl
     having count(*) >= 2 and sum(base_amount) >= lim
  )
  select a.kind, a.party, a.vendor, a.lim, a.source, a.pieces, a.total, a.largest, a.first_date, a.last_date, a.same_person,
         a.doc_ids, a.docs
    from ch a
   where not exists (select 1 from ch b where b.kind = a.kind and b.party = a.party and b.lim > a.lim
                                           and b.doc_ids && a.doc_ids)
$$;

create or replace function analytics.sp7370_build(p_tenant uuid, p_days int, p_gap int)
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'days', p_days, 'gap_days', p_gap,
    'limits', (select coalesce(jsonb_agg(jsonb_build_object('kind', kind, 'limit', limit_amount, 'source', source)
                                         order by kind, limit_amount), '[]'::jsonb)
                 from (select distinct kind, limit_amount, source from analytics.sp7370_limits(p_tenant) where vendor_id is null) x),
    'has_limits', exists (select 1 from analytics.sp7370_limits(p_tenant)),
    'chains', (select coalesce(jsonb_agg(jsonb_build_object(
                  'kind', kind, 'vendor', vendor, 'limit', limit_amount, 'source', source, 'pieces', pieces, 'total', total,
                  'over_by', total - limit_amount, 'largest', largest, 'first_date', first_date, 'last_date', last_date,
                  'same_person', same_person, 'docs', docs,
                  'key', kind || ':' || limit_amount::text || ':' || (doc_ids[1])::text)
                  order by total desc), '[]'::jsonb)
                 from (select * from analytics.sp7370_chains(p_tenant, p_days, p_gap) order by total desc limit 100) q))
$$;

-- What the card calls
create or replace function analytics.split_purchase_watch(p_tenant uuid, p_days int default 90, p_gap int default 5)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.sp7370_build(p_tenant, least(greatest(coalesce(p_days, 90), 7), 365), least(greatest(coalesce(p_gap, 5), 0), 30));
end $$;

-- Daily: tell owners and admins once per flagged chain.
create or replace function analytics.sp7370_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; c record; n int := 0;
begin
  for t in
    select distinct x.tenant_id from (
      select tenant_id from accounting.ap_approval_rules where is_active
      union select tenant_id from procure.approval_rules) x
  loop
    begin
      for c in select * from analytics.sp7370_chains(t.tenant_id, 14, 5) loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               format('%s %s to %s may be split under a limit', c.pieces, case when c.kind = 'bill' then 'bills' else 'orders' end, c.vendor),
               format('%s pieces between %s and %s total %s, over the approval limit of %s, but each is under it.',
                      c.pieces, to_char(c.first_date, 'FMDD Mon'), to_char(c.last_date, 'FMDD Mon'),
                      to_char(c.total, 'FM999,999,999,990.00'), to_char(c.limit_amount, 'FM999,999,999,990.00')),
               '/dashboard/accounting/bill-approvals#split-purchases',
               'split-purchase:' || c.kind || ':' || c.limit_amount::text || ':' || (c.doc_ids[1])::text, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role in ('owner', 'admin')
        on conflict do nothing;
        n := n + 1;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.sp7370_party(text, text), analytics.sp7370_limits(uuid), analytics.sp7370_docs(uuid, date),
  analytics.sp7370_chains(uuid, int, int), analytics.sp7370_build(uuid, int, int), analytics.sp7370_notify_all()
  from public, anon, authenticated;
revoke all on function analytics.split_purchase_watch(uuid, int, int) from public, anon;
grant execute on function analytics.split_purchase_watch(uuid, int, int) to authenticated;

select cron.schedule('split-purchase-watch-daily', '21 15 * * *', 'select analytics.sp7370_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'split-purchase-watch-daily');
