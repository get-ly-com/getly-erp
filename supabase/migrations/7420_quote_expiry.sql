-- 7420 Quote Expiry Follow-up.
--
-- Open quotes that run out in the next 7 days (3, 7 or 14) and that nobody has followed up since they were sent.
-- One list, soonest expiry first, with the customer, the value, how long since sending and whether a follow-up task is
-- already planned before the quote lapses. Plus last 90 days: how many quotes lapsed with no answer and no follow-up.
-- Report only: nothing is written except the daily owner notification.
--
-- Reused, nothing duplicated (no new tables):
--   crm.quotes                       status, valid_until, invoice_id, deal / contact / company, total
--   core.events 'quote.sent' (3010)  the moment the quote was sent (falls back to the issue date), same as the quote
--                                    lab (5750) and the quote follow-up timer (6220)
--   crm.activities                   follow-up rule copied from 6220 so both cards agree: a call, email, meeting or task
--                                    DONE after sending, on the quote's deal, or its contact, or (only when the quote has
--                                    no contact) its company. Notes and open tasks are not a follow-up. An open task due on
--                                    or before the expiry date shows as "task planned".
--   the one-tap task in the card uses the existing endpoint POST /api/crm/activities (as 6220 does)
-- Not duplicated: 6220 is "sent N days ago and not chased", ordered by age; this is "about to expire and not chased",
-- ordered by expiry, so a quote sent yesterday with a 3-day validity shows here and not in 6220. Win rate (6870),
-- quote lab (5750) and quote-to-cash (6490) look at answered quotes; this looks only at open ones. The quotes page stat
-- "Expiring within 7 days" counts them; this names them and says which have had no follow-up.
-- Rules only, no AI. Owners, admins and accountants (analytics.ceo_role). Daily job 15:36 UTC tells owners once a day.

-- One row per open quote expiring between p_today and p_today + p_days, with its follow-up state
create or replace function analytics.qx7420_rows(p_tenant uuid, p_today date, p_days int)
returns table (quote_id uuid, quote_number text, cust text, total numeric, sent_on date, valid_until date,
               deal_id uuid, contact_id uuid, company_id uuid, staff uuid,
               last_fu timestamp, planned boolean, planned_due date)
language sql stable security definer set search_path to '' as $$
  with q as (
    select x.*, coalesce((select (min(e.occurred_at) at time zone current_setting('TimeZone'))
                            from core.events e where e.tenant_id = p_tenant and e.entity_id = x.id and e.event_type = 'quote.sent'),
                         x.issue_date::timestamp) sent_ts
      from crm.quotes x
     where x.tenant_id = p_tenant and x.status = 'sent' and x.invoice_id is null
       and x.valid_until between p_today and p_today + p_days
  )
  select q.id, q.quote_number, coalesce(co.name, ct.name, 'No customer recorded'), q.total, q.sent_ts::date, q.valid_until,
         q.deal_id, q.contact_id, q.company_id, q.created_by, f.last_fu, coalesce(pl.n, 0) > 0, pl.due_on
    from q
    left join crm.companies co on co.id = q.company_id and co.tenant_id = p_tenant
    left join crm.contacts ct on ct.id = q.contact_id and ct.tenant_id = p_tenant
    left join lateral (
      select max(a.done_at) last_fu from crm.activities a
       where a.tenant_id = p_tenant and a.kind <> 'note' and a.done_at is not null and a.done_at >= q.sent_ts
         and ((q.deal_id is not null and a.deal_id = q.deal_id)
           or (q.contact_id is not null and a.contact_id = q.contact_id)
           or (q.contact_id is null and q.company_id is not null and a.company_id = q.company_id))) f on true
    left join lateral (
      select min(a.due_on) due_on, count(*) n from crm.activities a
       where a.tenant_id = p_tenant and a.kind <> 'note' and a.done_at is null
         and (a.due_on is null or a.due_on <= q.valid_until)
         and ((q.deal_id is not null and a.deal_id = q.deal_id)
           or (q.contact_id is not null and a.contact_id = q.contact_id)
           or (q.contact_id is null and q.company_id is not null and a.company_id = q.company_id))) pl on true
$$;

-- The whole answer for one company. No role check: callers are qx7420_expiring (checks) and the daily job.
create or replace function analytics.qx7420_build(p_tenant uuid, p_today date default current_date, p_days int default 7)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 7), 1), 30);
  v_rows jsonb; v_list jsonb;
  v_open int; v_open_value numeric; v_cold int; v_cold_value numeric; v_planned int;
  v_lapsed int; v_lapsed_value numeric; v_lapsed_cold int;
