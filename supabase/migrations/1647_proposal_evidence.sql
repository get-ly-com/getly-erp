-- 1647: Evidence for finance Brain proposals.
-- planning.proposal_evidence(p_tenant, p_proposal) turns a finance proposal's items into a uniform list of the
-- records behind it (invoice, bill, purchase order, sales order, bank line, expense claim, customer, item,
-- employee): number/name, date, amount in base currency, status, a link to open it, and the rule that put it
-- on the proposal. Each record is re-read now and compared with what the proposal saw, so anything paid,
-- edited, voided or deleted since shows as "changed since proposal". Rules only, no AI.
-- Money (amounts, bank lines, payroll people) is shown only to owners, admins and accountants who are not
-- denied accounting.view, the same rule as analytics.ceo_role. Everyone else sees the records without money.
-- Additive: two new functions, nothing existing is changed.

create or replace function planning.proposal_evidence_item(p_tenant uuid, p_agent text, i jsonb, p_finance boolean, p_base text)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $$
declare
  k text := coalesce(i->>'key', '');
  pfx text := split_part(coalesce(i->>'key', ''), ':', 1);
  typ text; rid uuid;
  found_it boolean := false;
  num text; nm text; dt date; total numeric; bal numeric; st text; rate numeric := 1; cur text; lnk text;
  ok text[]; snap numeric; snap_st text; changes text[] := '{}';
  rule text; rule_plain text; amt numeric;
  days int;
