-- 7340 Unposted documents.
--
-- Work that was started but never reached the ledger: draft invoices, draft bills and journals that should have posted,
-- left for 7 or more days. Until they post, sales, costs, VAT and what customers owe are all understated, and a draft
-- dated inside a locked month can no longer post into it.
--
-- The ledger has no draft journal status (journals post when saved), so, as in audit readiness (5990), an unposted
-- journal is a recurring journal that is overdue: its next run date (accounting.recurring_date, the same date the runner
-- run_recurring_journals uses) is 7+ days past, or its last run failed (last_problem).
--   invoices  accounting.invoices  status 'draft', created 7+ days ago
--   bills     accounting.bills     status 'draft', created 7+ days ago, with the latest bill approval state (ap_bill_approvals)
--   journals  accounting.recurring_journals, active, next run 7+ days overdue or failed on its last run
-- Each line says whether its date falls on or before the lock date (accounting.settings.lock_date, set by the close
-- checklist and self-closing books 5470), because then it cannot post into that month.
--
-- Reused, not rebuilt: the draft and failed-recurring rule from audit readiness 5990 (which only scores a count at 14 days;
-- this lists each document at 7 days), the lock date from 5470, the run date from the recurring runner. Self-closing books
-- (5470) only tells owners to "approve drafts"; this card is the list behind that line. Rules only, no AI.
-- Read only: no new tables, nothing is posted or changed. Owners, admins and accountants (analytics.ceo_role).
-- Daily job 15:12 UTC tells owners and accountants at most once a week while anything is unposted.

-- Every unposted document for one company. Internal: no role check.
create or replace function accounting.up7340_items(p_tenant uuid, p_today date default current_date, p_days int default 7)
returns table (kind text, id uuid, ref text, party text, doc_date date, days_old int, amount numeric, locked boolean,
               approval text, problem text, link text)
language sql stable security definer set search_path to '' as $$
  with s as (select max(st.lock_date) lock_date from accounting.settings st where st.tenant_id = p_tenant)
  select 'invoice', i.id, coalesce(nullif(btrim(i.invoice_number), ''), 'Draft invoice'),
         coalesce(c.name, i.customer_name), coalesce(i.invoice_date, i.created_at::date),
         (p_today - i.created_at::date)::int, round(coalesce(i.base_amount, i.amount), 2),
         coalesce(coalesce(i.invoice_date, i.created_at::date) <= s.lock_date, false), null::text, null::text,
         '/dashboard/accounting/invoice/' || i.id
    from accounting.invoices i
    left join accounting.customers c on c.id = i.customer_id and c.tenant_id = p_tenant
    cross join s
   where i.tenant_id = p_tenant and i.status = 'draft' and i.created_at::date <= p_today - p_days
  union all
  select 'bill', b.id, coalesce(nullif(btrim(b.bill_number), ''), nullif(btrim(b.vendor_ref), ''), 'Draft bill'),
         v.name, b.bill_date, (p_today - b.created_at::date)::int, round(coalesce(b.base_amount, b.amount), 2),
         coalesce(b.bill_date <= s.lock_date, false),
         (select a.status from accounting.ap_bill_approvals a where a.tenant_id = p_tenant and a.bill_id = b.id
           order by a.created_at desc limit 1),
         null::text, '/dashboard/accounting/bills'
    from accounting.bills b
    left join accounting.vendors v on v.id = b.vendor_id and v.tenant_id = p_tenant
    cross join s
   where b.tenant_id = p_tenant and b.status = 'draft' and b.created_at::date <= p_today - p_days
  union all
  select 'journal', r.id, r.name, null::text, x.due, (p_today - coalesce(x.due, r.last_run_on, r.start_date))::int,
         round((select coalesce(sum(coalesce(nullif(l->>'debit', '')::numeric, 0)), 0) from jsonb_array_elements(r.lines) l), 2),
         coalesce(x.due <= s.lock_date, false), null::text, r.last_problem, '/dashboard/accounting/recurring-journals'
    from accounting.recurring_journals r
    cross join s
    cross join lateral (select accounting.recurring_next(r.start_date, r.end_date, r.frequency, r.runs_done) due) x
   where r.tenant_id = p_tenant and r.is_active
     and (r.last_problem is not null or x.due <= p_today - p_days)
