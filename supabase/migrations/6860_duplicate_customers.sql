-- 6860 Duplicate customers.
--
-- The same customer entered twice splits their sales history, their statement and their credit: each record looks
-- small and under its limit while together they owe more than you would ever allow. This lists likely duplicate
-- customer records, side by side, with what each one holds. It is a REPORT ONLY: nothing is merged, renamed or changed.
-- A person can mark a pair as "not the same customer" so it stops showing.
--
-- How a pair is found (rules only, no AI), inside one company at a time:
--   same tax number   letters and digits only, upper case, at least 5 characters                       (strong)
--   same email        lower case, trimmed, must look like an address                                   (strong)
--   same phone        digits only, at least 7; the last 9 digits are compared so +971 50 / 050 match   (strong)
--   same name         lower case, punctuation removed, legal words dropped (LLC, Ltd, Inc, FZE, Trading...)
--   similar name      same first 3 letters of that cleaned name and pg_trgm similarity of 0.8 or more
-- A value shared by more than 10 customers (a placeholder such as 0000000 or info@) is ignored.
--
-- What it reuses and how it differs:
--   * analytics.data_quality (1653) already marks a single customer row as "Same name / email / tax number as another
--     customer" inside its score. It does not pair records, does not match phones or near names, and does not show
--     the split history or credit. This screen is the follow-up to those flags.
--   * crm.duplicates (CRM > Duplicates) covers CRM contacts and leads, not accounting customers. crm.digits is reused.
--   * analytics.contact_gaps (6120) is about how long since a customer was contacted; no overlap.
--   * analytics.ceo_role is reused for the access check (owner, admin, accountant).

create table if not exists analytics.dc6860_not_same (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  customer_a uuid not null,
  customer_b uuid not null,
  marked_by uuid not null,
  marked_at timestamptz not null default now(),
  primary key (tenant_id, customer_a, customer_b),
  check (customer_a < customer_b)
);
alter table analytics.dc6860_not_same enable row level security;
revoke all on analytics.dc6860_not_same from public, anon, authenticated;

-- Cleaned company name used for matching.
create or replace function analytics.dc6860_norm_name(p text)
returns text language sql immutable set search_path to '' as $$
  select btrim(regexp_replace(
           regexp_replace(
             ' ' || regexp_replace(replace(lower(coalesce(p, '')), '&', ' and '), '[^a-z0-9]+', ' ', 'g') || ' ',
             ' (the|llc|l l c|ltd|limited|inc|incorporated|co|company|corp|corporation|plc|pvt|private|gmbh|sa|srl|bv|fze|fzco|fz|est|establishment|trading|tr|llp|pte|pty)(?= )', ' ', 'g'),
           '\s+', ' ', 'g'))
$$;

-- Candidate pairs for one company. No login check: called by the checked view and the daily job.
create or replace function analytics.dc6860_pairs(p_tenant uuid)
returns table (customer_a uuid, customer_b uuid, reasons text[], strong boolean, name_score numeric)
language sql stable security definer set search_path to '' as $$
  with c as (
    select id, name, email, phone, tax_number, analytics.dc6860_norm_name(name) nn
      from accounting.customers where tenant_id = p_tenant),
  keys as (
    select id, 'tax'::text k, upper(regexp_replace(tax_number, '[^0-9A-Za-z]', '', 'g')) v from c
     where length(regexp_replace(coalesce(tax_number, ''), '[^0-9A-Za-z]', '', 'g')) >= 5
    union all
    select id, 'email', lower(btrim(email)) from c where lower(btrim(coalesce(email, ''))) ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'
    union all
    select id, 'phone', right(crm.digits(phone), 9) from c
     where length(crm.digits(phone)) >= 7 and crm.digits(phone) !~ '^(\d)\1+$'
    union all
    select id, 'name', nn from c where length(nn) >= 3),
  usable as (
    select k, v from keys group by k, v having count(*) between 2 and 10),
  exact as (
    select a.id ia, b.id ib, a.k from keys a
      join usable u on u.k = a.k and u.v = a.v
      join keys b on b.k = a.k and b.v = a.v and b.id > a.id),
  blocks as (
    select left(nn, 3) blk from c where length(nn) >= 4 group by 1 having count(*) between 2 and 200),
  near_names as (
    select a.id ia, b.id ib, 'similar_name'::text k, extensions.similarity(a.nn, b.nn) sc
      from c a join blocks bl on bl.blk = left(a.nn, 3)
      join c b on left(b.nn, 3) = bl.blk and b.id > a.id and b.nn <> a.nn and abs(length(a.nn) - length(b.nn)) <= 6
     where length(a.nn) >= 4 and length(b.nn) >= 4 and extensions.similarity(a.nn, b.nn) >= 0.8),
  allp as (
    select ia, ib, k, null::numeric sc from exact
    union all
    select ia, ib, k, sc from near_names)
  select ia, ib, array_agg(distinct k order by k), bool_or(k in ('tax', 'email', 'phone')),
         round(max(sc)::numeric, 2)
    from allp
   where not exists (select 1 from analytics.dc6860_not_same n
                      where n.tenant_id = p_tenant and n.customer_a = allp.ia and n.customer_b = allp.ib)
   group by ia, ib