begin
  -- Which record does this item point at?
  if i ? 'invoice_id' and i->>'invoice_id' is not null then typ := 'invoice'; rid := (i->>'invoice_id')::uuid;
  elsif i ? 'bill_id' and i->>'bill_id' is not null then typ := 'bill'; rid := (i->>'bill_id')::uuid;
  elsif i ? 'po_id' and i->>'po_id' is not null then typ := 'purchase_order'; rid := (i->>'po_id')::uuid;
  elsif i ? 'order_id' and i->>'order_id' is not null then typ := 'sales_order'; rid := (i->>'order_id')::uuid;
  elsif pfx in ('invoice', 'bill', 'bank', 'expense', 'customer', 'item', 'employee', 'po', 'purchase_order', 'order', 'sales_order')
        and split_part(k, ':', 2) ~ '^[0-9a-f-]{36}$' then
    typ := case pfx when 'bank' then 'bank_line' when 'expense' then 'expense_claim' when 'po' then 'purchase_order'
                    when 'order' then 'sales_order' else pfx end;
    rid := split_part(k, ':', 2)::uuid;
  elsif i->>'kind' = 'at_risk' and i->>'customer_id' is not null then typ := 'customer'; rid := (i->>'customer_id')::uuid;
  elsif i ? 'item_id' and i->>'item_id' is not null then typ := 'item'; rid := (i->>'item_id')::uuid;
  elsif i ? 'employee_id' and i->>'employee_id' is not null then typ := 'employee'; rid := (i->>'employee_id')::uuid;
  else typ := 'note';
  end if;

  -- Bank lines and payroll people are money/pay data: not shown at all without finance access
  if not p_finance and typ in ('bank_line', 'employee') then return null; end if;

  snap := coalesce(nullif(i->>'balance', '')::numeric, nullif(i->>'amount', '')::numeric);

  if typ = 'invoice' then
    select true, v.invoice_number, v.customer_name, coalesce(v.invoice_date, v.created_at::date), v.amount,
           v.amount - coalesce(v.amount_paid, 0) - coalesce(v.amount_credited, 0), v.status, v.currency,
           case when v.currency is null or v.currency = p_base then 1 else coalesce(v.exchange_rate, 1) end
      into found_it, num, nm, dt, total, bal, st, cur, rate
      from accounting.invoices v where v.id = rid and v.tenant_id = p_tenant;
    lnk := '/dashboard/accounting/invoice/' || rid;
    ok := case when i->>'kind' = 'draft_invoice' then array['draft'] else array['sent', 'partial'] end;
  elsif typ = 'bill' then
    select true, v.bill_number, ve.name, v.bill_date, v.amount, v.amount - coalesce(v.amount_paid, 0), v.status, v.currency,
           case when v.currency is null or v.currency = p_base then 1 else coalesce(v.exchange_rate, 1) end
      into found_it, num, nm, dt, total, bal, st, cur, rate
      from accounting.bills v left join accounting.vendors ve on ve.id = v.vendor_id where v.id = rid and v.tenant_id = p_tenant;
    lnk := '/dashboard/accounting/bills';
    ok := case when i ? 'status' then array[i->>'status'] when i->>'kind' = 'draft_bill' then array['draft'] else array['draft', 'open', 'partial'] end;
  elsif typ = 'purchase_order' then
    select true, v.po_number, ve.name, v.order_date, v.amount, null, v.status, v.currency,
           case when v.currency is null or v.currency = p_base then 1 else coalesce(v.exchange_rate, 1) end
      into found_it, num, nm, dt, total, bal, st, cur, rate
      from accounting.purchase_orders v left join accounting.vendors ve on ve.id = v.vendor_id where v.id = rid and v.tenant_id = p_tenant;
    lnk := '/dashboard/accounting/purchase-orders';
    ok := array['approved', 'pending'];
  elsif typ = 'sales_order' then
    select true, 'SO-' || v.number, c.name, v.order_date, v.total, null, v.status, v.currency, 1
      into found_it, num, nm, dt, total, bal, st, cur, rate
      from revenue.orders v left join accounting.customers c on c.id = v.customer_id where v.id = rid and v.tenant_id = p_tenant;
    lnk := '/dashboard/revenue/orders';
    ok := array['open'];
    snap := coalesce(nullif(i->>'amount', '')::numeric, snap);
    if found_it and cur is not null and cur <> p_base and (i->>'amount') is not null and (i->>'base_amount') is not null
       and (i->>'amount')::numeric <> 0 then rate := (i->>'base_amount')::numeric / (i->>'amount')::numeric; end if;
  elsif typ = 'bank_line' then
    select true, null, v.description, v.line_date, v.amount, null, v.status, p_base, 1
      into found_it, num, nm, dt, total, bal, st, cur, rate
      from accounting.bank_lines v where v.id = rid and v.tenant_id = p_tenant;
    lnk := '/dashboard/accounting/banking';
    ok := array['unmatched'];
  elsif typ = 'expense_claim' then
    select true, 'Claim ' || v.claim_number, v.description, v.expense_date, v.amount, null, v.status, p_base, 1
      into found_it, num, nm, dt, total, bal, st, cur, rate
      from hr.expense_claims v where v.id = rid and v.tenant_id = p_tenant;
    lnk := '/dashboard/hr/expenses';
    ok := array['submitted', 'approved'];
  elsif typ = 'customer' then
    select true, null, c.name, null,
           (select coalesce(sum((iv.amount - coalesce(iv.amount_paid, 0) - coalesce(iv.amount_credited, 0))
                     * case when iv.currency is null or iv.currency = p_base then 1 else coalesce(iv.exchange_rate, 1) end), 0)
              from accounting.invoices iv where iv.tenant_id = p_tenant and iv.customer_id = c.id
               and iv.status in ('sent', 'partial') and iv.due_date < current_date),
           null, case when c.is_active then 'active' else 'inactive' end, p_base, 1
      into found_it, num, nm, dt, total, bal, st, cur, rate
      from accounting.customers c where c.id = rid and c.tenant_id = p_tenant;
    lnk := '/dashboard/accounting/customers';
    ok := null;
  elsif typ = 'item' then
    select true, v.sku, v.name, null, v.price, null, null, p_base, 1
      into found_it, num, nm, dt, total, bal, st, cur, rate
      from inventory.items v where v.id = rid and v.tenant_id = p_tenant;
    -- for purchasing the item's stock is the evidence; remember it in bal
    if found_it and p_agent = 'purchasing' then
      select v.quantity into bal from inventory.items v where v.id = rid;
      st := bal || ' in stock';
    end if;
    lnk := '/dashboard/inventory';
    ok := null;
  elsif typ = 'employee' then
    select true, v.employee_number, trim(coalesce(v.first_name, '') || ' ' || coalesce(v.last_name, '')), v.start_date, null, null,
           case when v.end_date is not null and v.end_date < current_date then 'left' else 'active' end, p_base, 1
      into found_it, num, nm, dt, total, bal, st, cur, rate
      from hr.employees v where v.id = rid and v.tenant_id = p_tenant;
    lnk := '/dashboard/hr/payroll';
    ok := array['active'];
  end if;

  -- What changed since the proposal
  if typ <> 'note' then
    if not coalesce(found_it, false) then
      changes := array['No longer exists'];
    else
      if typ = 'item' and p_agent = 'purchasing' then
        if (i->>'on_hand') is not null and bal is distinct from (i->>'on_hand')::numeric then
          changes := changes || format('Stock was %s, now %s', (i->>'on_hand')::numeric, bal);
        end if;
      elsif typ = 'item' then
        if (i->>'list_price') is not null and total is distinct from (i->>'list_price')::numeric then
          changes := changes || case when p_finance then format('Price was %s, now %s', (i->>'list_price')::numeric, total) else 'Price changed' end;
        end if;
      elsif typ = 'customer' then
        if snap is not null and round(total, 2) <> round(snap, 2) then
          changes := changes || case when p_finance then format('Overdue was %s, now %s', round(snap, 2), round(total, 2)) else 'Overdue amount changed' end;
        end if;
      elsif typ <> 'employee' and snap is not null and total is not null then
        if round(snap, 2) <> round(total, 2) and (bal is null or round(snap, 2) <> round(bal, 2)) then
          changes := changes || case when p_finance then format('Amount was %s, now %s', round(snap, 2), round(coalesce(bal, total), 2)) else 'Amount changed' end;
        end if;
      end if;
      if ok is not null and st is not null and not (st = any(ok)) then
        snap_st := coalesce(i->>'status', ok[1]);
        changes := changes || format('Status was %s, now %s', snap_st, st);
      end if;
    end if;
  end if;

  -- The amount shown: the figure the rule is about (balance when the proposal used it), in base currency
  if typ in ('note') then
    amt := case when (i->>'currency') is null or i->>'currency' = p_base then coalesce(nullif(i->>'base_amount', '')::numeric, snap) else nullif(i->>'base_amount', '')::numeric end;
  elsif typ in ('item', 'employee') then
    amt := case when p_agent = 'purchasing' then nullif(i->>'amount', '')::numeric when p_agent = 'margin' then nullif(i->>'lost', '')::numeric end;
  elsif coalesce(found_it, false) then
    amt := round((case when bal is not null and (snap is null or round(snap, 2) = round(bal, 2) or round(snap, 2) <> round(total, 2)) then bal else total end) * rate, 2);
  end if;

  -- The rule that put it on the proposal (finance wording with figures, plain wording without)
  days := case when (i->>'due_date') ~ '^\d{4}-\d{2}-\d{2}' then current_date - (i->>'due_date')::date end;
  case p_agent
    when 'collections' then
      rule := format('%s is %s days past due (due %s), so the "%s" step applies; %s %s outstanding',
                     coalesce(i->>'number', num), coalesce(days::text, i->>'days_late'), i->>'due_date', i->>'level', coalesce(i->>'currency', p_base), i->>'amount');
      rule_plain := format('%s is %s days past due, so the "%s" step applies', coalesce(i->>'number', num), coalesce(days::text, i->>'days_late'), i->>'level');
    when 'credit' then
      rule := format('Order takes %s''s exposure to %s against a %s limit (%s); %s overdue',
                     i->>'customer', i->>'exposure', i->>'limit', coalesce(i->>'limit_source', 'set by you'), coalesce(i->>'overdue', '0'));
      rule_plain := format('Credit check on an open order for %s', i->>'customer');
    when 'chase' then
      rule := format('%s was expected %s, %s days late; %s of %s received', coalesce(i->>'po_number', num), i->>'expected_date', i->>'days_late', i->>'received', i->>'ordered');
      rule_plain := rule;
    when 'purchasing' then
      rule := format('%s in stock is at or under the reorder level of %s (%s on order); order %s', i->>'on_hand', i->>'reorder_level', coalesce(i->>'on_order', '0'), i->>'quantity');
      rule_plain := rule;
    when 'close' then
      rule := coalesce(i->>'label', 'Open for month-end') || coalesce(': ' || (i->>'detail'), '');
      rule_plain := coalesce(i->>'label', 'Open for month-end');
    when 'billcheck' then
      rule := coalesce((select string_agg(r, '; ') from jsonb_array_elements_text(coalesce(i->'reasons', '[]')) r), 'Flagged before payment');
      rule_plain := 'Flagged before payment: ' || coalesce((select string_agg(f, ', ') from jsonb_array_elements_text(coalesce(i->'flags', '[]')) f), 'check');
    when 'prepay' then
      rule := format('Due in %s days; ', i->>'due_in') || coalesce((select string_agg(r, '; ') from jsonb_array_elements_text(coalesce(i->'reasons', '[]')) r), '');
      rule_plain := format('Due in %s days and likely to be paid late', i->>'due_in');
    when 'margin' then
      rule := coalesce(i->>'reason', 'Margin below your rule');
      rule_plain := case i->>'kind' when 'below_cost' then 'Sold below cost' when 'stale_price' then 'Price is under your price-book floor or cost' else 'Margin below your rule' end;
    when 'cashwatch' then
      rule := coalesce(i->>'detail', case i->>'kind' when 'at_risk' then format('%s overdue that the forecast counts on (oldest due %s)', i->>'amount', i->>'oldest_due')
                                                    when 'funding' then format('%s still to fund by %s', i->>'amount', i->>'need_by') else 'Cash forecast' end);
      rule_plain := case i->>'kind' when 'at_risk' then 'Overdue invoices the cash forecast counts on' when 'delay' then 'Bill that can be paid after the shortfall'
                                    when 'funding' then 'Gap still to fund' else 'Cash goes below zero in the forecast' end;
    when 'payready' then
      rule := coalesce(i->>'detail', 'Before the next pay run');
      rule_plain := rule;
    else
      rule := coalesce(i->>'rule', i->>'detail', i->>'reason', i->>'why', i->>'label');
      rule_plain := 'Flagged by the ' || p_agent || ' check';
  end case;

  return jsonb_build_object(
    'key', k,
    'record_type', typ,
    'record_id', rid,
    'number', coalesce(num, i->>'number', i->>'invoice_number', i->>'bill_number', i->>'po_number', i->>'sku'),
    'name', coalesce(nm, i->>'customer', i->>'vendor', i->>'name', i->>'employee'),
    'date', coalesce(dt::text, i->>'date', i->>'week_start'),
    'amount', case when p_finance then amt end,
    'currency', case when p_finance and amt is not null then p_base end,
    'status', st,
    'link', case when typ = 'note' or not coalesce(found_it, false) then replace(i->>'link', '/saas/', '/dashboard/') else lnk end,
    'rule', case when p_finance then rule else rule_plain end,
    'state', case when typ = 'note' then 'not_a_record' when not coalesce(found_it, false) then 'missing'
                  when cardinality(changes) > 0 then 'changed' else 'current' end,
    'changes', to_jsonb(changes),
    'note', case when typ <> 'note' and (not coalesce(found_it, false) or cardinality(changes) > 0) then 'changed since proposal' end
  );
