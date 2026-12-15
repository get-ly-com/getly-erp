-- 5660 Duplicate payment stopper.
-- Supplier bills get keyed twice, emailed twice, or arrive from two vendor records; the second copy gets paid.
-- Bills already warn about a second copy of a *purchase-order* bill (1645 three-way match) and bill capture flags a
-- scanned duplicate (accounting.bill_captures.duplicate_bill_id). Nothing looked across all bills and payments.
--   analytics.dup_pay_report(tenant, days, gap)   likely duplicate bill pairs and payment pairs, each with the copy that
--     looks like the later one, money still to leave (stop) or already left (recover)
--   analytics.dup_pay_bill_flags(tenant, bill_ids) the same, as one flag per bill, for a payment screen
--   analytics.dup_pay_dismiss / dup_pay_restore    "not a duplicate" (kept in analytics.dup_pay_dismissed)
--   daily job dup-pay-daily                         warns owners once per pair
-- Bills match on: same supplier (tax number, else name, so two vendor records for one supplier count) and same currency, and
--   * same invoice number or supplier reference once spaces, dashes, case, "INV" and leading zeros are ignored;
--   * same amount within p_gap days;  * same purchase order and same amount.
-- Payments match on: same bill, same amount, within 3 days; or same supplier, same amount and the same reference.
-- Rules only, read-only on bills and payments: it does not block a payment. The approval engine (4600) and AP approval
-- triggers have no hold hook for a payment, so this warns on screen and by notification and leaves the decision to a person.

create table if not exists analytics.dup_pay_dismissed (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  kind text not null check (kind in ('bill', 'payment')),
  id_a uuid not null,
  id_b uuid not null,
  note text,
  dismissed_by uuid not null,
  dismissed_at timestamptz not null default now(),
  primary key (tenant_id, kind, id_a, id_b),
  check (id_a < id_b)
);
alter table analytics.dup_pay_dismissed enable row level security;
revoke all on analytics.dup_pay_dismissed from public, anon, authenticated;