$$;

-- What the screen reads. Owners, admins and accountants only.
create or replace function analytics.dc6860_duplicate_customers(p_tenant uuid, p_limit int default 100)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  p_limit := least(greatest(coalesce(p_limit, 100), 1), 500);

  with p as (select * from analytics.dc6860_pairs(p_tenant)),
  ids as (select customer_a id from p union select customer_b from p),
  hist as (
    select i.customer_id id, count(*)::int invoices, max(coalesce(i.invoice_date, i.created_at::date)) last_on,
           round(sum(coalesce(nullif(i.base_amount, 0), i.amount)), 2) sales,
           round(sum(greatest(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 0)
                     * coalesce(nullif(i.base_amount, 0) / nullif(i.amount, 0), 1))
                 filter (where i.status in ('sent', 'partial')), 2) owed
      from accounting.invoices i join ids on ids.id = i.customer_id
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
     group by i.customer_id),
  cust as (
    select c.id, c.name, c.email, c.phone, c.tax_number, c.is_active, c.credit_limit, c.created_at::date created_on,
           coalesce(h.invoices, 0) invoices, h.last_on, coalesce(h.sales, 0) sales, coalesce(h.owed, 0) owed
      from accounting.customers c join ids on ids.id = c.id left join hist h on h.id = c.id
     where c.tenant_id = p_tenant),
  rows_ as (
    select p.*, a, b,
           a.owed + b.owed combined_owed,
           least(a.credit_limit, b.credit_limit) lowest_limit,
           (a.invoices > 0 and b.invoices > 0) history_split,
           (least(a.credit_limit, b.credit_limit) is not null
             and a.owed + b.owed > least(a.credit_limit, b.credit_limit)
             and (a.credit_limit is null or a.owed <= a.credit_limit)
             and (b.credit_limit is null or b.owed <= b.credit_limit)) credit_hidden
      from p join cust a on a.id = p.customer_a join cust b on b.id = p.customer_b),
  ranked as (
    select r.*, row_number() over (order by r.strong desc, r.credit_hidden desc, r.history_split desc,
                                            r.combined_owed desc, (r.a).sales + (r.b).sales desc, r.customer_a, r.customer_b) rn
      from rows_ r)
  select jsonb_build_object(
    'base', accounting.base_currency(p_tenant), 'as_of', current_date,
    'totals', jsonb_build_object(
        'pairs', count(*), 'strong', count(*) filter (where strong),
        'customers', (select count(*) from ids),
        'history_split', count(*) filter (where history_split),
        'credit_hidden', count(*) filter (where credit_hidden)),
    'pairs', coalesce(jsonb_agg(jsonb_build_object(
        'a', to_jsonb(a), 'b', to_jsonb(b), 'reasons', reasons, 'strong', strong, 'name_score', name_score,
        'combined_owed', combined_owed, 'lowest_limit', lowest_limit,
        'history_split', history_split, 'credit_hidden', credit_hidden) order by rn) filter (where rn <= p_limit), '[]'::jsonb))
  into v_out from ranked;
  return v_out;
end $$;

