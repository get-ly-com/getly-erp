-- 8541 Contract performance fixes (after 8540, Ironclad gap plan phase 5).
--  1. Per-unit rates on ordinary bill lines: a rate term can say "per hour"; a line with no quantity then reads its
--     count from the description ("40 hours consulting" = 40). The bill trigger is not touched.
--  2. Linking: imported vendor/customer contracts link to the one supplier/customer with exactly that name (or the one
--     picked); existing unlinked contracts are linked the same way once here; revenue.link_contract_party links by hand.
--  3. Alerts: a daily job sends each new over-rate / late-delivery alert once to the contract owner (in-app).
--  4. Suggested terms: revenue.contract_suggest_terms reads rates, caps and "deliver within N days" from the text.
-- Rules only, no AI. Additive.
-- Undo: drop the new functions (contract_line_qty, contract_performance_core, contract_party_match, link_contract_party,
--   contract_promise_alerts_run, contract_suggest_terms), unschedule 'contract-promise-alerts', drop column unit_word,
--   re-run 8540 and 8500's contract_import_accept.

alter table revenue.contract_terms add column if not exists unit_word text
  check (unit_word is null or unit_word ~ '^[a-z][a-z ]{0,39}$');

-- How many units a line is: its quantity, else the number written before the per word in its description.
create or replace function revenue.contract_line_qty(p_line jsonb, p_unit text)
returns numeric language sql immutable set search_path = '' as $$
  select case
    when coalesce(p_line->>'quantity', '') ~ '^\d+(\.\d+)?$' and (p_line->>'quantity')::numeric > 0 then (p_line->>'quantity')::numeric
    when p_unit is not null then nullif(replace(substring(lower(coalesce(p_line->>'description', ''))
      from '(\d[\d,]*(?:\.\d+)?)\s*(?:x\s*)?' || p_unit), ',', '')::numeric, 0)
  end;
$$;

drop function if exists revenue.contract_line_price(jsonb);
-- Unit price of one line: unit_price, else amount / units, else amount.
create or replace function revenue.contract_line_price(p_line jsonb, p_unit text default null)
returns numeric language sql immutable set search_path = '' as $$
  select case
    when coalesce(p_line->>'unit_price', '') ~ '^-?\d+(\.\d+)?$' then (p_line->>'unit_price')::numeric
    when coalesce(p_line->>'amount', '') ~ '^-?\d+(\.\d+)?$' and revenue.contract_line_qty(p_line, p_unit) is not null
      then round((p_line->>'amount')::numeric / revenue.contract_line_qty(p_line, p_unit), 4)
    when coalesce(p_line->>'amount', '') ~ '^-?\d+(\.\d+)?$' then (p_line->>'amount')::numeric
  end;
$$;

-- The one supplier or customer with exactly this name (case and spaces ignored), else null.
create or replace function revenue.contract_party_match(p_tenant uuid, p_side text, p_name text)
returns uuid language plpgsql stable security definer set search_path = '' as $$
declare v uuid[];
begin
  if p_side = 'vendor' then
    select array_agg(id) into v from accounting.vendors where tenant_id = p_tenant and lower(btrim(name)) = lower(btrim(p_name));
  elsif p_side = 'customer' then
    select array_agg(id) into v from accounting.customers where tenant_id = p_tenant and lower(btrim(name)) = lower(btrim(p_name));
  end if;
  return case when cardinality(v) = 1 then v[1] end;
end;
$$;

