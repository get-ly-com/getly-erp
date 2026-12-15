-- 6920 Write-off Watch.
--
-- Money and stock leave the books without a sale in four ways, and each already leaves a trace with a person on it:
--   balance    an invoice balance written off (accounting.write_off_invoice: accounting.payments with is_write_off, not
--              voided). Who: the audit trail insert of that payment. "Small" = 10% of the invoice or less.
--   stock_out  stock taken off by hand (inventory.adjust_stock / consume_lot: a negative movement with a 'stock_adjustment'
--              ledger entry). Who: the audit trail insert of that ledger entry. Supplier returns are left out.
--   count      a stock count that found less than the books (movement with count_id). Who: inventory.counts.applied_by.
--   writedown  a net-realisable-value write-down (inventory.nrv_writedowns). Who: created_by.
-- Values are base currency: the payment's base_amount, and the cost the books took off stock at the time.
--
-- Over the last 90 days this adds up the total lost, compares it with the 90 days before, and per person marks plain,
-- checkable patterns:
--   small_habit   3 or more small balance write-offs (each 10% of its invoice or less)
--   month_end     3 or more write-offs in the last 3 days of a month, and at least half of that person's write-offs
--   no_reason     2 or more stock removals with no reason typed
--   concentrated  one person is 60% or more of the value, with 3 or more write-offs, when 2 or more people write off
-- And per customer / item: a customer with 2 or more balances written off, an item written off 3 or more times.
-- Flags are a reason to look, not proof.
--
-- Overlap and reuse: the stock rows use the same filters as the waste and shrink tracker (5770, build/shrink-tracker),
-- which shows losses by item, cause and month; this adds balances and the "who and what pattern" view and does not repeat
-- the cause breakdown. The leak detector (5332) shows count shortages per staff member next to till events; bad debt
-- provision (6500) reads write-off history to set loss rates; manual journal watch (6630) covers manual journals only
-- (write-offs post as 'payment' and 'stock_adjustment' entries, so nothing is counted twice there). The audit trail lookup
-- is the same one 6630 uses. Rules only, no AI. Read only, no new tables. Owners, admins and accountants (analytics.ceo_role).

-- Every write-off in a date range, one row per event (amount positive = lost)
create or replace function analytics.wo6920_events(p_tenant uuid, p_from date, p_to date)
returns table (kind text, d date, amount numeric, who text, ref text, party text, party_id uuid, reason text,
               small boolean, month_end boolean)
language sql stable security definer set search_path to '' as $$
  select x.kind, x.d, x.amount, coalesce(nullif(x.who, ''), 'Unknown'), x.ref, x.party, x.party_id, x.reason, x.small,
         x.d >= ((date_trunc('month', x.d) + interval '1 month')::date - 3)
  from (
    -- invoice balances written off
    select 'balance'::text kind, p.payment_date d, abs(coalesce(p.base_amount, p.amount)) amount, au.user_email who,
           i.invoice_number ref, coalesce(nullif(i.customer_name, ''), 'Unnamed customer') party, i.customer_id party_id,
           nullif(btrim(regexp_replace(coalesce(p.reference, ''), '^Written off:\s*', '')), '') reason,
           (coalesce(i.base_amount, i.amount) > 0
             and abs(coalesce(p.base_amount, p.amount)) <= 0.10 * coalesce(i.base_amount, i.amount)) small
      from accounting.payments p
      join accounting.invoices i on i.id = p.invoice_id and i.tenant_id = p_tenant
      left join lateral (
        select a2.user_email from accounting.audit_log a2
         where a2.tenant_id = p_tenant and a2.table_name = 'payments' and a2.action = 'insert' and a2.row_id = p.id::text
         order by a2.created_at limit 1) au on true
     where p.tenant_id = p_tenant and p.is_write_off and p.voided_at is null and p.payment_date between p_from and p_to
    union all
    -- stock taken off by hand (same filter as the shrink tracker, 5770)
    select 'stock_out', m.created_at::date, -m.cost, au.user_email, it.name, it.name, it.id,
           nullif(btrim(coalesce(m.reason, '')), ''), false
      from inventory.movements m
      join accounting.journal_entries e on e.tenant_id = p_tenant and e.source_type = 'stock_adjustment' and e.source_id = m.id
      join inventory.items it on it.id = m.item_id and it.tenant_id = p_tenant
      left join lateral (
        select a2.user_email from accounting.audit_log a2
         where a2.tenant_id = p_tenant and a2.table_name = 'journal_entries' and a2.action = 'insert' and a2.row_id = e.id::text
         order by a2.created_at limit 1) au on true
     where m.tenant_id = p_tenant and m.created_at::date between p_from and p_to
       and m.count_id is null and m.invoice_id is null and m.bill_id is null and m.transfer_id is null
       and m.change < 0 and m.cost < 0 and coalesce(m.reason, '') not ilike 'Return to supplier%'
    union all
    -- stock counts that found less than the books
    select 'count', m.created_at::date, -m.cost, u.email::text, it.name, it.name, it.id, 'Count ' || c.number, false
      from inventory.movements m
      join inventory.counts c on c.id = m.count_id and c.tenant_id = p_tenant
      join inventory.items it on it.id = m.item_id and it.tenant_id = p_tenant
      left join auth.users u on u.id = c.applied_by
     where m.tenant_id = p_tenant and m.created_at::date between p_from and p_to
       and m.invoice_id is null and m.bill_id is null and m.transfer_id is null and m.change < 0 and m.cost < 0
    union all
    -- value write-downs
    select 'writedown', w.review_date, w.amount, u.email::text, it.name, it.name, it.id, nullif(btrim(w.reason), ''), false
      from inventory.nrv_writedowns w
      join inventory.items it on it.id = w.item_id and it.tenant_id = p_tenant
      left join auth.users u on u.id = w.created_by
     where w.tenant_id = p_tenant and w.review_date between p_from and p_to and w.amount > 0
  ) x
  where x.amount > 0