$$;

-- The summary the card shows. Internal: no role check.
create or replace function accounting.up7340_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v jsonb; t jsonb; v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
begin
  select coalesce(jsonb_agg(to_jsonb(q) order by q.locked desc, q.days_old desc), '[]'::jsonb) into v
    from (select * from accounting.up7340_items(p_tenant, p_today) limit 200) q;

  select jsonb_build_object(
      'count', count(*), 'amount', coalesce(sum(amount), 0),
      'invoices', count(*) filter (where kind = 'invoice'), 'invoice_amount', coalesce(sum(amount) filter (where kind = 'invoice'), 0),
      'bills', count(*) filter (where kind = 'bill'), 'bill_amount', coalesce(sum(amount) filter (where kind = 'bill'), 0),
      'journals', count(*) filter (where kind = 'journal'),
      'locked', count(*) filter (where locked), 'oldest_days', max(days_old),
      'over_30', count(*) filter (where days_old >= 30))
    into t from accounting.up7340_items(p_tenant, p_today);

  return jsonb_build_object('currency', v_cur, 'today', p_today, 'min_days', 7, 'totals', t, 'items', v,
    'sentence', case when (t->>'count')::int = 0 then 'Nothing has been left unposted for 7 days or more.'
      else format('%s document%s left unposted for 7+ days: %s invoice%s (%s of sales), %s bill%s (%s of costs), %s journal%s. Oldest %s days.%s',
        t->>'count', case when (t->>'count')::int = 1 then '' else 's' end,
        t->>'invoices', case when (t->>'invoices')::int = 1 then '' else 's' end, to_char((t->>'invoice_amount')::numeric, 'FM999,999,999,990'),
        t->>'bills', case when (t->>'bills')::int = 1 then '' else 's' end, to_char((t->>'bill_amount')::numeric, 'FM999,999,999,990'),
        t->>'journals', case when (t->>'journals')::int = 1 then '' else 's' end, t->>'oldest_days',
        case when (t->>'locked')::int > 0 then format(' %s %s dated in a locked month and cannot post there.', t->>'locked',
          case when (t->>'locked')::int = 1 then 'is' else 'are' end) else '' end) end);
end $$;

-- What the card calls
create or replace function accounting.up7340_unposted(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return accounting.up7340_build(p_tenant, current_date);
end $$;

-- Daily: tell owners and accountants at most once a week (ISO week) while anything is unposted.
create or replace function accounting.up7340_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := 'unposted:' || to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct i.tenant_id from accounting.invoices i where i.status = 'draft' and i.created_at::date <= current_date - 7
    union select distinct b.tenant_id from accounting.bills b where b.status = 'draft' and b.created_at::date <= current_date - 7
    union select distinct r.tenant_id from accounting.recurring_journals r where r.is_active
  loop
    begin
      g := accounting.up7340_build(t.tenant_id, current_date);
      if (g->'totals'->>'count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, (g->'totals'->>'count') || ' documents left unposted', g->>'sentence',
               '/dashboard/accounting/close#unposted', v_key, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role in ('owner', 'accountant')
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function accounting.up7340_items(uuid, date, int), accounting.up7340_build(uuid, date),
  accounting.up7340_notify_all() from public, anon, authenticated;
revoke all on function accounting.up7340_unposted(uuid) from public, anon;
grant execute on function accounting.up7340_unposted(uuid) to authenticated;

select cron.schedule('unposted-documents-daily', '12 15 * * *', 'select accounting.up7340_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'unposted-documents-daily');