end;
$$;

create or replace function planning.proposal_evidence(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $$
declare
  r text := planning.role_in(p_tenant);  -- raises for anyone who is not a member of this company
  fin boolean;
  base text := coalesce(accounting.base_currency(p_tenant), 'USD');
  p planning.agent_proposals;
  o core.ai_agent_outputs;
  v_items jsonb; v_agent text; v_title text; v_status text; v_created timestamptz; source text := 'brain';
  out jsonb := '[]'; e jsonb; hidden int := 0; it jsonb;
begin
  fin := r in ('owner', 'admin', 'accountant') and access.gate(p_tenant, 'accounting.view') <> 'deny';

  select * into p from planning.agent_proposals where id = p_proposal and tenant_id = p_tenant;
  if found then
    v_agent := p.agent; v_title := p.title; v_status := p.status; v_created := p.created_at; v_items := coalesce(p.items, '[]');
  else
    select * into o from core.ai_agent_outputs where id = p_proposal and tenant_id = p_tenant and agent = 'cfo';
    if not found then raise exception 'Proposal not found' using errcode = 'P0002'; end if;
    if o.brain_proposal_id is not null then
      return planning.proposal_evidence(p_tenant, o.brain_proposal_id);
    end if;
    source := 'cfo'; v_agent := 'cfo'; v_title := o.title; v_status := o.status; v_created := o.created_at;
    v_items := jsonb_build_array(jsonb_build_object(
      'key', coalesce(case o.ref_type when 'purchase_order' then 'po' when 'sales_order' then 'order' else o.ref_type end, 'note') || ':' || coalesce(o.ref_id::text, ''),
      'amount', o.value, 'currency', o.currency, 'link', o.link,
      'rule', coalesce(o.evidence->>'rule', o.body, o.title)));
  end if;

  if v_agent not in ('close', 'collections', 'chase', 'cashwatch', 'credit', 'billcheck', 'payready', 'prepay', 'margin', 'purchasing', 'cfo') then
    return jsonb_build_object('supported', false, 'agent', v_agent);
  end if;

  for it in select x from jsonb_array_elements(v_items) x loop
    e := planning.proposal_evidence_item(p_tenant, v_agent, it, fin, base);
    if e is null then hidden := hidden + 1; else out := out || jsonb_build_array(e); end if;
  end loop;

  return jsonb_build_object(
    'supported', true, 'source', source, 'proposal_id', p_proposal, 'agent', v_agent, 'title', v_title, 'status', v_status,
    'proposed_at', v_created, 'base', base, 'can_see_money', fin, 'hidden', hidden,
    'changed', (select count(*) from jsonb_array_elements(out) x where x->>'state' in ('changed', 'missing')),
    'items', out);
end;
$$;

revoke all on function planning.proposal_evidence_item(uuid, text, jsonb, boolean, text) from public, anon, authenticated;
revoke all on function planning.proposal_evidence(uuid, uuid) from public, anon;
grant execute on function planning.proposal_evidence(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