$$;

-- The whole answer for one company. No role check: callers are write_off_watch (checks) and the daily job.
create or replace function analytics.wo6920_build(p_tenant uuid, p_today date default current_date, p_days int default 90)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 90), 30), 365);
  v_from date := p_today - v_days + 1;
  v_prev_from date := p_today - 2 * v_days + 1;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_total numeric; v_bal numeric; v_stock numeric; v_n int; v_bal_n int; v_small_n int; v_prev numeric; v_people int;
  v_users jsonb; v_customers jsonb; v_items jsonb; v_top jsonb; v_flagged int; v_sentence text; v_ev jsonb;
begin
  -- read the events once; every summary below reads this list
  select coalesce(jsonb_agg(to_jsonb(e)), '[]'::jsonb) into v_ev from analytics.wo6920_events(p_tenant, v_from, p_today) e;

  select coalesce(sum(amount), 0), coalesce(sum(amount) filter (where kind = 'balance'), 0),
         coalesce(sum(amount) filter (where kind <> 'balance'), 0), count(*),
         count(*) filter (where kind = 'balance'), count(*) filter (where small), count(distinct who)
    into v_total, v_bal, v_stock, v_n, v_bal_n, v_small_n, v_people
    from jsonb_to_recordset(v_ev) as ev(kind text, d date, amount numeric, who text, ref text, party text, party_id uuid, reason text, small boolean, month_end boolean);
  select coalesce(sum(amount), 0) into v_prev from analytics.wo6920_events(p_tenant, v_prev_from, v_from - 1);

  -- per person, with patterns
  select coalesce(jsonb_agg(jsonb_build_object(
           'user', u.who, 'count', u.n, 'total', round(u.total, 2), 'share_pct', u.share,
           'balances', u.bal_n, 'small', u.small_n, 'stock', u.stock_n, 'month_end', u.me_n, 'no_reason', u.nr_n,
           'flags', to_jsonb(u.flags)) order by cardinality(u.flags) desc, u.total desc), '[]'::jsonb),
         count(*) filter (where cardinality(u.flags) > 0)
    into v_users, v_flagged
    from (
      select s.*, array_remove(array[
          case when s.small_n >= 3 then 'small_habit' end,
          case when s.me_n >= 3 and s.me_n * 2 >= s.n then 'month_end' end,
          case when s.nr_n >= 2 then 'no_reason' end,
          case when v_people >= 2 and s.n >= 3 and v_total > 0 and s.total >= 0.6 * v_total then 'concentrated' end
        ], null) flags
      from (
        select who, count(*)::int n, sum(amount) total,
               case when v_total > 0 then round(100 * sum(amount) / v_total, 1) end share,
               count(*) filter (where kind = 'balance')::int bal_n, count(*) filter (where small)::int small_n,
               count(*) filter (where kind <> 'balance')::int stock_n, count(*) filter (where month_end)::int me_n,
               count(*) filter (where kind = 'stock_out' and reason is null)::int nr_n
          from jsonb_to_recordset(v_ev) as ev(kind text, d date, amount numeric, who text, ref text, party text, party_id uuid, reason text, small boolean, month_end boolean) group by who
      ) s
      order by s.total desc limit 12
    ) u;

  -- customers with balances written off more than once
  select coalesce(jsonb_agg(jsonb_build_object('customer', c.party, 'count', c.n, 'total', round(c.total, 2)) order by c.total desc), '[]'::jsonb)
    into v_customers
    from (select party, count(*)::int n, sum(amount) total from jsonb_to_recordset(v_ev) as ev(kind text, d date, amount numeric, who text, ref text, party text, party_id uuid, reason text, small boolean, month_end boolean) where kind = 'balance'
           group by coalesce(party_id::text, party), party having count(*) >= 2 order by 3 desc limit 8) c;

  -- items written off again and again
  select coalesce(jsonb_agg(jsonb_build_object('item', t.party, 'count', t.n, 'total', round(t.total, 2)) order by t.total desc), '[]'::jsonb)
    into v_items
    from (select party, count(*)::int n, sum(amount) total from jsonb_to_recordset(v_ev) as ev(kind text, d date, amount numeric, who text, ref text, party text, party_id uuid, reason text, small boolean, month_end boolean) where kind <> 'balance'
           group by party_id, party having count(*) >= 3 order by 3 desc limit 8) t;

  -- largest single write-offs
  select coalesce(jsonb_agg(jsonb_build_object('kind', q.kind, 'on', q.d, 'amount', round(q.amount, 2), 'user', q.who,
           'ref', q.ref, 'party', q.party, 'reason', q.reason, 'small', q.small) order by q.amount desc), '[]'::jsonb)
    into v_top
    from (select * from jsonb_to_recordset(v_ev) as ev(kind text, d date, amount numeric, who text, ref text, party text, party_id uuid, reason text, small boolean, month_end boolean) order by amount desc limit 10) q;

  v_sentence := case when v_n = 0 then format('Nothing was written off in the last %s days.', v_days)
    else format('%s written off in the last %s days: %s in customer balances (%s, %s small) and %s in stock.',
           to_char(v_total, 'FM999,999,999,990'), v_days, to_char(v_bal, 'FM999,999,999,990'), v_bal_n, v_small_n,
           to_char(v_stock, 'FM999,999,999,990'))
      || case when v_prev > 0 then format(' The %s days before: %s.', v_days, to_char(v_prev, 'FM999,999,999,990')) else '' end
      || case when v_flagged > 0 then format(' %s %s a pattern worth a look.', v_flagged, case when v_flagged = 1 then 'person shows' else 'people show' end) else '' end
    end;

  return jsonb_build_object(
    'currency', v_cur, 'days', v_days, 'from', v_from, 'to', p_today,
    'total', round(v_total, 2), 'balances', round(v_bal, 2), 'stock', round(v_stock, 2),
    'count', v_n, 'balance_count', v_bal_n, 'small_count', v_small_n,
    'previous_total', round(v_prev, 2),
    'change_pct', case when v_prev > 0 then round(100 * (v_total - v_prev) / v_prev, 1) end,
    'flagged_people', v_flagged, 'by_user', v_users, 'repeat_customers', v_customers, 'repeat_items', v_items,
    'largest', v_top, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.write_off_watch(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.wo6920_build(p_tenant, current_date, 90);
end $$;

-- Daily at 13:06 UTC: tell the owners once a week when someone shows a write-off pattern and wrote something off in the last 7 days.
create or replace function analytics.wo6920_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct m2.tenant_id from public.tenant_members m2
     where m2.role = 'owner'
       and (exists (select 1 from accounting.payments p where p.tenant_id = m2.tenant_id and p.is_write_off
                     and p.voided_at is null and p.payment_date >= current_date - 6)
         or exists (select 1 from accounting.journal_entries e where e.tenant_id = m2.tenant_id
                     and e.source_type = 'stock_adjustment' and e.entry_date >= current_date - 6)
         or exists (select 1 from inventory.counts c where c.tenant_id = m2.tenant_id and c.applied_at >= current_date - 6)
         or exists (select 1 from inventory.nrv_writedowns w where w.tenant_id = m2.tenant_id and w.review_date >= current_date - 6))
  loop
    begin
      g := analytics.wo6920_build(t.tenant_id, current_date, 90);
      if (g->>'flagged_people')::int > 0
         and exists (select 1 from analytics.wo6920_events(t.tenant_id, current_date - 6, current_date)) then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Write-offs: ' || (g->>'flagged_people') || ' to look at', g->>'sentence',
               '/dashboard/accounting/controls#write-offs', 'writeoffs:' || v_key, 'insights'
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

revoke all on function analytics.wo6920_events(uuid, date, date), analytics.wo6920_build(uuid, date, int),
  analytics.wo6920_notify_all() from public, anon, authenticated;
revoke all on function analytics.write_off_watch(uuid) from public, anon;
grant execute on function analytics.write_off_watch(uuid) to authenticated;

select cron.schedule('write-off-watch-daily', '6 13 * * *', 'select analytics.wo6920_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'write-off-watch-daily');