create or replace function revenue.contract_performance_core(p_tenant uuid, p_contract uuid)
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
  select * into c from revenue.contracts where id = p_contract and tenant_id = p_tenant;
  if not found then raise exception 'Contract not found'; end if;
  v_side := case when c.vendor_id is not null then 'supplier' when c.customer_id is not null then 'customer' end;
  v_from := coalesce(c.start_date, c.signed_at::date, c.created_at::date);
  v_to := least(coalesce(c.end_date, current_date), current_date);
  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'kind', x.kind, 'label', x.label, 'match_words', x.match_words,
      'amount', x.amount, 'tolerance_pct', x.tolerance_pct, 'unit_word', x.unit_word) order by x.created_at), '[]'::jsonb)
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
        select d->>'ref' ref, (d->>'date')::date dt, d->>'id' doc, l->>'description' descr, revenue.contract_line_price(l, t.unit_word) price,
          coalesce(revenue.contract_line_qty(l, t.unit_word), 1) qty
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
              || coalesce(o.ref, 'a document') || ' charges ' || round(o.price, 2) || ' for ' || coalesce(nullif(o.descr, ''), t.label) || ', contract rate ' || t.amount)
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
    v := revenue.contract_performance_core(p_tenant, v_id);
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
  v_unit text := nullif(lower(btrim(coalesce(p_data->>'unit_word', ''))), '');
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
  if v_unit is not null and (v_kind <> 'rate' or v_unit !~ '^[a-z][a-z ]{0,39}$') then raise exception 'The per word is a plain word like hour or day'; end if;
  if v_id is null then
    if (select count(*) from revenue.contract_terms where contract_id = p_contract) >= 30 then raise exception 'Up to 30 terms per contract'; end if;
    insert into revenue.contract_terms (tenant_id, contract_id, kind, label, match_words, amount, tolerance_pct, unit_word, created_by)
    values (p_tenant, p_contract, v_kind, v_label, nullif(btrim(left(coalesce(p_data->>'match_words', ''), 300)), ''), v_amount, v_tol, v_unit, auth.uid())
    returning id into v_id;
  else
    update revenue.contract_terms set kind = v_kind, label = v_label, match_words = nullif(btrim(left(coalesce(p_data->>'match_words', ''), 300)), ''),
      amount = v_amount, tolerance_pct = v_tol, unit_word = v_unit
    where id = v_id and contract_id = p_contract and tenant_id = p_tenant;
    if not found then raise exception 'Term not found'; end if;
  end if;
  perform revenue.contract_event(p_contract, 'term_saved', 'Term saved: ' || v_label);
  return v_id;
end;
$$;