begin
  select coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) into v_rows from analytics.qx7420_rows(p_tenant, p_today, v_days) r;

  select count(*), coalesce(round(sum(w.total), 2), 0),
         count(*) filter (where w.last_fu is null), coalesce(round(sum(w.total) filter (where w.last_fu is null), 2), 0),
         count(*) filter (where w.last_fu is null and w.planned)
    into v_open, v_open_value, v_cold, v_cold_value, v_planned
    from jsonb_to_recordset(v_rows) w(total numeric, last_fu timestamp, planned boolean);

  select coalesce(jsonb_agg(jsonb_build_object(
      'quote_id', z.quote_id, 'quote_number', z.quote_number, 'customer', z.cust, 'total', z.total,
      'sent_on', z.sent_on, 'days_since_sent', p_today - z.sent_on, 'valid_until', z.valid_until,
      'expires_in_days', z.valid_until - p_today, 'deal_id', z.deal_id, 'contact_id', z.contact_id,
      'company_id', z.company_id, 'planned', z.planned, 'planned_due', z.planned_due, 'sent_by', u.email)
      order by z.valid_until, z.total desc, z.quote_id), '[]'::jsonb) into v_list
    from (select * from jsonb_to_recordset(v_rows) w(quote_id uuid, quote_number text, cust text, total numeric, sent_on date,
                   valid_until date, deal_id uuid, contact_id uuid, company_id uuid, staff uuid, last_fu timestamp,
                   planned boolean, planned_due date)
           where w.last_fu is null
           order by w.valid_until, w.total desc, w.quote_id limit 30) z
    left join auth.users u on u.id = z.staff;

  -- Last 90 days: sent quotes that ran out unanswered, and how many of them never got a follow-up
  select count(*), coalesce(round(sum(x.total), 2), 0),
         count(*) filter (where not exists (
           select 1 from crm.activities a
            where a.tenant_id = p_tenant and a.kind <> 'note' and a.done_at is not null
              and a.done_at >= x.issue_date::timestamp and a.done_at < (x.valid_until + 1)::timestamp
              and ((x.deal_id is not null and a.deal_id = x.deal_id)
                or (x.contact_id is not null and a.contact_id = x.contact_id)
                or (x.contact_id is null and x.company_id is not null and a.company_id = x.company_id))))
    into v_lapsed, v_lapsed_value, v_lapsed_cold
    from crm.quotes x
   where x.tenant_id = p_tenant and x.status = 'sent' and x.invoice_id is null
     and x.valid_until between p_today - 90 and p_today - 1;

  return jsonb_build_object(
    'today', p_today, 'days', v_days, 'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'expiring', v_open, 'expiring_value', v_open_value,
    'no_follow_up', v_cold, 'no_follow_up_value', v_cold_value, 'no_follow_up_planned', v_planned,
    'list', v_list,
    'lapsed_90', v_lapsed, 'lapsed_90_value', v_lapsed_value, 'lapsed_90_no_follow_up', v_lapsed_cold);
end $$;

-- What the card calls
create or replace function analytics.qx7420_expiring(p_tenant uuid, p_days int default 7)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.qx7420_build(p_tenant, current_date, p_days);
end $$;

-- Daily: tell owners once a day about open quotes expiring within 7 days with no follow-up and no task planned.
create or replace function analytics.qx7420_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; k int; failed int := 0; v_names text; v_cnt int;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from crm.quotes q where q.tenant_id = m.tenant_id and q.status = 'sent' and q.invoice_id is null
                      and q.valid_until between current_date and current_date + 7)
  loop
    begin
      g := analytics.qx7420_build(t.tenant_id, current_date, 7);
      select count(*), string_agg(c->>'quote_number' || ' (' || (c->>'customer') || ', ' ||
                                  case when (c->>'expires_in_days')::int = 0 then 'today'
                                       else 'in ' || (c->>'expires_in_days') || ' days' end || ')', ', ')
        into v_cnt, v_names
        from (select c from jsonb_array_elements(g->'list') c where not (c->>'planned')::boolean limit 5) x(c);
      if v_cnt > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case when v_cnt = 1 then 'A quote expires this week with no follow-up'
                    else v_cnt || '+ quotes expire this week with no follow-up' end,
               left('Follow up before they lapse: ' || v_names, 2000),
               '/dashboard/crm/quotes#quote-expiry', 'quoteexpiry:' || to_char(current_date, 'YYYY-MM-DD'), 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end if;
    exception when others then
      failed := failed + 1;
      raise warning 'qx7420_notify_all: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'qx7420_notify_all: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.qx7420_rows(uuid, date, int), analytics.qx7420_build(uuid, date, int),
  analytics.qx7420_notify_all() from public, anon, authenticated;
revoke all on function analytics.qx7420_expiring(uuid, int) from public, anon;
grant execute on function analytics.qx7420_expiring(uuid, int) to authenticated;

select cron.schedule('quote-expiry-daily', '36 15 * * *', 'select analytics.qx7420_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'quote-expiry-daily');