-- "These are two different customers": hide the pair. Does not change either customer.
create or replace function analytics.dc6860_not_same_mark(p_tenant uuid, p_a uuid, p_b uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_a uuid := least(p_a, p_b); v_b uuid := greatest(p_a, p_b);
begin
  perform analytics.ceo_role(p_tenant);
  if v_a is null or v_a = v_b
     or (select count(*) from accounting.customers c where c.tenant_id = p_tenant and c.id in (v_a, v_b)) <> 2 then
    raise exception 'Those customers were not found in this company' using errcode = '22023';
  end if;
  insert into analytics.dc6860_not_same (tenant_id, customer_a, customer_b, marked_by)
  values (p_tenant, v_a, v_b, (select auth.uid()))
  on conflict (tenant_id, customer_a, customer_b) do nothing;
  return jsonb_build_object('success', true);
end $$;

-- Daily: tell owners about strong pairs (same tax number, email or phone) where both records already have invoices
-- or together they owe more than the lower credit limit. Up to 5 per company per run, once per pair.
create or replace function analytics.dc6860_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; r record; n int := 0; k int; failed int := 0;
begin
  for t in select c.tenant_id from accounting.customers c group by c.tenant_id having count(*) > 1 loop
    begin
      for r in
        with p as (select * from analytics.dc6860_pairs(t.tenant_id) where strong),
        h as (
          select i.customer_id id, count(*) inv,
                 sum(greatest(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 0)) filter (where i.status in ('sent', 'partial')) owed
            from accounting.invoices i
           where i.tenant_id = t.tenant_id and i.status in ('sent', 'partial', 'paid')
             and i.customer_id in (select customer_a from p union select customer_b from p)
           group by i.customer_id)
        select p.customer_a, p.customer_b, p.reasons, ca.name na, cb.name nb,
               coalesce(ha.owed, 0) + coalesce(hb.owed, 0) owed, least(ca.credit_limit, cb.credit_limit) lim,
               (coalesce(ha.inv, 0) > 0 and coalesce(hb.inv, 0) > 0) split
          from p
          join accounting.customers ca on ca.id = p.customer_a and ca.tenant_id = t.tenant_id
          join accounting.customers cb on cb.id = p.customer_b and cb.tenant_id = t.tenant_id
          left join h ha on ha.id = p.customer_a left join h hb on hb.id = p.customer_b
         where (coalesce(ha.inv, 0) > 0 and coalesce(hb.inv, 0) > 0)
            or (least(ca.credit_limit, cb.credit_limit) is not null
                and coalesce(ha.owed, 0) + coalesce(hb.owed, 0) > least(ca.credit_limit, cb.credit_limit))
         order by coalesce(ha.owed, 0) + coalesce(hb.owed, 0) desc, p.customer_a, p.customer_b
         limit 5
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               left('Possible duplicate customer: ' || r.na || ' / ' || r.nb, 200),
               left(r.na || ' and ' || r.nb || ' share the same ' || array_to_string(r.reasons, ', ') || '. '
                    || case when r.split then 'Both have invoices, so their history is split. ' else '' end
                    || case when r.lim is not null and r.owed > r.lim
                            then 'Together they owe ' || round(r.owed) || ', above the credit limit of ' || round(r.lim) || '. ' else '' end
                    || 'Check whether they are the same customer. Nothing has been changed.', 2000),
               '/dashboard/accounting/customers#duplicate-customers',
               'dupcust:' || r.customer_a || ':' || r.customer_b, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end loop;
    exception when others then
      failed := failed + 1;
      raise warning 'dc6860_tick: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'dc6860_tick: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.dc6860_pairs(uuid), analytics.dc6860_tick() from public, anon, authenticated;
revoke all on function analytics.dc6860_duplicate_customers(uuid, int), analytics.dc6860_not_same_mark(uuid, uuid, uuid) from public, anon;
grant execute on function analytics.dc6860_duplicate_customers(uuid, int), analytics.dc6860_not_same_mark(uuid, uuid, uuid) to authenticated;
grant execute on function analytics.dc6860_norm_name(text) to authenticated;

select cron.schedule('dup-customers-daily', '48 12 * * *', 'select analytics.dc6860_tick()')
 where not exists (select 1 from cron.job where jobname = 'dup-customers-daily');