create or replace function accounting.contract_import_accept(p_tenant uuid, p_item uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  it accounting.contract_import_items;
  v_title text := btrim(coalesce(p_data->>'title', ''));
  v_party text := btrim(coalesce(p_data->>'counterparty', ''));
  v_kind text := coalesce(nullif(p_data->>'kind', ''), 'other');
  v_start date;
  v_end date;
  v_value numeric := nullif(p_data->>'value', '')::numeric;
  v_currency text := upper(nullif(btrim(coalesce(p_data->>'currency', '')), ''));
  v_notice int := coalesce(nullif(p_data->>'notice_days', '')::int, 30);
  v_renew boolean := coalesce((p_data->>'auto_renew')::boolean, false);
  v_months int := coalesce(nullif(p_data->>'renewal_months', '')::int, 12);
  v_law text := nullif(left(btrim(coalesce(p_data->>'governing_law', '')), 120), '');
  v_status text;
  v_id uuid;
  v_vendor uuid;
  v_customer uuid;
begin
  perform accounting.require_member(p_tenant);
  select * into it from accounting.contract_import_items where id = p_item and tenant_id = p_tenant for update;
  if not found then raise exception 'Import item not found'; end if;
  if it.status = 'accepted' then raise exception 'This file is already a contract'; end if;
  begin
    v_start := nullif(p_data->>'start_date', '')::date;
    v_end := nullif(p_data->>'end_date', '')::date;
  exception when others then raise exception 'Dates must look like 2024-03-01';
  end;
  if v_title = '' or length(v_title) > 200 then raise exception 'Give the contract a title (up to 200 characters)'; end if;
  if v_party = '' or length(v_party) > 200 then raise exception 'Say who the contract is with'; end if;
  if v_kind not in ('customer', 'vendor', 'nda', 'partner', 'employment', 'other') then raise exception 'Choose the kind of contract'; end if;
  if v_end is not null and v_start is not null and v_end < v_start then raise exception 'The end date can''t be before the start date'; end if;
  if v_value is not null and v_value < 0 then raise exception 'The value can''t be negative'; end if;
  if v_value is not null and v_currency is null then v_currency := accounting.base_currency(p_tenant); end if;
  if v_currency is not null and v_currency !~ '^[A-Z]{3}$' then raise exception 'Currency must be a 3-letter code'; end if;
  if v_notice not between 0 and 730 then raise exception 'Notice must be 0 to 730 days'; end if;
  if v_months not between 1 and 120 then raise exception 'Renewal period must be 1 to 120 months'; end if;

  -- Link to the supplier or customer: the one picked, else the only one with exactly this name
  if v_kind = 'vendor' then
    v_vendor := coalesce(nullif(p_data->>'vendor_id', '')::uuid, revenue.contract_party_match(p_tenant, 'vendor', v_party));
    if v_vendor is not null and not exists (select 1 from accounting.vendors where id = v_vendor and tenant_id = p_tenant) then raise exception 'Supplier not found'; end if;
  elsif v_kind = 'customer' then
    v_customer := coalesce(nullif(p_data->>'customer_id', '')::uuid, revenue.contract_party_match(p_tenant, 'customer', v_party));
    if v_customer is not null and not exists (select 1 from accounting.customers where id = v_customer and tenant_id = p_tenant) then raise exception 'Customer not found'; end if;
  end if;

  v_status := case when v_end is not null and v_end < current_date and not v_renew then 'expired' else 'active' end;
  insert into revenue.contracts (tenant_id, number, title, kind, counterparty, variables, body, status, value, currency,
    start_date, end_date, notice_days, auto_renew, renewal_months, owner_id, signed_at, created_by, vendor_id, customer_id)
  values (p_tenant, revenue.next_number(p_tenant, 'contracts'), v_title, v_kind, v_party,
    jsonb_strip_nulls(jsonb_build_object('imported_from', it.file_name, 'import_item_id', it.id, 'governing_law', v_law)),
    it.text_content, v_status, v_value, case when v_value is not null then v_currency end,
    v_start, v_end, v_notice, v_renew, v_months, auth.uid(), coalesce(v_start::timestamptz, now()), auth.uid(), v_vendor, v_customer)
  returning id into v_id;
  insert into revenue.contract_versions (tenant_id, contract_id, version, title, body, variables, note, created_by)
  values (p_tenant, v_id, 1, v_title, it.text_content, '{}'::jsonb, 'Imported from ' || it.file_name, auth.uid());
  perform revenue.contract_event(v_id, 'created', 'Imported from ' || it.file_name);

  update accounting.contract_import_items
  set status = 'accepted', contract_id = v_id, reviewed_by = auth.uid(), reviewed_at = now(), review_note = null
  where id = p_item;
  return v_id;
end;
$$;


create or replace function revenue.contract_performance(p_tenant uuid, p_contract uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform revenue.require_reader(p_tenant);
  return revenue.contract_performance_core(p_tenant, p_contract);
end;
$$;

-- Link a contract to its supplier or customer by hand. Anyone who can edit contracts.
create or replace function revenue.link_contract_party(p_tenant uuid, p_contract uuid, p_vendor uuid, p_customer uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_name text;
begin
  perform accounting.require_member(p_tenant);
  if (p_vendor is null) = (p_customer is null) then raise exception 'Pick one supplier or one customer'; end if;
  if p_vendor is not null then select name into v_name from accounting.vendors where id = p_vendor and tenant_id = p_tenant;
  else select name into v_name from accounting.customers where id = p_customer and tenant_id = p_tenant; end if;
  if v_name is null then raise exception 'Not found'; end if;
  update revenue.contracts set vendor_id = p_vendor, customer_id = p_customer where id = p_contract and tenant_id = p_tenant;
  if not found then raise exception 'Contract not found'; end if;
  perform revenue.contract_event(p_contract, 'party_linked', 'Linked to ' || v_name);
end;
$$;

-- Terms the contract text already states: "rate of 110 per hour", "not exceed 50,000", "deliver within 14 days".
create or replace function revenue.contract_suggest_terms(p_tenant uuid, p_contract uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_body text; v_out jsonb := '[]'::jsonb; m text[];
begin
  perform revenue.require_reader(p_tenant);
  select lower(coalesce(body, '')) into v_body from revenue.contracts where id = p_contract and tenant_id = p_tenant;
  if not found then raise exception 'Contract not found'; end if;
  v_body := left(v_body, 200000);
  for m in select x from regexp_matches(v_body, '(rate|fee|price|charge)[^.\n]{0,60}?(\d[\d,]*(?:\.\d+)?)\s*(?:per|/|an|a)\s+(hour|day|week|month|unit|item|piece|kg|visit|user)', 'g') x limit 5 loop
    v_out := v_out || jsonb_build_object('kind', 'rate', 'label', initcap(m[3]) || ' ' || m[1], 'amount', replace(m[2], ',', '')::numeric,
      'unit_word', m[3], 'match_words', null, 'source', m[1] || ' ' || m[2] || ' per ' || m[3]);
  end loop;
  for m in select x from regexp_matches(v_body, '(not exceed|no more than|maximum of|capped at|cap of)[^.\n]{0,30}?(\d[\d,]*(?:\.\d+)?)', 'g') x limit 3 loop
    v_out := v_out || jsonb_build_object('kind', 'cap', 'label', 'Spend cap', 'amount', replace(m[2], ',', '')::numeric, 'source', m[1] || ' ' || m[2]);
  end loop;
  for m in select x from regexp_matches(v_body, '(deliver|delivery|dispatch|ship)[^.\n]{0,60}?within\s+(\d+)\s+(?:business |working )?days', 'g') x limit 1 loop
    v_out := v_out || jsonb_build_object('kind', 'delivery', 'label', 'Delivered on time', 'amount', null, 'source', 'within ' || m[2] || ' days');
  end loop;
  -- Leave out what is already a term
  return coalesce((select jsonb_agg(s) from jsonb_array_elements(v_out) s
    where (s->>'amount')::numeric is distinct from 0
      and not exists (select 1 from revenue.contract_terms t where t.contract_id = p_contract and t.kind = s->>'kind'
        and (t.kind = 'delivery' or t.amount = (s->>'amount')::numeric))), '[]'::jsonb);
end;
$$;

-- Daily: each new over-rate or late-delivery alert once to the contract owner.
create or replace function revenue.contract_promise_alerts_run()
returns int language plpgsql security definer set search_path = '' as $$
declare c record; v jsonb; a jsonb; n int := 0;
begin
  for c in select k.id, k.tenant_id, k.number, k.title, coalesce(k.owner_id, k.created_by) owner
    from revenue.contracts k
    where k.status = 'active' and coalesce(k.owner_id, k.created_by) is not null
      and exists (select 1 from revenue.contract_terms t where t.contract_id = k.id)
    limit 5000
  loop
    begin
      v := revenue.contract_performance_core(c.tenant_id, c.id);
      for a in select x from jsonb_array_elements(coalesce(v->'alerts', '[]'::jsonb)) x where x->>'kind' in ('rate', 'delivery') loop
        perform revenue.notify(c.tenant_id, array[c.owner], left('Contract ' || c.number || ': ' || coalesce(c.title, ''), 200), a->>'text',
          '/dashboard/docs/contracts/' || c.id,
          'contract-promise:' || c.id || ':' || coalesce(a->>'doc', a->>'ref', '') || ':' || coalesce(a->>'line', '') || ':' || coalesce(a->>'term', ''));
        n := n + 1;
      end loop;
    exception when others then
      raise warning 'contract_promise_alerts_run % failed: %', c.id, sqlerrm;
    end;
  end loop;
  return n;
end;
$$;

-- Link existing unlinked vendor/customer contracts to the only party with exactly their name
update revenue.contracts k set vendor_id = revenue.contract_party_match(k.tenant_id, 'vendor', k.counterparty)
where k.kind = 'vendor' and k.vendor_id is null and k.customer_id is null and revenue.contract_party_match(k.tenant_id, 'vendor', k.counterparty) is not null;
update revenue.contracts k set customer_id = revenue.contract_party_match(k.tenant_id, 'customer', k.counterparty)
where k.kind = 'customer' and k.vendor_id is null and k.customer_id is null and revenue.contract_party_match(k.tenant_id, 'customer', k.counterparty) is not null;

revoke all on function revenue.contract_line_qty(jsonb, text), revenue.contract_line_price(jsonb, text),
  revenue.contract_party_match(uuid, text, text), revenue.contract_performance_core(uuid, uuid),
  revenue.contract_promise_alerts_run() from public, anon, authenticated;
revoke all on function revenue.contract_performance(uuid, uuid), revenue.contract_advice(uuid, uuid[]), revenue.save_contract_term(uuid, uuid, jsonb),
  revenue.link_contract_party(uuid, uuid, uuid, uuid), revenue.contract_suggest_terms(uuid, uuid) from public, anon;
grant execute on function revenue.contract_performance(uuid, uuid), revenue.contract_advice(uuid, uuid[]), revenue.save_contract_term(uuid, uuid, jsonb),
  revenue.link_contract_party(uuid, uuid, uuid, uuid), revenue.contract_suggest_terms(uuid, uuid) to authenticated;

select cron.unschedule('contract-promise-alerts') where exists (select 1 from cron.job where jobname = 'contract-promise-alerts');
select cron.schedule('contract-promise-alerts', '41 6 * * *', 'select revenue.contract_promise_alerts_run()');

notify pgrst, 'reload schema';
