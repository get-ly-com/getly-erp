-- 8540 Did the deal keep its promises? (Ironclad gap plan, phase 5; docs/CONTRACTS-IRONCLAD-GAPS-PLAN.md).
--
-- Ironclad stops at signature; we hold the invoices, bills, purchase orders and goods receipts.
-- A contract gets terms (revenue.contract_terms):
--   rate      the agreed unit price for lines matching some words (or every line), with a tolerance in %
--   cap       the most that may be billed over the contract's dates
--   delivery  orders must arrive by the date promised (supplier contracts)
-- revenue.contract_performance compares them with the real documents between the contract's start and end:
--   supplier contracts (vendor set): bills and purchase orders + receipts for that vendor
--   customer contracts (customer set): invoices for that customer
-- and returns: billed vs contract value, each line priced off the rate, cap used, deliveries on time x/y, and an
-- advice of renew / renegotiate / drop with the reason in numbers. Promise Keeper (5420) is a read-only list with no
-- tables, so nothing there to reuse; this reads the same source tables.
-- Rules only, no AI. Read-only over accounting/procure. Additive only.
-- Undo: drop function revenue.contract_performance(uuid, uuid), revenue.contract_advice(uuid, uuid[]),
--   revenue.save_contract_term(uuid, uuid, jsonb), revenue.delete_contract_term(uuid, uuid), revenue.contract_line_price(jsonb);
--   drop table revenue.contract_terms;

create table if not exists revenue.contract_terms (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  contract_id uuid not null references revenue.contracts(id) on delete cascade,
  kind text not null check (kind in ('rate', 'cap', 'delivery')),
  label text not null check (length(label) between 1 and 120),
  match_words text check (match_words is null or length(match_words) <= 300),
  amount numeric check (amount is null or amount >= 0),
  tolerance_pct numeric not null default 0 check (tolerance_pct between 0 and 100),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  check (kind = 'delivery' or amount is not null)
);
create index if not exists contract_terms_contract_idx on revenue.contract_terms (contract_id);
alter table revenue.contract_terms enable row level security;
revoke all on revenue.contract_terms from public, anon, authenticated;

-- Unit price of one bill or invoice line: unit_price, else amount / quantity, else amount.
create or replace function revenue.contract_line_price(p_line jsonb)
returns numeric language sql immutable set search_path = '' as $$
  select case
    when coalesce(p_line->>'unit_price', '') ~ '^-?\d+(\.\d+)?$' then (p_line->>'unit_price')::numeric
    when coalesce(p_line->>'amount', '') ~ '^-?\d+(\.\d+)?$' and coalesce(p_line->>'quantity', '') ~ '^\d+(\.\d+)?$' and (p_line->>'quantity')::numeric > 0
      then round((p_line->>'amount')::numeric / (p_line->>'quantity')::numeric, 4)
    when coalesce(p_line->>'amount', '') ~ '^-?\d+(\.\d+)?$' then (p_line->>'amount')::numeric
  end;
$$;

