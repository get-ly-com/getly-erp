-- 6220 Quote Follow-Up Timer.
--
-- A quote that is sent and then left alone mostly dies. This lists the sent quotes nobody has followed up within N days
-- (by number and customer), shows from the company's own history how the win rate changes with how fast the first
-- follow-up came, and gives a chase list for today with one tap to create the follow-up task.
--
-- Reused, nothing duplicated (no new tables):
--   crm.quotes                          the quote, its status, its deal / contact / company, valid-until, accepted_at
--   core.events 'quote.sent' (3010)     the moment the quote was sent (crm.quotes has no sent-at column; falls back to the
--                                       issue date when no event exists). Same source the quote lab (5750) uses for speed to send
--   crm.activities                      follow-up = a call, email, meeting or task that was DONE after the quote was sent, linked
--                                       to the quote's deal, or its contact, or (when the quote has no contact) its company.
--                                       Notes do not count, and neither does an open task that is only planned
--   the one-tap task uses the existing CRM endpoint (POST /api/crm/activities), so it shows in Activities like any task
-- Not duplicated: quote lab 5750 answers which answered quotes win by price, speed to SEND, margin, staff and customer type;
-- this answers what happens AFTER sending (days to first follow-up). Pipeline hygiene (6110) flags OPEN DEALS with no next
-- step; this is about quotes and names the quote and its customer. Quote margins (5352) is the margin of one quote.
--
-- Counting (same answered/open rules as the quote lab):
--   open      status sent, not invoiced, valid-until empty or today or later
--   won       status accepted, or invoiced and not declined       lost   declined, or sent and past valid-until
--   Chase list: open quotes sent N or more days ago (N = 1 to 30, default 3) with no follow-up since they were sent. An open
--   follow-up task on the same deal / contact / company shows as "task planned" (the one-tap button is not offered again).
--   Order: quotes expiring within 3 days first, then by value.
-- History (default last 365 days, answered quotes only), by days from sending to the first follow-up:
--   within 1 day, 2 to 3 days, 4 to 7 days, over 7 days, never followed up. A follow-up after the answer does not count
--   (for a won quote only follow-ups up to the acceptance, for an expired one only up to its valid-until date).
--   Quotes answered within a day of being sent are left out (the customer answered before anyone could chase) and counted.
--   Fewer than 10 answered quotes = no verdict. A sentence is shown when two buckets with 5+ answered quotes each differ by
--   15+ points. It shows a link, not proof that chasing causes wins. Rules only, no AI.
-- Owners, admins and accountants (analytics.ceo_role). Daily job 09:34 UTC tells owners once a day which quotes passed
-- the 3 day mark that day.

-- One row per sent quote in the window, with its first follow-up and any planned task
create or replace function analytics.qc_rows(p_tenant uuid, p_from date, p_today date)
returns table (quote_id uuid, quote_number text, oc text, how text, sent_on date, total numeric, valid_until date,
               deal_id uuid, contact_id uuid, company_id uuid, cust text, staff uuid,
               first_fu timestamp, answered_on date, planned_due date, planned boolean)
