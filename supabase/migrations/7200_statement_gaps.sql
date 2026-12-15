-- 7200 Statement Gaps.
--
-- Customers who owe overdue money but have not been sent a statement or reminder since it went overdue (or not in the
-- last 30 days). Report only: it reads existing logs and never changes a customer, an invoice or a setting.
--
-- Reuses, does not duplicate:
--   accounting.coll_open_items (1101)      open invoices, balance in base currency, days overdue, disputed flag
--   accounting.payment_promises (1101)     an open promise not yet due means "waiting", not a gap
--   accounting.followup_notes (041/1101)   statements, reminders, calls, visits and WhatsApp logged by Collections (coll_send, coll_log)
--   accounting.receipt_emails (910)        statement emails (kind 'statement', per customer) from the Statements page and coll_send
--   accounting.reminder_log (230)          automatic invoice reminder emails
--   accounting.reminder_whatsapp_log (230) automatic WhatsApp reminders
--   core.msg_outbox (1570), event 'autochase' (5300 Auto-chase ladder) reminder emails, SMS and WhatsApp per invoice
--   accounting.autochase_settings (5300)   to say whether the auto-chase ladder is switched on
-- Failed or skipped sends do not count as contact, and are reported as "attempts that failed".
-- Rules (no AI):
--   overdue   at least 7 days past due, not disputed, at least 1 in base currency
--   contacted a statement, reminder, call, visit or message logged since the oldest overdue invoice fell due,
--             and within the last 30 days. Internal notes, holds and promise bookkeeping do not count.
--   waiting   an open promise to pay dated today or later: left out
-- Anyone in the company may read it, like the Collections chase list (accounting.ar_is_member).

-- Every contact with a customer about money, from all the logs above (sent or queued only)
create or replace function accounting.sg7200_contacts(p_tenant uuid)
returns table (customer_id uuid, at timestamptz, channel text, ok boolean)
language sql stable security definer set search_path to '' as $$
  select n.customer_id, n.created_at::timestamptz, 'logged ' || n.action, true
    from accounting.followup_notes n
   where n.tenant_id = p_tenant
     and n.action in ('statement', 'email', 'whatsapp', 'call', 'visit', 'follow_up', 'promise')
  union all
  select e.customer_id, coalesce(e.sent_at, e.created_at), 'statement email', e.status <> 'failed'
    from accounting.receipt_emails e
   where e.tenant_id = p_tenant and e.kind = 'statement' and e.customer_id is not null
  union all
  select coalesce(r.customer_id, i.customer_id), coalesce(r.sent_at, r.created_at), 'reminder email', r.status <> 'failed'
    from accounting.reminder_log r
    left join accounting.invoices i on i.id = r.invoice_id and i.tenant_id = p_tenant
   where r.tenant_id = p_tenant
  union all
  select i.customer_id, w.created_at, 'reminder WhatsApp', true
    from accounting.reminder_whatsapp_log w
    join accounting.invoices i on i.id = w.invoice_id and i.tenant_id = p_tenant
   where w.tenant_id = p_tenant
  union all
  select i.customer_id, coalesce(m.sent_at, m.created_at), 'auto-chase ' || m.channel, m.status not in ('failed', 'skipped')
    from core.msg_outbox m
    join accounting.invoices i on i.id::text = m.source_id and i.tenant_id = p_tenant
   where m.tenant_id = p_tenant and m.event_key = 'autochase' and m.source_table = 'accounting.invoices'
$$;

-- One row per customer with an overdue balance and no contact since it went overdue (or in 30 days)
create or replace function accounting.sg7200_rows(p_tenant uuid, p_today date default current_date)
returns table (customer_id uuid, name text, email text, phone text, overdue numeric, invoices int, oldest_days int,
               overdue_since date, last_contact timestamptz, last_channel text, failed_attempts int, reason text)
