-- 7170 Stock vs ledger value.
--
-- The stock register (inventory.items.stock_value, kept by every stock movement) and the general ledger stock account (1400
-- Inventory) are meant to move together, but they drift: a manual journal posted to 1400, an item value changed without a
-- stock movement, an invoice or bill whose stock cost and ledger entry no longer agree, or a ledger entry dated in the future.
-- This compares the two totals and names the likely cause of each part of the difference from what the books actually show.
-- Rules only, no AI. Read only: no new tables, never changes items, customers, suppliers or entries.
--
-- Reuses: the 1400 ledger rule of inventory.stock_valuation (same account, posted lines dated up to the day), and the shape of
-- 6690 asset register vs ledger (build/asset-ledger): one build function, one role-checked RPC, one daily notifier, a card on
-- Month-end close.
--
-- Register side:  sum(inventory.items.stock_value)
-- Ledger side:    debit - credit on account 1400, entries dated up to today
-- Likely causes (each checked against the books, not guessed). The effect is on (ledger - register):
--   manual_journals     entries with source_type 'manual' that touch 1400 and no stock movement (their net on 1400)
--   item_value_changed  items whose stock_value differs from the sum of their movement costs, after write-downs and reversals
--                       to net realisable value (nrv_writedown / nrv_reversal, which change the value with no movement)
--   invoice_cost_gap    sent invoices whose stock movement cost differs from their cost-of-sales entry on 1400
--   bill_gap            bills whose stock movement cost differs from their bill entry on 1400
--   future_dated        entries on 1400 dated after today (stock has already moved, the ledger has not yet)
-- Anything left over is "not explained" (other modules' postings, opening balances and similar).
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view. All functions are prefixed svl7170_.

-- Ledger balance (debit - credit) on one account, optional date window
create or replace function analytics.svl7170_balance(p_tenant uuid, p_account uuid, p_from date, p_to date)
returns numeric language sql stable security definer set search_path to '' as $$
  select coalesce(sum(jl.debit - jl.credit), 0)
    from accounting.journal_lines jl join accounting.journal_entries e on e.id = jl.entry_id
   where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and jl.account_id = p_account
     and (p_from is null or e.entry_date >= p_from) and (p_to is null or e.entry_date <= p_to)
$$;

-- The whole answer for one company. No role check: callers are stock_ledger_value (checks) and the daily job.
create or replace function analytics.svl7170_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_acc uuid := accounting.account_by_code(p_tenant, '1400');
  v_items int; r_val numeric; l_val numeric; v_diff numeric;
  c_man numeric; n_man int; x_man jsonb;
  c_item numeric; n_item int; x_item jsonb;
  c_inv numeric; n_inv int; x_inv jsonb;
  c_bill numeric; n_bill int; x_bill jsonb;
  c_fut numeric; n_fut int;
  v_causes jsonb := '[]'::jsonb; v_unx numeric; v_sentence text;
begin
  select count(*), coalesce(sum(i.stock_value), 0) into v_items, r_val from inventory.items i where i.tenant_id = p_tenant;
  if v_acc is null or (v_items = 0 and not exists (select 1 from accounting.journal_lines jl where jl.tenant_id = p_tenant and jl.account_id = v_acc)) then
    return jsonb_build_object('currency', v_cur, 'as_of', p_today, 'has_stock', false, 'differs', false,
      'sentence', 'No stock is held or booked.', 'causes', '[]'::jsonb);
  end if;

  l_val := analytics.svl7170_balance(p_tenant, v_acc, null, p_today);
  v_diff := round(l_val - r_val, 2);

  -- manual journals on 1400
  select coalesce(sum(z.net), 0), count(*),
         coalesce(jsonb_agg(z.label order by abs(z.net) desc) filter (where z.rn <= 5), '[]'::jsonb)
    into c_man, n_man, x_man
    from (select e.id, sum(jl.debit - jl.credit) net,
                 '#' || e.entry_number || ' ' || left(e.memo, 60) label,
                 row_number() over (order by abs(sum(jl.debit - jl.credit)) desc) rn
            from accounting.journal_entries e join accounting.journal_lines jl on jl.entry_id = e.id
           where e.tenant_id = p_tenant and jl.tenant_id = p_tenant and jl.account_id = v_acc
             and e.source_type = 'manual' and e.entry_date <= p_today
             and not exists (select 1 from inventory.movements m where m.tenant_id = p_tenant and m.id = e.source_id)
           group by e.id, e.entry_number, e.memo
          having sum(jl.debit - jl.credit) <> 0) z;

  -- item value changed with no stock movement (after NRV write-downs and reversals)
  select -coalesce(sum(z.gap), 0), count(*),
         coalesce(jsonb_agg(z.name order by abs(z.gap) desc) filter (where z.rn <= 5), '[]'::jsonb)
    into c_item, n_item, x_item
    from (select i.name, g.gap, row_number() over (order by abs(g.gap) desc) rn
            from inventory.items i
            cross join lateral (
              select round(i.stock_value
                     - coalesce((select sum(m.cost) from inventory.movements m where m.tenant_id = p_tenant and m.item_id = i.id), 0)
                     - coalesce((select sum(jl.debit - jl.credit) from accounting.journal_entries e
                                   join accounting.journal_lines jl on jl.entry_id = e.id
                                  where e.tenant_id = p_tenant and jl.tenant_id = p_tenant and jl.account_id = v_acc
                                    and e.source_type in ('nrv_writedown', 'nrv_reversal') and e.source_id = i.id), 0), 2) gap) g
           where i.tenant_id = p_tenant and abs(g.gap) >= 0.5) z;

  -- invoices: stock cost moved vs cost-of-sales entry on 1400
  select coalesce(sum(z.gap), 0), count(*),
         coalesce(jsonb_agg(z.label order by abs(z.gap) desc) filter (where z.rn <= 5), '[]'::jsonb)
    into c_inv, n_inv, x_inv
    from (select mv.invoice_id, round(coalesce(gl.net, 0) - mv.cost, 2) gap,
                 coalesce(inv.invoice_number, 'invoice') label,
                 row_number() over (order by abs(coalesce(gl.net, 0) - mv.cost) desc) rn
            from (select m.invoice_id, sum(m.cost) cost from inventory.movements m
                   where m.tenant_id = p_tenant and m.invoice_id is not null group by 1) mv
            left join accounting.invoices inv on inv.id = mv.invoice_id and inv.tenant_id = p_tenant
            left join lateral (
              select sum(jl.debit - jl.credit) net from accounting.journal_entries e join accounting.journal_lines jl on jl.entry_id = e.id
               where e.tenant_id = p_tenant and jl.tenant_id = p_tenant and jl.account_id = v_acc
                 and e.source_type = 'invoice_cost' and e.source_id = mv.invoice_id and e.entry_date <= p_today) gl on true
           where abs(coalesce(gl.net, 0) - mv.cost) >= 0.5
             and not exists (select 1 from accounting.journal_entries f where f.tenant_id = p_tenant and f.source_type = 'invoice_cost'
                              and f.source_id = mv.invoice_id and f.entry_date > p_today)) z;

  -- bills: stock cost received vs bill entry on 1400 (only bills that moved stock and booked something to 1400)
  select coalesce(sum(z.gap), 0), count(*),
         coalesce(jsonb_agg(z.label order by abs(z.gap) desc) filter (where z.rn <= 5), '[]'::jsonb)
    into c_bill, n_bill, x_bill
    from (select round(gl.net - mv.cost, 2) gap, coalesce(b.bill_number, 'bill') label,
                 row_number() over (order by abs(gl.net - mv.cost) desc) rn
            from (select m.bill_id, sum(m.cost) cost from inventory.movements m
                   where m.tenant_id = p_tenant and m.bill_id is not null group by 1) mv
            left join accounting.bills b on b.id = mv.bill_id and b.tenant_id = p_tenant
            join lateral (
              select sum(jl.debit - jl.credit) net from accounting.journal_entries e join accounting.journal_lines jl on jl.entry_id = e.id
               where e.tenant_id = p_tenant and jl.tenant_id = p_tenant and jl.account_id = v_acc
                 and e.source_type = 'bill' and e.source_id = mv.bill_id and e.entry_date <= p_today) gl on gl.net is not null
           where abs(gl.net - mv.cost) >= 0.5) z;

  -- future dated entries on 1400 (missing from the ledger today)
  select coalesce(sum(z.net), 0), count(*) into c_fut, n_fut
    from (select e.id, sum(jl.debit - jl.credit) net from accounting.journal_entries e join accounting.journal_lines jl on jl.entry_id = e.id
           where e.tenant_id = p_tenant and jl.tenant_id = p_tenant and jl.account_id = v_acc and e.entry_date > p_today
           group by e.id having sum(jl.debit - jl.credit) <> 0) z;
  c_fut := -c_fut; -- dated later, so the ledger today is short by their net

  if n_man > 0 then v_causes := v_causes || jsonb_build_object('code', 'manual_journals', 'count', n_man, 'effect', round(c_man, 2),
    'label', 'Manual journals posted to the stock account with no stock movement', 'examples', x_man); end if;
  if n_item > 0 then v_causes := v_causes || jsonb_build_object('code', 'item_value_changed', 'count', n_item, 'effect', round(c_item, 2),
    'label', 'Item stock value changed with no stock movement behind it', 'examples', x_item); end if;
  if n_inv > 0 then v_causes := v_causes || jsonb_build_object('code', 'invoice_cost_gap', 'count', n_inv, 'effect', round(c_inv, 2),
    'label', 'Invoices whose stock cost and cost-of-sales entry do not agree', 'examples', x_inv); end if;
  if n_bill > 0 then v_causes := v_causes || jsonb_build_object('code', 'bill_gap', 'count', n_bill, 'effect', round(c_bill, 2),
    'label', 'Bills whose received stock cost and stock account entry do not agree', 'examples', x_bill); end if;
  if n_fut > 0 then v_causes := v_causes || jsonb_build_object('code', 'future_dated', 'count', n_fut, 'effect', round(c_fut, 2),
    'label', 'Stock account entries dated after today', 'examples', '[]'::jsonb); end if;

  v_unx := round(v_diff - (c_man + c_item + c_inv + c_bill + c_fut), 2);
  -- a gap in the movement log alone can show as two causes that cancel out; when the totals agree there is nothing to explain
  if abs(v_diff) < 0.5 then v_causes := '[]'::jsonb; end if;

  v_sentence := case when abs(v_diff) < 0.5
    then format('Stock on hand (%s %s) agrees with the stock account in the ledger.', v_cur, to_char(round(r_val), 'FM999,999,999,990'))
    else format('The ledger stock account shows %s %s but the stock on hand is worth %s %s, a difference of %s %s.',
      v_cur, to_char(round(l_val), 'FM999,999,999,990'), v_cur, to_char(round(r_val), 'FM999,999,999,990'),
      v_cur, to_char(round(v_diff), 'FM999,999,999,990')) end;

  return jsonb_build_object('currency', v_cur, 'as_of', p_today, 'has_stock', true, 'items', v_items,
    'account', (select a.code || ' ' || a.name from accounting.accounts a where a.id = v_acc),
    'register', round(r_val, 2), 'ledger', round(l_val, 2), 'difference', v_diff, 'differs', abs(v_diff) >= 0.5,
    'causes', v_causes, 'not_explained', case when abs(v_diff) >= 0.5 then v_unx end, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.stock_ledger_value(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.svl7170_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a month when stock and the ledger disagree.
create or replace function analytics.svl7170_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner' and exists (select 1 from inventory.items i where i.tenant_id = m.tenant_id)
  loop
    begin
      g := analytics.svl7170_build(t.tenant_id, current_date);
      if coalesce((g->>'differs')::boolean, false) then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Stock value and ledger do not agree', g->>'sentence',
               '/dashboard/accounting/close#stock-ledger', 'stock-ledger:' || v_key, 'insights'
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

revoke all on function analytics.svl7170_balance(uuid, uuid, date, date), analytics.svl7170_build(uuid, date),
  analytics.svl7170_notify_all() from public, anon, authenticated;
revoke all on function analytics.stock_ledger_value(uuid) from public, anon;
grant execute on function analytics.stock_ledger_value(uuid) to authenticated;

select cron.schedule('stock-ledger-daily', '21 14 * * *', 'select analytics.svl7170_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'stock-ledger-daily');