language sql stable security definer set search_path to '' as $$
  with q as (
    select x.*, case
        when x.status = 'accepted' or (x.invoice_id is not null and x.status <> 'declined') then 'won'
        when x.status = 'declined' then 'lost'
        when x.status = 'sent' and x.invoice_id is null and x.valid_until is not null and x.valid_until < p_today then 'lost'
        when x.status = 'sent' and x.invoice_id is null then 'open'
      end oc
    from crm.quotes x
    where x.tenant_id = p_tenant and x.status <> 'draft' and x.issue_date between p_from and p_today
  ), s as (
    select q.*, coalesce((select (min(e.occurred_at) at time zone current_setting('TimeZone'))
                            from core.events e where e.tenant_id = p_tenant and e.entity_id = q.id and e.event_type = 'quote.sent'),
                         q.issue_date::timestamp) sent_ts,
           case when q.oc = 'won' then q.accepted_at
                when q.oc = 'lost' and q.status = 'sent' then (q.valid_until + 1)::timestamp end cap_ts
    from q where q.oc is not null
  )
  select s.id, s.quote_number, s.oc,
    case when s.oc = 'lost' then case when s.status = 'declined' then 'declined' else 'expired' end end,
    s.sent_ts::date, s.total, s.valid_until, s.deal_id, s.contact_id, s.company_id,
    coalesce(co.name, ct.name, 'No customer recorded'), s.created_by,
    f.first_fu,
    case when s.oc = 'won' then s.accepted_at::date when s.oc = 'lost' and s.status = 'declined' then s.updated_at::date end,
    pl.due_on, pl.n > 0
  from s
  left join crm.companies co on co.id = s.company_id and co.tenant_id = p_tenant
  left join crm.contacts ct on ct.id = s.contact_id and ct.tenant_id = p_tenant
  left join lateral (
    select min(a.done_at) first_fu from crm.activities a
     where a.tenant_id = p_tenant and a.kind <> 'note' and a.done_at is not null and a.done_at >= s.sent_ts
       and (s.cap_ts is null or a.done_at <= s.cap_ts)
       and ((s.deal_id is not null and a.deal_id = s.deal_id)
         or (s.contact_id is not null and a.contact_id = s.contact_id)
         or (s.contact_id is null and s.company_id is not null and a.company_id = s.company_id))) f on true
  left join lateral (
    select min(a.due_on) due_on, count(*) n from crm.activities a
     where s.oc = 'open' and a.tenant_id = p_tenant and a.kind <> 'note' and a.done_at is null
       and ((s.deal_id is not null and a.deal_id = s.deal_id)
         or (s.contact_id is not null and a.contact_id = s.contact_id)
         or (s.contact_id is null and s.company_id is not null and a.company_id = s.company_id))) pl on true
$$;

-- The rows as a table again (they travel as jsonb so the build function can stay read-only)
create or replace function analytics.qc_w(p_all jsonb)
returns table (quote_id uuid, quote_number text, oc text, how text, sent_on date, total numeric, valid_until date,
               deal_id uuid, contact_id uuid, company_id uuid, cust text, staff uuid,
               first_fu timestamp, answered_on date, planned_due date, planned boolean)
language sql immutable set search_path to '' as $$
  select * from jsonb_to_recordset(p_all) as w(quote_id uuid, quote_number text, oc text, how text, sent_on date, total numeric,
    valid_until date, deal_id uuid, contact_id uuid, company_id uuid, cust text, staff uuid, first_fu timestamp,
    answered_on date, planned_due date, planned boolean)
$$;

-- The whole answer for one company. No role check: callers are quote_chase (checks) and the daily job.
create or replace function analytics.qc_build(p_tenant uuid, p_today date default current_date, p_n int default 3,
                                              p_days int default 365)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_n int := least(greatest(coalesce(p_n, 3), 1), 30);
  v_days int := least(greatest(coalesce(p_days, 365), 90), 730);
  v_all jsonb; v_hist jsonb; v_chase jsonb; v_bands jsonb; v_insights jsonb;
  v_open int; v_open_value numeric; v_late int; v_late_value numeric; v_planned int; v_won int; v_lost int; v_skipped int;
  v_med numeric; v_status text; v_cw record; v_nw record;
