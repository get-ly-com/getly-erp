-- 6090 Intercompany match.
--
-- Owners with more than one company: what company A says company B owes it, against what B says it owes A.
--
-- How ErpJoy links companies: accounting.group_companies puts a company in one accounting.company_groups group (3060 group
-- overview, 3061 group reports, consolidation). Intercompany invoices (accounting.intercompany_invoices) tie an invoice in the
-- seller to a bill in the buyer, and accounting.intercompany_recon_data (group reconciliation) already compares the intercompany
-- register with accounts 1300 / 2300 for the whole group, but only for a user who is owner or admin of EVERY company in the group,
-- and only for documents made through the intercompany screens. This build adds the document level and the per-pair access:
--   * a pair is two companies of one group, or (no group) two companies where the same person is owner/admin of both and one
--     keeps the other as a customer or vendor, found by tax number (accounting.settings.tax_number against the customer or
--     vendor tax_number) or else by the exact name;
--   * seller side: invoices (sent, partial, paid) to the customer that stands for the buyer; buyer side: bills (open, partial, paid)
--     from the vendor that stands for the seller; open amount = what is still unpaid on each side, in the document currency;
--   * documents are matched by the intercompany link, else vendor reference = invoice number, else same currency and amount
--     within 14 days (only when the candidate is unique on both sides). Left over: invoices the buyer never booked, bills the
--     seller never invoiced, matched documents whose amounts or open amounts differ (one side shows it paid, the other open);
--   * balances are compared per currency, no conversion. For group pairs the existing register-vs-ledger result is shown too.
-- Access: only a user who is owner or admin in BOTH companies sees a pair. Rules only, no AI. Read only, no new tables.

create or replace function analytics.im_norm_tax(p_tax text)
returns text language sql immutable set search_path to '' as $$
  select nullif(regexp_replace(upper(coalesce(p_tax, '')), '[^A-Z0-9]', '', 'g'), '')
$$;

-- Customers (kind customer) or vendors (kind vendor) of p_owner that stand for the company p_other
create or replace function analytics.im_party(p_owner uuid, p_other uuid, p_kind text)
returns table (id uuid, via text)
language sql stable security definer set search_path to '' as $$
  with o as (
    select lower(btrim(t.name)) nm, analytics.im_norm_tax(s.tax_number) tx
      from public.tenants t left join accounting.settings s on s.tenant_id = t.id
     where t.id = p_other)
  select c.id, case when o.tx is not null and analytics.im_norm_tax(c.tax_number) = o.tx then 'tax' else 'name' end
    from o, accounting.customers c
   where p_kind = 'customer' and c.tenant_id = p_owner
     and ((o.tx is not null and analytics.im_norm_tax(c.tax_number) = o.tx) or (o.nm <> '' and lower(btrim(c.name)) = o.nm))
  union all
  select v.id, case when o.tx is not null and analytics.im_norm_tax(v.tax_number) = o.tx then 'tax' else 'name' end
    from o, accounting.vendors v
   where p_kind = 'vendor' and v.tenant_id = p_owner
     and ((o.tx is not null and analytics.im_norm_tax(v.tax_number) = o.tx) or (o.nm <> '' and lower(btrim(v.name)) = o.nm))
$$;