language sql stable security definer set search_path to '' as $$
  with od as (
    select o.customer_id, sum(o.base_balance) amt, count(*)::int n, max(o.days) oldest, min(o.due_date) since
      from accounting.coll_open_items(p_tenant) o
     where not o.disputed and o.days >= 7
     group by o.customer_id
    having sum(o.base_balance) >= 1
  ),
  ct as (select * from accounting.sg7200_contacts(p_tenant)),
  last_ok as (
    select distinct on (c.customer_id) c.customer_id, c.at, c.channel
      from ct c where c.ok order by c.customer_id, c.at desc
  ),
  fails as (
    select c.customer_id, count(*)::int n from ct c join od on od.customer_id = c.customer_id
     where not c.ok and c.at::date >= od.since group by c.customer_id
  )
  select od.customer_id, cu.name, cu.email, cu.phone, round(od.amt, 2), od.n, od.oldest, od.since,
         l.at, l.channel, coalesce(f.n, 0),
         case when l.at is null then 'Never sent a statement or reminder'
              when l.at::date < od.since then 'Nothing sent since it went overdue'
              else format('Last contact %s days ago', p_today - l.at::date) end
    from od
    join accounting.customers cu on cu.id = od.customer_id and cu.tenant_id = p_tenant
    left join last_ok l on l.customer_id = od.customer_id
    left join fails f on f.customer_id = od.customer_id
   where (l.at is null or l.at::date < greatest(od.since, p_today - 30))
     and not exists (select 1 from accounting.payment_promises p
                      where p.tenant_id = p_tenant and p.customer_id = od.customer_id
                        and p.status = 'open' and p.promised_date >= p_today)
$$;

-- The whole answer for one company. No role check: callers are statement_gaps (checks) and the daily job.
create or replace function accounting.sg7200_build(p_tenant uuid, p_today date default current_date)
returns jsonb language sql stable security definer set search_path to '' as $$
  with r as (select * from accounting.sg7200_rows(p_tenant, p_today))
  select jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'customers', (select count(*) from r),
    'amount', coalesce((select sum(overdue) from r), 0),
    'never', (select count(*) from r where last_contact is null),
    'no_email', (select count(*) from r where coalesce(btrim(email), '') = ''),
    'autochase_on', coalesce((select s.enabled from accounting.autochase_settings s where s.tenant_id = p_tenant), false),
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
        'customer_id', customer_id, 'name', name, 'overdue', overdue, 'invoices', invoices, 'oldest_days', oldest_days,
        'overdue_since', overdue_since, 'last_contact', last_contact, 'last_channel', last_channel,
        'failed_attempts', failed_attempts, 'reason', reason,
        'has_email', coalesce(btrim(email), '') <> '', 'has_phone', coalesce(btrim(phone), '') <> '')
        order by overdue desc) from (select * from r order by overdue desc limit 50) x), '[]'::jsonb))
$$;

-- What the card calls
create or replace function accounting.statement_gaps(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if not accounting.ar_is_member(p_tenant) then raise exception 'Not found'; end if;
  return accounting.sg7200_build(p_tenant, current_date);
end $$;

-- Daily: tell owners once a week when overdue customers have had no statement or reminder.
create or replace function accounting.sg7200_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct i.tenant_id from accounting.invoices i
     where i.status in ('sent', 'partial') and i.customer_id is not null
       and coalesce(i.due_date, i.invoice_date) <= current_date - 7
       and i.base_amount - i.base_settled > 0.004
  loop
    begin
      g := accounting.sg7200_build(t.tenant_id, current_date);
      if (g->>'customers')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               format('%s overdue customer%s not sent a statement', g->>'customers', case when (g->>'customers')::int = 1 then '' else 's' end),
               format('%s %s overdue with no statement or reminder since it fell due. Send statements from Collections.',
                      g->>'currency', to_char((g->>'amount')::numeric, 'FM999,999,999,990.00')),
               '/dashboard/accounting/collections#statement-gaps', 'stmtgaps:' || v_key, 'insights'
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

revoke all on function accounting.sg7200_contacts(uuid), accounting.sg7200_rows(uuid, date),
  accounting.sg7200_build(uuid, date), accounting.sg7200_notify_all() from public, anon, authenticated;
revoke all on function accounting.statement_gaps(uuid) from public, anon;
grant execute on function accounting.statement_gaps(uuid) to authenticated;

select cron.schedule('statement-gaps-daily', '30 14 * * *', 'select accounting.sg7200_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'statement-gaps-daily');