begin
  select coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) into v_all
    from analytics.qc_rows(p_tenant, p_today - v_days, p_today) r;

  -- open quotes
  select count(*), coalesce(round(sum(total), 2), 0),
         count(*) filter (where p_today - sent_on >= v_n and first_fu is null),
         coalesce(round(sum(total) filter (where p_today - sent_on >= v_n and first_fu is null), 2), 0),
         count(*) filter (where p_today - sent_on >= v_n and first_fu is null and planned)
    into v_open, v_open_value, v_late, v_late_value, v_planned
    from analytics.qc_w(v_all) where oc = 'open';

  select coalesce(jsonb_agg(jsonb_build_object(
      'quote_id', z.quote_id, 'quote_number', z.quote_number, 'customer', z.cust, 'total', z.total, 'sent_on', z.sent_on,
      'days_since_sent', p_today - z.sent_on, 'valid_until', z.valid_until,
      'expires_in_days', case when z.valid_until is not null then z.valid_until - p_today end,
      'deal_id', z.deal_id, 'contact_id', z.contact_id, 'company_id', z.company_id,
      'planned', z.planned, 'planned_due', z.planned_due, 'sent_by', u.email)
      order by z.urgent desc, z.total desc, z.sent_on, z.quote_id), '[]'::jsonb) into v_chase
    from (select w.*, (w.valid_until is not null and w.valid_until <= p_today + 3) urgent
            from analytics.qc_w(v_all) w
           where w.oc = 'open' and p_today - w.sent_on >= v_n and w.first_fu is null
           order by (w.valid_until is not null and w.valid_until <= p_today + 3) desc, w.total desc, w.sent_on, w.quote_id
           limit 30) z
    left join auth.users u on u.id = z.staff;

  -- history: answered quotes, minus those answered within a day of being sent
  select count(*) into v_skipped from analytics.qc_w(v_all)
   where oc in ('won', 'lost') and answered_on is not null and answered_on - sent_on < 1;
  select count(*) filter (where oc = 'won'), count(*) filter (where oc = 'lost') into v_won, v_lost
    from analytics.qc_w(v_all) where oc in ('won', 'lost') and not (answered_on is not null and answered_on - sent_on < 1);
  v_status := case when v_won + v_lost >= 10 then 'ok' else 'not_enough' end;

  select percentile_cont(0.5) within group (order by first_fu::date - sent_on) into v_med
    from analytics.qc_w(v_all) where oc in ('won', 'lost') and first_fu is not null
     and not (answered_on is not null and answered_on - sent_on < 1);

  if v_status = 'ok' then
    select coalesce(jsonb_agg(jsonb_build_object('label', b.label, 'won', b.won, 'lost', b.lost, 'answered', b.won + b.lost,
        'win_rate', round(100.0 * b.won / (b.won + b.lost), 1), 'won_value', b.won_value) order by b.ord), '[]'::jsonb)
      into v_bands
      from (select z.ord, z.label, count(*) filter (where z.oc = 'won') won, count(*) filter (where z.oc = 'lost') lost,
                   coalesce(round(sum(z.total) filter (where z.oc = 'won'), 2), 0) won_value
              from (select w.oc, w.total,
                           case when w.first_fu is null then 5 when w.first_fu::date - w.sent_on <= 1 then 1
                                when w.first_fu::date - w.sent_on <= 3 then 2 when w.first_fu::date - w.sent_on <= 7 then 3 else 4 end ord,
                           case when w.first_fu is null then 'Never followed up'
                                when w.first_fu::date - w.sent_on <= 1 then 'Within 1 day'
                                when w.first_fu::date - w.sent_on <= 3 then '2 to 3 days'
                                when w.first_fu::date - w.sent_on <= 7 then '4 to 7 days' else 'Over 7 days' end label
                      from analytics.qc_w(v_all) w
                     where w.oc in ('won', 'lost') and not (w.answered_on is not null and w.answered_on - w.sent_on < 1)) z
             group by z.ord, z.label) b;

    -- followed up at all vs never
    select count(*) filter (where oc = 'won') w, count(*) filter (where oc = 'lost') l into v_cw
      from analytics.qc_w(v_all) where oc in ('won', 'lost') and first_fu is not null
       and not (answered_on is not null and answered_on - sent_on < 1);
    select count(*) filter (where oc = 'won') w, count(*) filter (where oc = 'lost') l into v_nw
      from analytics.qc_w(v_all) where oc in ('won', 'lost') and first_fu is null
       and not (answered_on is not null and answered_on - sent_on < 1);

    select coalesce(jsonb_agg(i.s order by i.ord), '[]'::jsonb) into v_insights
      from (
        select 1 ord, format('Quotes that got a follow-up won %s%% (%s answered); quotes never followed up won %s%% (%s answered). This is a link in your own history, not proof that chasing causes wins.',
                 round(100.0 * v_cw.w / (v_cw.w + v_cw.l)), v_cw.w + v_cw.l, round(100.0 * v_nw.w / (v_nw.w + v_nw.l)), v_nw.w + v_nw.l) s
         where v_cw.w + v_cw.l >= 5 and v_nw.w + v_nw.l >= 5
           and abs(100.0 * v_cw.w / (v_cw.w + v_cw.l) - 100.0 * v_nw.w / (v_nw.w + v_nw.l)) >= 15
        union all
        select 2, format('Among quotes that were followed up, "%s" won %s%% (%s answered) and "%s" won %s%% (%s answered).',
                 d.best_label, round(d.best_rate), d.best_n, d.worst_label, round(d.worst_rate), d.worst_n)
          from (select (array_agg(b->>'label' order by (b->>'win_rate')::numeric desc, b->>'label'))[1] best_label,
                       max((b->>'win_rate')::numeric) best_rate,
                       (array_agg(b->>'answered' order by (b->>'win_rate')::numeric desc, b->>'label'))[1] best_n,
                       (array_agg(b->>'label' order by (b->>'win_rate')::numeric asc, b->>'label'))[1] worst_label,
                       min((b->>'win_rate')::numeric) worst_rate,
                       (array_agg(b->>'answered' order by (b->>'win_rate')::numeric asc, b->>'label'))[1] worst_n
                  from jsonb_array_elements(v_bands) b
                 where b->>'label' <> 'Never followed up' and (b->>'answered')::int >= 5
                having count(*) >= 2 and max((b->>'win_rate')::numeric) - min((b->>'win_rate')::numeric) >= 15) d
      ) i;
  else
    v_bands := '[]'::jsonb; v_insights := '[]'::jsonb;
  end if;

  return jsonb_build_object(
    'status', v_status, 'today', p_today, 'n_days', v_n, 'days', v_days,
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'open_quotes', v_open, 'open_value', v_open_value,
    'unchased', v_late, 'unchased_value', v_late_value, 'unchased_planned', v_planned,
    'chase', v_chase,
    'answered', v_won + v_lost, 'won', v_won, 'lost', v_lost, 'min_answered', 10,
    'skipped_fast', v_skipped,
    'median_days_to_first_follow_up', round(v_med, 1),
    'by_follow_up', v_bands, 'insights', v_insights);