-- Why two companies count as a pair: group, tax, name, or null ('tax' is the stronger link)
create or replace function analytics.im_link(p_a uuid, p_b uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_tax boolean; v_any boolean;
begin
  if p_a = p_b then return null; end if;
  if exists (select 1 from accounting.group_companies x join accounting.group_companies y on y.group_id = x.group_id
              where x.tenant_id = p_a and y.tenant_id = p_b) then
    return 'group';
  end if;
  select coalesce(bool_or(q.via = 'tax'), false), count(*) > 0 into v_tax, v_any from (
    select via from analytics.im_party(p_a, p_b, 'customer')
    union all select via from analytics.im_party(p_a, p_b, 'vendor')
    union all select via from analytics.im_party(p_b, p_a, 'customer')
    union all select via from analytics.im_party(p_b, p_a, 'vendor')) q;
  return case when v_tax then 'tax' when v_any then 'name' end;
end $$;

-- One direction: what p_seller invoiced p_buyer against what p_buyer booked as bills from p_seller. Null when neither side has documents.
create or replace function analytics.im_direction(p_seller uuid, p_buyer uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare r jsonb;
begin
  with inv as (
    select i.id, i.invoice_number num, i.invoice_date d, i.amount, i.currency cur,
           greatest(i.amount - i.amount_paid - i.amount_credited, 0) opn
      from accounting.invoices i
     where i.tenant_id = p_seller and i.status in ('sent', 'partial', 'paid')
       and i.customer_id in (select id from analytics.im_party(p_seller, p_buyer, 'customer'))
       and (i.amount - i.amount_paid - i.amount_credited > 0 or i.invoice_date >= p_today - 365)
  ), bil as (
    select b.id, b.bill_number num, nullif(lower(btrim(b.vendor_ref)), '') vref, b.bill_date d, b.amount, b.currency cur,
           greatest(b.amount - b.amount_paid, 0) opn
      from accounting.bills b
     where b.tenant_id = p_buyer and b.status in ('open', 'partial', 'paid')
       and b.vendor_id in (select id from analytics.im_party(p_buyer, p_seller, 'vendor'))
       and (b.amount - b.amount_paid > 0 or b.bill_date >= p_today - 365)
  ), m1 as (
    select l.invoice_id iid, l.bill_id bid from accounting.intercompany_invoices l
     where l.from_tenant = p_seller and l.to_tenant = p_buyer
       and l.invoice_id in (select id from inv) and l.bill_id in (select id from bil)
  ), c2 as (
    select i.id iid, b.id bid from inv i join bil b on b.vref = lower(btrim(i.num))
     where i.id not in (select iid from m1) and b.id not in (select bid from m1)
  ), m2 as (
    select iid, bid from (select iid, bid, count(*) over (partition by iid) ci, count(*) over (partition by bid) cb from c2) x
     where ci = 1 and cb = 1
  ), c3 as (
    select i.id iid, b.id bid from inv i join bil b on b.cur = i.cur and b.amount = i.amount and abs(b.d - i.d) <= 14
     where i.id not in (select iid from m1 union select iid from m2) and b.id not in (select bid from m1 union select bid from m2)
  ), m3 as (
    select iid, bid from (select iid, bid, count(*) over (partition by iid) ci, count(*) over (partition by bid) cb from c3) x
     where ci = 1 and cb = 1
  ), mt as (
    select iid, bid from m1 union select iid, bid from m2 union select iid, bid from m3
  ), bad as (
    select i.num inum, b.num bnum, i.cur icur, b.cur bcur, i.amount iamt, b.amount bamt, i.opn iopn, b.opn bopn,
           case when i.cur <> b.cur or abs(i.amount - b.amount) > 0.01 then 'amount' else 'settlement' end kind
      from mt join inv i on i.id = mt.iid join bil b on b.id = mt.bid
     where i.cur <> b.cur or abs(i.amount - b.amount) > 0.01 or abs(i.opn - b.opn) > 0.01
  ), ui as (
    select i.* from inv i where i.id not in (select iid from mt) and (i.opn > 0 or i.d >= p_today - 90)
  ), ub as (
    select b.* from bil b where b.id not in (select bid from mt) and (b.opn > 0 or b.d >= p_today - 90)
  ), bal as (
    select coalesce(s.cur, y.cur) cur, coalesce(s.v, 0) seller, coalesce(y.v, 0) buyer
      from (select cur, sum(opn) v from inv group by cur) s full join (select cur, sum(opn) v from bil group by cur) y on y.cur = s.cur
  ), cnt as (
    select (select count(*) from mt) matched, (select count(*) from bad) mismatched,
           (select count(*) from ui) seller_only, (select count(*) from ub) buyer_only,
           (select count(*) from inv) seller_docs, (select count(*) from bil) buyer_docs
  )
  select jsonb_build_object(
      'seller', jsonb_build_object('id', p_seller, 'name', (select name from public.tenants where id = p_seller)),
      'buyer', jsonb_build_object('id', p_buyer, 'name', (select name from public.tenants where id = p_buyer)),
      'status', case when (select count(*) from bal where abs(seller - buyer) >= 0.01) > 0
                       or c.mismatched + c.seller_only + c.buyer_only > 0 then 'differs' else 'agree' end,
      'counts', to_jsonb(c),
      'balances', coalesce((select jsonb_agg(jsonb_build_object('currency', cur, 'seller_says', round(seller, 2), 'buyer_says', round(buyer, 2),
                   'difference', round(seller - buyer, 2)) order by cur) from bal), '[]'::jsonb),
      'mismatched', coalesce((select jsonb_agg(to_jsonb(x)) from (select * from bad order by abs(iopn - bopn) desc, inum limit 10) x), '[]'::jsonb),
      'seller_only', coalesce((select jsonb_agg(jsonb_build_object('number', num, 'date', d, 'amount', amount, 'open', opn, 'currency', cur)
                   order by opn desc, d desc) from (select * from ui order by opn desc, d desc limit 10) z), '[]'::jsonb),
      'buyer_only', coalesce((select jsonb_agg(jsonb_build_object('number', num, 'date', d, 'amount', amount, 'open', opn, 'currency', cur)
                   order by opn desc, d desc) from (select * from ub order by opn desc, d desc limit 10) z), '[]'::jsonb))
    into r
    from cnt c
   where c.seller_docs + c.buyer_docs > 0;
  return r;
end $$;

-- The companies of p_user that can be paired with p_tenant: owner or admin in both. p_check also applies the access gate (callers with a session).
create or replace function analytics.im_others(p_tenant uuid, p_user uuid, p_check boolean)
returns table (tenant_id uuid)
language sql stable security definer set search_path to '' as $$
  select m.tenant_id from public.tenant_members m
   where m.user_id = p_user and m.role in ('owner', 'admin') and m.tenant_id <> p_tenant
     and exists (select 1 from public.tenant_members m0 where m0.tenant_id = p_tenant and m0.user_id = p_user and m0.role in ('owner', 'admin'))
     and (not p_check or access.gate(m.tenant_id, 'accounting.view') <> 'deny')
   order by m.tenant_id limit 50
$$;

-- Everything for one company and one person. No role check: callers are intercompany_match (checks) and the weekly job.
create or replace function analytics.im_build(p_tenant uuid, p_user uuid, p_check boolean, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  o record; v_link text; d1 jsonb; d2 jsonb; dirs jsonb; v_pairs jsonb := '[]'::jsonb; v_status text;
  v_group uuid; v_reg jsonb; v_regpair jsonb;
begin
  select group_id into v_group from accounting.group_companies where tenant_id = p_tenant;
  if v_group is not null then
    begin v_reg := accounting.intercompany_recon_data(v_group)->'pairs';
    exception when others then v_reg := null; end;
  end if;

  for o in select x.tenant_id from analytics.im_others(p_tenant, p_user, p_check) x loop
    v_link := analytics.im_link(p_tenant, o.tenant_id);
    continue when v_link is null;
    d1 := analytics.im_direction(p_tenant, o.tenant_id, p_today);   -- what this company says the other owes
    d2 := analytics.im_direction(o.tenant_id, p_tenant, p_today);   -- what the other says this company owes
    dirs := coalesce((select jsonb_agg(d) from (select d1 d union all select d2) q where d is not null), '[]'::jsonb);
    continue when jsonb_array_length(dirs) = 0;
    v_status := case when exists (select 1 from jsonb_array_elements(dirs) e where e->>'status' = 'differs') then 'differs' else 'agree' end;
    v_regpair := null;
    if v_link = 'group' and v_reg is not null then
      select jsonb_build_object('status', x->>'status', 'difference', x->'difference', 'currency', (select currency from accounting.company_groups where id = v_group))
        into v_regpair
        from jsonb_array_elements(v_reg) x
       where (x->>'from')::uuid in (p_tenant, o.tenant_id) and (x->>'to')::uuid in (p_tenant, o.tenant_id) limit 1;
    end if;
    v_pairs := v_pairs || jsonb_build_array(jsonb_build_object(
      'other', jsonb_build_object('id', o.tenant_id, 'name', (select name from public.tenants where id = o.tenant_id)),
      'link', v_link, 'status', v_status, 'directions', dirs, 'register', v_regpair));
  end loop;

  return jsonb_build_object(
    'today', p_today,
    'self', jsonb_build_object('id', p_tenant, 'name', (select name from public.tenants where id = p_tenant)),
    'pairs', (select coalesce(jsonb_agg(p order by (p->>'status') = 'differs' desc, p->'other'->>'name'), '[]'::jsonb) from jsonb_array_elements(v_pairs) p),
    'pair_count', jsonb_array_length(v_pairs),
    'differing', (select count(*) from jsonb_array_elements(v_pairs) p where p->>'status' = 'differs'));
end $$;

-- What the card calls. Owner or admin of this company, and only pairs where the same person is owner or admin of the other one too.
create or replace function analytics.intercompany_match(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_uid uuid := (select auth.uid());
begin
  perform analytics.ceo_role(p_tenant);
  if v_uid is null or not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = v_uid and m.role in ('owner', 'admin')) then
    raise exception 'Only an owner or admin of both companies can compare their intercompany balances' using errcode = '42501';
  end if;
  return analytics.im_build(p_tenant, v_uid, true, current_date);
end $$;

-- Weekly (Monday): tell each person who is owner/admin of both companies, once per pair per week, when the two sides disagree.
create or replace function analytics.intercompany_match_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare u record; t record; g jsonb; p jsonb; n int := 0; v_week text := to_char(current_date, 'IYYY-IW');
begin
  for u in
    select m.user_id from public.tenant_members m where m.role in ('owner', 'admin')
     group by m.user_id having count(distinct m.tenant_id) between 2 and 50
  loop
    begin
      for t in select m.tenant_id from public.tenant_members m where m.user_id = u.user_id and m.role in ('owner', 'admin') order by 1 loop
        g := analytics.im_build(t.tenant_id, u.user_id, false, current_date);
        for p in select x from jsonb_array_elements(g->'pairs') x
                  where x->>'status' = 'differs' and (x->'other'->>'id')::uuid > t.tenant_id loop
          insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
          values (t.tenant_id, u.user_id,
            'Intercompany balances do not agree: ' || (g->'self'->>'name') || ' and ' || (p->'other'->>'name'),
            'The two companies disagree on what is owed between them: ' ||
              (select string_agg(format('%s says %s %s', d->'seller'->>'name', b->>'seller_says', b->>'currency')
                 || format(', %s says %s', d->'buyer'->>'name', b->>'buyer_says'), '; ')
                 from jsonb_array_elements(p->'directions') d, jsonb_array_elements(d->'balances') b
                where abs((b->>'difference')::numeric) >= 0.01)
              || '. Open the CEO view to see the unmatched documents.',
            '/dashboard/analytics/ceo#intercompany-match',
            'icmatch:' || v_week || ':' || least(t.tenant_id::text, p->'other'->>'id') || ':' || greatest(t.tenant_id::text, p->'other'->>'id'),
            'insights')
          on conflict do nothing;
          n := n + 1;
        end loop;
      end loop;
    exception when others then
      null; -- one person's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.im_norm_tax(text), analytics.im_party(uuid, uuid, text), analytics.im_link(uuid, uuid),
  analytics.im_direction(uuid, uuid, date), analytics.im_others(uuid, uuid, boolean), analytics.im_build(uuid, uuid, boolean, date),
  analytics.intercompany_match_notify_all() from public, anon, authenticated;
revoke all on function analytics.intercompany_match(uuid) from public, anon;
grant execute on function analytics.intercompany_match(uuid) to authenticated;

select cron.schedule('intercompany-match-weekly', '48 8 * * 1', 'select analytics.intercompany_match_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'intercompany-match-weekly');