create or replace function analytics.dup_role(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null or r not in ('owner', 'admin', 'accountant') or access.gate(p_tenant, 'accounting.view') = 'deny' then
    raise exception 'Only the owner, admins and accountants can see duplicate payments' using errcode = '42501';
  end if;
  return r;
end $$;

-- "INV-0042", "inv 42" and "42" are the same reference. Under 3 letters or digits is too short to trust.
create or replace function analytics.dup_norm_ref(p text)
returns text language sql immutable set search_path to '' as $$
  select case when length(k0) >= 3 then nullif(regexp_replace(
           regexp_replace(k0, '^(invoice|inv|bill|no|num|number)(?=[0-9])', ''), '(?<![0-9])0+(?=[0-9])', '', 'g'), '') end
  from (select regexp_replace(lower(coalesce(p, '')), '[^a-z0-9]', '', 'g') k0) z
$$;

create or replace function analytics.dup_party(p_tax text, p_name text)
returns text language sql immutable set search_path to '' as $$
  select coalesce(nullif(regexp_replace(lower(coalesce(p_tax, '')), '[^a-z0-9]', '', 'g'), ''),
                  regexp_replace(lower(coalesce(p_name, '')), '[^a-z0-9]', '', 'g'))
$$;

-- Bill pairs. At least one bill of the pair is dated in the last p_days; the other may be up to a year older.
create or replace function analytics.dup_pay_bill_pairs(p_tenant uuid, p_days int, p_gap int)
returns table (a uuid, b uuid, score int, reasons text[], suspect uuid, exposure numeric, paid_on_suspect numeric, currency text)
language sql stable security definer set search_path to '' as $$
  with bl as (
    select b.id, b.bill_number, b.vendor_ref, b.bill_date, b.status, b.amount, b.amount_paid, b.currency, b.po_id, b.created_at,
           analytics.dup_party(v.tax_number, v.name) party,
           analytics.dup_norm_ref(b.bill_number) n1, analytics.dup_norm_ref(b.vendor_ref) n2
      from accounting.bills b join accounting.vendors v on v.id = b.vendor_id
     where b.tenant_id = p_tenant and b.status <> 'void' and b.bill_date >= current_date - (p_days + 365)
  ), p as (
    select x, y,
           coalesce(x.n1 is not null and x.n1 in (y.n1, y.n2), false) or coalesce(x.n2 is not null and x.n2 in (y.n1, y.n2), false) as num,
           x.amount = y.amount as same_amt,
           x.amount = y.amount and abs(x.bill_date - y.bill_date) <= p_gap as amt_days,
           x.po_id is not null and x.po_id = y.po_id and x.amount = y.amount as po_amt
      from bl x join bl y on y.id > x.id and y.party = x.party and y.currency = x.currency
     where x.party <> '' and (x.bill_date >= current_date - p_days or y.bill_date >= current_date - p_days)
       and abs(x.bill_date - y.bill_date) <= 365
  ), s as (
    select p.*, (case when num and same_amt then 95 when po_amt then 80 when num then 55 when amt_days then 60 else 0 end) base
      from p where num or amt_days or po_amt
  )
  select (s.x).id, (s.y).id,
         least(99, s.base + case when ((s.num and s.same_amt)::int + s.amt_days::int + s.po_amt::int) > 1 and s.base < 95 then 5 else 0 end),
         array_remove(array[case when s.num then case when s.same_amt then 'same_number' else 'same_number_other_amount' end end,
                            case when s.amt_days and not s.num then 'same_amount_close_dates' end,
                            case when s.po_amt then 'same_order_same_amount' end], null),
         case when ((s.x).created_at, (s.x).id) > ((s.y).created_at, (s.y).id) then (s.x).id else (s.y).id end,
         case when ((s.x).created_at, (s.x).id) > ((s.y).created_at, (s.y).id)
              then case when (s.x).status in ('draft', 'open', 'partial') then greatest((s.x).amount - (s.x).amount_paid, 0) else 0 end
              else case when (s.y).status in ('draft', 'open', 'partial') then greatest((s.y).amount - (s.y).amount_paid, 0) else 0 end end,
         case when ((s.x).created_at, (s.x).id) > ((s.y).created_at, (s.y).id) then (s.x).amount_paid else (s.y).amount_paid end,
         (s.x).currency
    from s
   where not exists (select 1 from analytics.dup_pay_dismissed d
                      where d.tenant_id = p_tenant and d.kind = 'bill' and d.id_a = (s.x).id and d.id_b = (s.y).id)
$$;

-- Payment pairs. The later payment is the suspect: that money has already left.
create or replace function analytics.dup_pay_payment_pairs(p_tenant uuid, p_days int)
returns table (a uuid, b uuid, score int, reasons text[], suspect uuid, amount numeric, currency text)
language sql stable security definer set search_path to '' as $$
  with pl as (
    select pm.id, pm.bill_id, pm.amount, pm.payment_date, pm.created_at, analytics.dup_norm_ref(pm.reference) ref,
           analytics.dup_party(v.tax_number, v.name) party, b.currency
      from accounting.payments pm
      join accounting.bills b on b.id = pm.bill_id
      join accounting.vendors v on v.id = b.vendor_id
     where pm.tenant_id = p_tenant and pm.bill_id is not null and pm.voided_at is null and not pm.is_write_off
       and pm.payment_date >= current_date - (p_days + 30)
  ), p as (
    select x, y,
           x.bill_id = y.bill_id as same_bill,
           x.ref is not null and x.ref = y.ref as same_ref,
           abs(x.payment_date - y.payment_date) <= 3 as close
      from pl x join pl y on y.id > x.id and y.party = x.party and y.currency = x.currency and y.amount = x.amount
     where x.party <> '' and (x.payment_date >= current_date - p_days or y.payment_date >= current_date - p_days)
  ), s as (
    select p.*, case when same_ref and same_bill then 98 when same_ref then 90 when same_bill and close then 85 when close then 55 else 0 end base
      from p
  )
  select (s.x).id, (s.y).id, s.base,
         array_remove(array[case when s.same_ref then 'same_reference' end,
                            case when s.same_bill then 'same_bill_same_amount' else 'same_supplier_same_amount' end,
                            case when s.close then 'within_3_days' end], null),
         case when ((s.x).created_at, (s.x).id) > ((s.y).created_at, (s.y).id) then (s.x).id else (s.y).id end,
         (s.x).amount, (s.x).currency
    from s
   where s.base > 0
     and not exists (select 1 from analytics.dup_pay_dismissed d
                      where d.tenant_id = p_tenant and d.kind = 'payment' and d.id_a = (s.x).id and d.id_b = (s.y).id)
$$;

create or replace function analytics.dup_pay_report(p_tenant uuid, p_days int default 60, p_gap int default 5)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_days int := least(greatest(coalesce(p_days, 60), 7), 365); v_gap int := least(greatest(coalesce(p_gap, 5), 0), 30);
        v_bills jsonb; v_pay jsonb;
begin
  perform analytics.dup_role(p_tenant);

  select coalesce(jsonb_agg(jsonb_build_object(
      'a', analytics.dup_bill_card(p_tenant, q.a), 'b', analytics.dup_bill_card(p_tenant, q.b),
      'score', q.score, 'reasons', to_jsonb(q.reasons), 'suspect', q.suspect, 'currency', q.currency,
      'exposure', q.exposure, 'paid_on_suspect', q.paid_on_suspect,
      'class', case when q.exposure > 0 then 'stop' when q.paid_on_suspect > 0 then 'recover' else 'review' end)
      order by (q.exposure > 0) desc, q.exposure desc, q.score desc), '[]'::jsonb)
    into v_bills
    from (select * from analytics.dup_pay_bill_pairs(p_tenant, v_days, v_gap) order by (exposure > 0) desc, exposure desc, score desc limit 200) q;

  select coalesce(jsonb_agg(jsonb_build_object(
      'a', analytics.dup_payment_card(p_tenant, q.a), 'b', analytics.dup_payment_card(p_tenant, q.b),
      'score', q.score, 'reasons', to_jsonb(q.reasons), 'suspect', q.suspect, 'amount', q.amount, 'currency', q.currency)
      order by q.score desc, q.amount desc), '[]'::jsonb)
    into v_pay
    from (select * from analytics.dup_pay_payment_pairs(p_tenant, v_days) order by score desc, amount desc limit 200) q;

  return jsonb_build_object(
    'days', v_days, 'gap', v_gap,
    'bills', v_bills, 'payments', v_pay,
    'stop', (select coalesce(jsonb_agg(jsonb_build_object('currency', c, 'pairs', n, 'amount', t)), '[]'::jsonb)
               from (select x->>'currency' c, count(*) n, sum((x->>'exposure')::numeric) t
                       from jsonb_array_elements(v_bills) x where x->>'class' = 'stop' group by 1) z),
    'recover', (select coalesce(jsonb_agg(jsonb_build_object('currency', c, 'pairs', n, 'amount', t)), '[]'::jsonb)
                  from (select x->>'currency' c, count(*) n, sum((x->>'paid_on_suspect')::numeric) t
                          from jsonb_array_elements(v_bills) x where x->>'class' = 'recover' group by 1) z),
    'dismissed', (select count(*) from analytics.dup_pay_dismissed where tenant_id = p_tenant));
end $$;

create or replace function analytics.dup_bill_card(p_tenant uuid, p_id uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('id', b.id, 'number', b.bill_number, 'ref', b.vendor_ref, 'vendor', v.name, 'date', b.bill_date,
         'due', b.due_date, 'amount', b.amount, 'paid', b.amount_paid, 'status', b.status, 'created_at', b.created_at)
    from accounting.bills b join accounting.vendors v on v.id = b.vendor_id where b.id = p_id and b.tenant_id = p_tenant
$$;

create or replace function analytics.dup_payment_card(p_tenant uuid, p_id uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('id', pm.id, 'bill_id', b.id, 'bill', b.bill_number, 'vendor', v.name, 'date', pm.payment_date,
         'amount', pm.amount, 'reference', pm.reference, 'created_at', pm.created_at)
    from accounting.payments pm join accounting.bills b on b.id = pm.bill_id join accounting.vendors v on v.id = b.vendor_id
   where pm.id = p_id and pm.tenant_id = p_tenant
$$;

-- One flag per bill, for a payment screen: is any of these bills a likely second copy of another bill that is still alive?
create or replace function analytics.dup_pay_bill_flags(p_tenant uuid, p_bill_ids uuid[])
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.dup_role(p_tenant);
  return coalesce((
    select jsonb_agg(jsonb_build_object('bill_id', f.bill, 'other_id', f.other, 'score', f.score, 'reasons', to_jsonb(f.reasons)))
      from (select distinct on (s.suspect) s.suspect bill, case when s.suspect = s.a then s.b else s.a end other, s.score, s.reasons
              from analytics.dup_pay_bill_pairs(p_tenant, 60, 5) s
             where s.suspect = any (coalesce(p_bill_ids, '{}'::uuid[])) and s.score >= 60
             order by s.suspect, s.score desc) f), '[]'::jsonb);
end $$;

create or replace function analytics.dup_pay_dismiss(p_tenant uuid, p_kind text, p_a uuid, p_b uuid, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare lo uuid := least(p_a, p_b); hi uuid := greatest(p_a, p_b); n int;
begin
  perform analytics.dup_role(p_tenant);
  if p_kind not in ('bill', 'payment') or p_a is null or p_b is null or p_a = p_b then
    raise exception 'Pick two different %s', coalesce(p_kind, 'items') using errcode = '22023';
  end if;
  select count(*) into n from (
    select id from accounting.bills where p_kind = 'bill' and tenant_id = p_tenant and id in (lo, hi)
    union all select id from accounting.payments where p_kind = 'payment' and tenant_id = p_tenant and id in (lo, hi)) z;
  if n <> 2 then raise exception 'Not found' using errcode = 'P0002'; end if;
  insert into analytics.dup_pay_dismissed (tenant_id, kind, id_a, id_b, note, dismissed_by)
  values (p_tenant, p_kind, lo, hi, left(nullif(btrim(p_note), ''), 500), (select auth.uid()))
  on conflict do nothing;
  return analytics.dup_pay_report(p_tenant);
end $$;

create or replace function analytics.dup_pay_restore(p_tenant uuid, p_kind text, p_a uuid, p_b uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.dup_role(p_tenant);
  delete from analytics.dup_pay_dismissed
   where tenant_id = p_tenant and kind = p_kind and id_a = least(p_a, p_b) and id_b = greatest(p_a, p_b);
  return analytics.dup_pay_report(p_tenant);
end $$;

-- Daily (returns how many notifications were new): tell each owner once about a pair where money has not left yet (bill, score 80+) or has just left twice (payment, 85+).
create or replace function analytics.dup_pay_warn_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; r record; n int := 0; k int;
begin
  for t in select distinct b.tenant_id from accounting.bills b where b.bill_date >= current_date - 60 and b.status <> 'void' loop
    begin
      for r in
        select 'bill' kind, s.a, s.b, s.score,
               'Possible duplicate bill: ' || x.vendor || ' ' || x.num_a || ' and ' || x.num_b as title,
               case when s.exposure > 0 then 'Still unpaid: ' || s.exposure || ' ' || s.currency || '. Check before paying, or mark it not a duplicate.'
                    else 'Already paid ' || s.paid_on_suspect || ' ' || s.currency || ' on the later copy. Ask the supplier for a refund or a credit.' end as body
          from analytics.dup_pay_bill_pairs(t.tenant_id, 14, 5) s
          cross join lateral (select v.name vendor, ba.bill_number num_a, bb.bill_number num_b
                                from accounting.bills ba join accounting.bills bb on bb.id = s.b
                                join accounting.vendors v on v.id = ba.vendor_id where ba.id = s.a) x
         where s.score >= 80 and (s.exposure > 0 or s.paid_on_suspect > 0)
        union all
        select 'payment', s.a, s.b, s.score, 'Possible duplicate payment: ' || x.vendor || ' ' || s.amount || ' ' || s.currency,
               'Two payments of the same amount to the same supplier. Ask for the money back if the second one was a mistake.'
          from analytics.dup_pay_payment_pairs(t.tenant_id, 14) s
          cross join lateral (select v.name vendor from accounting.payments pm join accounting.bills b on b.id = pm.bill_id
                                join accounting.vendors v on v.id = b.vendor_id where pm.id = s.a) x
         where s.score >= 85
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, left(r.title, 250), r.body, '/dashboard/accounting/bills#duplicates',
               'duppay:' || r.kind || ':' || r.a || ':' || r.b, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.dup_norm_ref(text), analytics.dup_party(text, text),
  analytics.dup_pay_bill_pairs(uuid, int, int), analytics.dup_pay_payment_pairs(uuid, int),
  analytics.dup_bill_card(uuid, uuid), analytics.dup_payment_card(uuid, uuid),
  analytics.dup_pay_warn_all() from public, anon, authenticated;
revoke all on function analytics.dup_role(uuid) from public, anon, authenticated;
revoke all on function analytics.dup_pay_report(uuid, int, int), analytics.dup_pay_bill_flags(uuid, uuid[]),
  analytics.dup_pay_dismiss(uuid, text, uuid, uuid, text), analytics.dup_pay_restore(uuid, text, uuid, uuid) from public, anon;
grant execute on function analytics.dup_pay_report(uuid, int, int), analytics.dup_pay_bill_flags(uuid, uuid[]),
  analytics.dup_pay_dismiss(uuid, text, uuid, uuid, text), analytics.dup_pay_restore(uuid, text, uuid, uuid) to authenticated;

select cron.schedule('dup-pay-daily', '30 6 * * *', 'select analytics.dup_pay_warn_all()')
 where not exists (select 1 from cron.job where jobname = 'dup-pay-daily');