end $$;

-- What the card calls
create or replace function analytics.quote_chase(p_tenant uuid, p_n int default 3)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.qc_build(p_tenant, current_date, p_n, 365);
end $$;

-- Daily: tell the owners once a day which quotes passed the 3 day mark today with no follow-up.
create or replace function analytics.quote_chase_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; k int; failed int := 0; v_names text; v_cnt int;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from crm.quotes q where q.tenant_id = m.tenant_id and q.status = 'sent' and q.invoice_id is null
                      and q.issue_date between current_date - 10 and current_date - 3)
  loop
    begin
      g := analytics.qc_build(t.tenant_id, current_date, 3, 90);
      select count(*), string_agg(c->>'quote_number' || ' (' || (c->>'customer') || ')', ', ')
        into v_cnt, v_names
        from (select c from jsonb_array_elements(g->'chase') c where (c->>'days_since_sent')::int = 3 limit 5) x(c);
      if v_cnt > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case when v_cnt = 1 then 'A quote has had no follow-up for 3 days' else v_cnt || ' quotes have had no follow-up for 3 days' end,
               left('Follow up today: ' || v_names, 2000),
               '/dashboard/crm/quotes#quote-chase', 'quotechase:' || to_char(current_date, 'YYYY-MM-DD'), 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end if;
    exception when others then
      failed := failed + 1;
      raise warning 'quote_chase_notify_all: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'quote_chase_notify_all: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.qc_rows(uuid, date, date), analytics.qc_w(jsonb), analytics.qc_build(uuid, date, int, int),
  analytics.quote_chase_notify_all() from public, anon, authenticated;
revoke all on function analytics.quote_chase(uuid, int) from public, anon;
grant execute on function analytics.quote_chase(uuid, int) to authenticated;

select cron.schedule('quote-chase-daily', '34 9 * * *', 'select analytics.quote_chase_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'quote-chase-daily');