create or replace function revenue.contract_performance(p_tenant uuid, p_contract uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  c revenue.contracts;
  v_side text;
  v_from date;
  v_to date;
  v_docs jsonb;
  v_billed numeric;
  v_terms jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_alerts jsonb := '[]'::jsonb;
  v_del jsonb := null;
  t record;
  v_over int := 0;
  v_cap_over boolean := false;
  v_ontime int;
  v_total int;
  v_advice text;
  v_reason text;
begin
  perform revenue.require_reader(p_tenant);
  select * into c from revenue.contracts where id = p_contract and tenant_id = p_tenant;
  if not found then raise exception 'Contract not found'; end if;
  v_side := case when c.vendor_id is not null then 'supplier' when c.customer_id is not null then 'customer' end;
  v_from := coalesce(c.start_date, c.signed_at::date, c.created_at::date);
  v_to := least(coalesce(c.end_date, current_date), current_date);
  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'kind', x.kind, 'label', x.label, 'match_words', x.match_words,
      'amount', x.amount, 'tolerance_pct', x.tolerance_pct) order by x.created_at), '[]'::jsonb)
    into v_terms from revenue.contract_terms x where x.contract_id = p_contract and x.tenant_id = p_tenant;

  if v_side is null then
    return jsonb_build_object('side', null, 'terms', v_terms, 'from', v_from, 'to', v_to, 'advice', null,
      'reason', 'Link this contract to a customer or supplier to compare it with real invoices and deliveries.');
  end if;

  -- The documents in the contract's dates: bills for a supplier, invoices for a customer (not drafts or voided ones)
  if v_side = 'supplier' then
    select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'ref', coalesce(b.bill_number, b.vendor_ref), 'date', b.bill_date,
        'total', b.amount, 'currency', b.currency, 'lines', coalesce(b.line_items, '[]'::jsonb)) order by b.bill_date), '[]'::jsonb),
      coalesce(sum(b.amount), 0)
      into v_docs, v_billed
      from accounting.bills b where b.tenant_id = p_tenant and b.vendor_id = c.vendor_id
        and b.bill_date between v_from and v_to and coalesce(b.status, '') not in ('draft', 'void', 'voided', 'cancelled');
  else
    select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'ref', i.invoice_number, 'date', coalesce(i.invoice_date, i.created_at::date),
        'total', i.amount, 'currency', i.currency, 'lines', case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end)
        order by coalesce(i.invoice_date, i.created_at::date)), '[]'::jsonb),
      coalesce(sum(i.amount - coalesce(i.amount_credited, 0)), 0)
      into v_docs, v_billed
      from accounting.invoices i where i.tenant_id = p_tenant and i.customer_id = c.customer_id
        and coalesce(i.invoice_date, i.created_at::date) between v_from and v_to and coalesce(i.status, '') not in ('draft', 'void', 'voided', 'cancelled');
  end if;

  for t in select * from revenue.contract_terms where contract_id = p_contract and tenant_id = p_tenant order by created_at loop
    if t.kind = 'rate' then
      -- Every matching line priced off the agreed rate. Supplier: above is bad. Customer: below is money left behind.
      with lines as (
        select d->>'ref' ref, (d->>'date')::date dt, d->>'id' doc, l->>'description' descr, revenue.contract_line_price(l) price,
          coalesce(nullif(l->>'quantity', '')::numeric, 1) qty
        from jsonb_array_elements(v_docs) d, jsonb_array_elements(d->'lines') l
        where coalesce(btrim(t.match_words), '') = ''
           or exists (select 1 from regexp_split_to_table(t.match_words, ',') w where btrim(w) <> '' and strpos(lower(coalesce(l->>'description', '')), lower(btrim(w))) > 0)
      ), off as (
        select * from lines where price is not null and (
          (v_side = 'supplier' and price > t.amount * (1 + t.tolerance_pct / 100))
          or (v_side = 'customer' and price < t.amount * (1 - t.tolerance_pct / 100)))
      )
      select v_lines || jsonb_build_object('term', t.label, 'rate', t.amount, 'checked', (select count(*) from lines where price is not null),
          'off', (select count(*) from off),
          'avg', (select round(avg(price), 2) from lines where price is not null),
          'extra', (select round(sum(abs(price - t.amount) * qty), 2) from off)),
        v_alerts || coalesce((select jsonb_agg(jsonb_build_object('kind', 'rate', 'term', t.label, 'doc', o.doc, 'ref', o.ref, 'date', o.dt, 'line', o.descr,
            'price', o.price, 'rate', t.amount,
            'text', case when v_side = 'supplier' then 'Price above contract: ' else 'Billed below contract: ' end
              || coalesce(o.ref, 'a document') || ' charges ' || o.price || ' for ' || coalesce(nullif(o.descr, ''), t.label) || ', contract rate ' || t.amount)
            order by o.dt) from off o), '[]'::jsonb),
        v_over + (select count(*) from off)
      into v_lines, v_alerts, v_over;
    elsif t.kind = 'cap' then
      if v_billed > t.amount then
        v_cap_over := true;
        v_alerts := v_alerts || jsonb_build_object('kind', 'cap', 'term', t.label,
          'text', t.label || ': billed ' || round(v_billed, 2) || ' against a cap of ' || t.amount);
      end if;
    end if;
  end loop;

  -- Deliveries on supplier contracts: each purchase order in the dates, first receipt against the promised date
  if v_side = 'supplier' and exists (select 1 from revenue.contract_terms where contract_id = p_contract and kind = 'delivery') then
    with po as (
      select p.id, p.po_number, coalesce(p.supplier_promised_date, p.expected_date) promised,
        (select min(r.received_on) from procure.receipts r where r.po_id = p.id and r.tenant_id = p_tenant) received
      from accounting.purchase_orders p
      where p.tenant_id = p_tenant and p.vendor_id = c.vendor_id and p.order_date between v_from and v_to
        and coalesce(p.supplier_promised_date, p.expected_date) is not null
        and coalesce(p.supplier_promised_date, p.expected_date) <= current_date
        and coalesce(p.status, '') not in ('draft', 'cancelled', 'rejected')
    )
    select count(*) filter (where received is not null and received <= promised), count(*),
      coalesce(jsonb_agg(jsonb_build_object('kind', 'delivery', 'ref', po_number, 'date', promised,
        'text', 'Late delivery: ' || coalesce(po_number, 'an order') || ' was due ' || promised
          || case when received is null then ', not received yet' else ', received ' || received end) order by promised)
        filter (where received is null or received > promised), '[]'::jsonb)
      into v_ontime, v_total, v_del from po;
    v_alerts := v_alerts || v_del;
  end if;

  -- Advice from the numbers
  if v_total >= 3 and v_ontime::numeric / v_total < 0.6 then
    v_advice := 'drop';
    v_reason := 'Only ' || v_ontime || ' of ' || v_total || ' deliveries came on time.';
    if v_over > 0 then v_reason := v_reason || ' ' || v_over || case when v_over = 1 then ' line was' else ' lines were' end || ' priced above the contract.'; end if;
  elsif v_over > 0 or v_cap_over or (v_total > 0 and v_ontime < v_total) then
    v_advice := 'renegotiate';
    v_reason := concat_ws(' ',
      case when v_over > 0 then v_over || case when v_over = 1 then ' line was ' else ' lines were ' end
        || case when v_side = 'supplier' then 'charged above' else 'billed below' end || ' the contract rate'
        || coalesce(' (' || (select sum((x->>'extra')::numeric) from jsonb_array_elements(v_lines) x) || ' in total)', '') || '.' end,
      case when v_cap_over then 'Billing went past the cap.' end,
      case when v_total > 0 and v_ontime < v_total then (v_total - v_ontime) || ' of ' || v_total || ' deliveries were late.' end);
  elsif jsonb_array_length(v_docs) = 0 and coalesce(v_total, 0) = 0 then
    v_advice := null;
    v_reason := 'No ' || case when v_side = 'supplier' then 'bills or orders' else 'invoices' end || ' in the contract''s dates yet.';
  else
    v_advice := 'renew';
    v_reason := concat_ws(' ', 'Prices kept to the contract.',
      case when v_total > 0 then 'All ' || v_total || ' deliveries on time.' end);
  end if;

  return jsonb_build_object('side', v_side, 'from', v_from, 'to', v_to, 'terms', v_terms,
    'documents', jsonb_array_length(v_docs), 'billed', round(v_billed, 2), 'contract_value', c.value, 'currency', c.currency,
    'rates', v_lines, 'deliveries', case when v_total is null then null else jsonb_build_object('on_time', v_ontime, 'total', v_total) end,
    'alerts', v_alerts, 'advice', v_advice, 'reason', v_reason);
end;
$$;

-- Advice for many contracts at once, for the renewals list: {contract_id: {advice, reason, alerts}}
create or replace function revenue.contract_advice(p_tenant uuid, p_ids uuid[])
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_id uuid;
  v jsonb;
  v_out jsonb := '{}'::jsonb;
begin
  perform revenue.require_reader(p_tenant);
  if cardinality(coalesce(p_ids, '{}')) > 200 then raise exception 'Up to 200 contracts at a time'; end if;
  for v_id in select distinct x from unnest(coalesce(p_ids, '{}')) x loop
    if not exists (select 1 from revenue.contracts where id = v_id and tenant_id = p_tenant) then continue; end if;
    v := revenue.contract_performance(p_tenant, v_id);
    if v->>'advice' is not null then
      v_out := v_out || jsonb_build_object(v_id::text, jsonb_build_object('advice', v->>'advice', 'reason', v->>'reason',
        'alerts', jsonb_array_length(v->'alerts')));
    end if;
  end loop;
  return v_out;
end;
$$;

-- Add or change one term. Anyone who can edit contracts.
create or replace function revenue.save_contract_term(p_tenant uuid, p_contract uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid := nullif(p_data->>'id', '')::uuid;
  v_kind text := p_data->>'kind';
  v_label text := nullif(btrim(coalesce(p_data->>'label', '')), '');
  v_amount numeric;
  v_tol numeric := 0;
begin
  perform accounting.require_member(p_tenant);
  if not exists (select 1 from revenue.contracts where id = p_contract and tenant_id = p_tenant) then raise exception 'Contract not found'; end if;
  if v_kind not in ('rate', 'cap', 'delivery') then raise exception 'Choose a rate, a cap or on-time delivery'; end if;
  if v_label is null then raise exception 'Give the term a name'; end if;
  if length(v_label) > 120 then raise exception 'Keep the name under 120 characters'; end if;
  if v_kind <> 'delivery' then
    if coalesce(p_data->>'amount', '') !~ '^\d+(\.\d+)?$' then raise exception 'Give the amount as a number'; end if;
    v_amount := (p_data->>'amount')::numeric;
  end if;
  if coalesce(p_data->>'tolerance_pct', '') <> '' then
    if (p_data->>'tolerance_pct') !~ '^\d+(\.\d+)?$' or (p_data->>'tolerance_pct')::numeric > 100 then raise exception 'Tolerance is a %% between 0 and 100'; end if;
    v_tol := (p_data->>'tolerance_pct')::numeric;
  end if;
  if v_id is null then
    if (select count(*) from revenue.contract_terms where contract_id = p_contract) >= 30 then raise exception 'Up to 30 terms per contract'; end if;
    insert into revenue.contract_terms (tenant_id, contract_id, kind, label, match_words, amount, tolerance_pct, created_by)
    values (p_tenant, p_contract, v_kind, v_label, nullif(btrim(left(coalesce(p_data->>'match_words', ''), 300)), ''), v_amount, v_tol, auth.uid())
    returning id into v_id;
  else
    update revenue.contract_terms set kind = v_kind, label = v_label, match_words = nullif(btrim(left(coalesce(p_data->>'match_words', ''), 300)), ''),
      amount = v_amount, tolerance_pct = v_tol
    where id = v_id and contract_id = p_contract and tenant_id = p_tenant;
    if not found then raise exception 'Term not found'; end if;
  end if;
  perform revenue.contract_event(p_contract, 'term_saved', 'Term saved: ' || v_label);
  return v_id;
end;
$$;

create or replace function revenue.delete_contract_term(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_contract uuid; v_label text;
begin
  perform accounting.require_member(p_tenant);
  delete from revenue.contract_terms where id = p_id and tenant_id = p_tenant returning contract_id, label into v_contract, v_label;
  if v_contract is null then raise exception 'Term not found'; end if;
  perform revenue.contract_event(v_contract, 'term_removed', 'Term removed: ' || v_label);
end;
$$;

revoke all on function revenue.contract_line_price(jsonb) from public, anon, authenticated;
revoke all on function revenue.contract_performance(uuid, uuid), revenue.contract_advice(uuid, uuid[]),
  revenue.save_contract_term(uuid, uuid, jsonb), revenue.delete_contract_term(uuid, uuid) from public, anon;
grant execute on function revenue.contract_performance(uuid, uuid), revenue.contract_advice(uuid, uuid[]),
  revenue.save_contract_term(uuid, uuid, jsonb), revenue.delete_contract_term(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
