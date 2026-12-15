-- 6580 After-Hours Activity Watch.
--
-- Voids, refunds, discounts and manual postings are the actions that hide money problems, and the time they are made is the
-- cheapest clue: a refund at 02:10 on a day the shop is shut is worth a look. This lists, by person, the sensitive actions
-- made outside opening hours or on days off, over the last 30 days (7 to 90 allowed).
--
-- What counts as an action (every one is a real record with a person and a time; nothing is guessed):
--   void      an invoice changed to void            accounting.audit_log (who, when), amount from accounting.invoices
--   refund    money refunded on an order            commerce.refunds (created_by, created_at, amount)
--   discount  a manual discount on an order         commerce.orders discount > 0 with no discount code (created_by, created_at).
--                                                   Code discounts are rules, not choices, so they are left out.
--   posting   a manual journal entry                accounting.audit_log insert on journal_entries joined to
--                                                   accounting.journal_entries with source_type 'manual'; amount = total debits.
--                                                   Entries the system posts itself (invoices, payments, accruals) are left out.
-- Opening hours (there is no company-wide opening-hours setting, so the best existing source is used, and the card says which):
--   1. The staff working hours in the scheduler (scheduler.hours): for each weekday, from the earliest start to the latest end
--      across all staff. A weekday with no hours is a day off.
--   2. If the company has no scheduler hours: 07:00 to 21:00 on every day except the weekend of the home country
--      (core.country_packs.weekend through core.tenant_countries; Saturday and Sunday when unknown).
--   Either way 60 minutes of grace are allowed either side, and these days are days off: company closures in
--   scheduler.days_off (the ones with no person) and public holidays in hr.holidays.
--   Time zone: scheduler.settings.time_zone, otherwise UTC. If the company never set it, UTC may shift a shift's edge hours.
-- A person is listed when they made 3 or more actions outside hours in the window. "Look at this" is 3 to 7, "Urgent" is 8 or more,
-- or 3 or more when at least half of everything that person did of these kinds was outside hours (and at least 6 actions in all).
-- This is a pointer, not proof: the scheduler may be incomplete, and a night shift or a closing till is normal. Rules only, no AI.
-- Read only: no new tables. Owners, admins and accountants (analytics.ceo_role), like the CEO view.
-- Overlap: Discount Doctor (5710) and the Leak Detector rank discounts and refunds by amount per person; this one is about
-- WHEN they happen. The audit trail on Controls lists changes but does not separate the out-of-hours ones.

-- Time zone of the company
create or replace function analytics.aha_tz(p_tenant uuid)
returns text language sql stable security definer set search_path to '' as $$
  select coalesce((select z.name from scheduler.settings s join pg_catalog.pg_timezone_names z on z.name = s.time_zone
                    where s.tenant_id = p_tenant limit 1), 'UTC')
$$;

-- Opening window per weekday (0 = Sunday). A weekday without a row is a day off.
create or replace function analytics.aha_windows(p_tenant uuid)
returns table (dow int, open_t time, close_t time, basis text)
language sql stable security definer set search_path to '' as $$
  with weekend as (
    select coalesce((select array_agg(w % 7) from core.tenant_countries tc
                       join core.country_packs cp on cp.code = tc.country, unnest(cp.weekend) w
                      where tc.tenant_id = p_tenant and tc.is_home), array[6, 0]) d
  ), sched as (
    select h.weekday::int dow, min(h.start_time) o, max(h.end_time) c
      from scheduler.hours h where h.tenant_id = p_tenant group by h.weekday
  )
  select s.dow, s.o, s.c, 'staff schedule' from sched s
  union all
  select g, time '07:00', time '21:00', 'default hours' from generate_series(0, 6) g, weekend w
   where not exists (select 1 from sched) and g <> all (w.d)
$$;

-- Actions in a window, each with the local time and where it falls: 'in_hours', 'night' or 'day_off'
create or replace function analytics.aha_events(p_tenant uuid, p_from timestamptz, p_to timestamptz)
returns table (kind text, at timestamptz, user_id uuid, amount numeric, ref text, local_at timestamp, class text)
language sql stable security definer set search_path to '' as $$
  with ev as (
    -- voided invoices
    select 'void'::text kind, (a.created_at at time zone 'UTC') at, a.user_id, coalesce(i.base_amount, i.amount, 0) amount,
           coalesce(i.invoice_number, a.label) ref
      from accounting.audit_log a
      left join accounting.invoices i on i.tenant_id = p_tenant and i.id::text = a.row_id
     where a.tenant_id = p_tenant and a.schema_name = 'accounting' and a.table_name = 'invoices' and a.action = 'update'
       and a.changes->'status'->>'to' = 'void' and a.user_id is not null
       and (a.created_at at time zone 'UTC') >= p_from and (a.created_at at time zone 'UTC') <= p_to
    union all
    -- refunds
    select 'refund', r.created_at, r.created_by, r.amount, 'Order ' || o.number
      from commerce.refunds r join commerce.orders o on o.id = r.order_id
     where r.tenant_id = p_tenant and r.created_by is not null and r.created_at >= p_from and r.created_at <= p_to
    union all
    -- manual discounts (not from a discount code)
    select 'discount', o.created_at, o.created_by, o.discount, 'Order ' || o.number
      from commerce.orders o
     where o.tenant_id = p_tenant and o.created_by is not null and o.discount > 0 and o.discount_code_id is null
       and o.discount_code is null and o.created_at >= p_from and o.created_at <= p_to
    union all
    -- manual journal entries
    select 'posting', (a.created_at at time zone 'UTC'), a.user_id,
           coalesce((select sum(l.debit) from accounting.journal_lines l where l.tenant_id = p_tenant and l.entry_id = e.id), 0),
           'Journal ' || e.entry_number
      from accounting.audit_log a
      join accounting.journal_entries e on e.tenant_id = p_tenant and e.id::text = a.row_id and e.source_type = 'manual'
     where a.tenant_id = p_tenant and a.schema_name = 'accounting' and a.table_name = 'journal_entries' and a.action = 'insert'
       and a.user_id is not null
       and (a.created_at at time zone 'UTC') >= p_from and (a.created_at at time zone 'UTC') <= p_to
  ), tz as (
    select analytics.aha_tz(p_tenant) z
  ), win as (
    select * from analytics.aha_windows(p_tenant)
  ), loc as (
    select ev.*, (ev.at at time zone (select z from tz)) la from ev
  ), closed as (
    select o.off_date d from scheduler.days_off o where o.tenant_id = p_tenant and o.user_id is null
    union
    select h.holiday_date from hr.holidays h where h.tenant_id = p_tenant
  )
  select l.kind, l.at, l.user_id, l.amount, l.ref, l.la,
         case
           when exists (select 1 from closed c where c.d = l.la::date) then 'day_off'
           when not exists (select 1 from win w where w.dow = extract(dow from l.la)::int) then 'day_off'
           when exists (select 1 from win w
                         where w.dow = extract(dow from l.la)::int
                           and l.la::time between w.open_t - interval '60 minutes' and w.close_t + interval '60 minutes') then 'in_hours'
           else 'night' end
    from loc l
$$;

-- The whole answer for one company. No role check: callers are after_hours_watch (checks) and the daily job.
create or replace function analytics.aha_build(p_tenant uuid, p_days int default 30, p_now timestamptz default now())
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 30), 7), 90);
  v_from timestamptz := p_now - make_interval(days => least(greatest(coalesce(p_days, 30), 7), 90));
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_basis text; v_tz text := analytics.aha_tz(p_tenant);
  v_tot int; v_out int; v_amt numeric; v_people jsonb; v_recent jsonb; v_flagged int; v_urgent int; v_sentence text;
begin
  select coalesce(max(basis), 'default hours') into v_basis from analytics.aha_windows(p_tenant);

  with ev as materialized (select * from analytics.aha_events(p_tenant, v_from, p_now)),
  nm as (
    select u.id uid, coalesce(nullif(btrim(coalesce(emp.first_name, '') || ' ' || coalesce(emp.last_name, '')), ''),
                              nullif(u.raw_user_meta_data->>'full_name', ''), u.email, 'Unknown') name
      from auth.users u
      left join hr.employees emp on emp.tenant_id = p_tenant and emp.user_id = u.id
     where u.id in (select distinct e.user_id from ev e)
  ),
  per as (
    select e.user_id, count(*) total,
           count(*) filter (where e.class <> 'in_hours') outside,
           count(*) filter (where e.class = 'night') nights,
           count(*) filter (where e.class = 'day_off') days_off,
           count(*) filter (where e.class <> 'in_hours' and e.kind = 'void') voids,
           count(*) filter (where e.class <> 'in_hours' and e.kind = 'refund') refunds,
           count(*) filter (where e.class <> 'in_hours' and e.kind = 'discount') discounts,
           count(*) filter (where e.class <> 'in_hours' and e.kind = 'posting') postings,
           coalesce(sum(e.amount) filter (where e.class <> 'in_hours'), 0) amount,
           max(e.local_at) filter (where e.class <> 'in_hours') last_at
      from ev e group by e.user_id
  ),
  flagged as (
    select p.*, case when p.outside >= 8 or (p.outside >= 3 and p.total >= 6 and p.outside * 2 >= p.total) then 'urgent' else 'look' end severity
      from per p where p.outside >= 3
  )
  select (select count(*) from ev), (select count(*) from ev where class <> 'in_hours'),
         (select coalesce(sum(amount), 0) from ev where class <> 'in_hours'),
         (select coalesce(jsonb_agg(jsonb_build_object(
            'user_id', f.user_id, 'name', coalesce(n.name, 'Unknown'),
            'outside', f.outside, 'total', f.total, 'share_pct', round(100.0 * f.outside / f.total),
            'nights', f.nights, 'days_off', f.days_off,
            'voids', f.voids, 'refunds', f.refunds, 'discounts', f.discounts, 'postings', f.postings,
            'amount', round(f.amount, 2), 'last_at', f.last_at, 'severity', f.severity)
            order by (f.severity = 'urgent') desc, f.outside desc, f.amount desc), '[]'::jsonb)
            from flagged f left join nm n on n.uid = f.user_id),
         (select count(*) from flagged), (select count(*) from flagged where severity = 'urgent'),
         -- the latest actions made outside hours by the listed people
         (select coalesce(jsonb_agg(q.r order by q.sort desc), '[]'::jsonb)
            from (select e.local_at sort, jsonb_build_object(
                         'kind', e.kind, 'ref', e.ref, 'amount', round(e.amount, 2), 'local_at', e.local_at, 'class', e.class,
                         'name', coalesce(n.name, 'Unknown')) r
                    from ev e left join nm n on n.uid = e.user_id
                   where e.class <> 'in_hours' and e.user_id in (select user_id from flagged)
                   order by e.local_at desc limit 10) q)
    into v_tot, v_out, v_amt, v_people, v_flagged, v_urgent, v_recent;

  v_sentence := case
    when v_tot = 0 then format('No voids, refunds, manual discounts or manual postings were recorded in the last %s days.', v_days)
    when v_flagged = 0 then format('%s of %s sensitive actions in the last %s days were outside opening hours or on days off. Nobody reached 3.', v_out, v_tot, v_days)
    else format('%s of %s sensitive actions in the last %s days were outside opening hours or on days off (%s %s). %s %s worth a look%s.',
                v_out, v_tot, v_days, to_char(v_amt, 'FM999,999,999,990'), v_cur, v_flagged,
                case when v_flagged = 1 then 'person is' else 'people are' end,
                case when v_urgent > 0 then ', ' || v_urgent || ' urgent' else '' end) end;

  return jsonb_build_object(
    'currency', v_cur, 'days', v_days, 'now', p_now, 'time_zone', v_tz, 'hours_basis', v_basis,
    'total_actions', v_tot, 'outside_actions', v_out, 'outside_amount', round(v_amt, 2),
    'flagged', v_flagged, 'urgent', v_urgent, 'people', v_people, 'recent', v_recent, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.after_hours_watch(p_tenant uuid, p_days int default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.aha_build(p_tenant, p_days, now());
end $$;

-- Daily: tell the owners once a week about each person with 3 or more out-of-hours actions in the last 7 days.
create or replace function analytics.aha_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; p jsonb; n int := 0; k int; v_week text := to_char(current_date, 'IYYY-"W"IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from accounting.audit_log l where l.tenant_id = m.tenant_id and l.created_at >= now() - interval '8 days')
         or exists (select 1 from commerce.refunds r where r.tenant_id = m.tenant_id and r.created_at >= now() - interval '8 days'))
  loop
    begin
      g := analytics.aha_build(t.tenant_id, 7, now());
      for p in select * from jsonb_array_elements(g->'people') loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               'After-hours activity: ' || (p->>'name'),
               format('%s sensitive actions outside opening hours or on days off in the last 7 days (%s voids, %s refunds, %s discounts, %s manual postings).',
                      p->>'outside', p->>'voids', p->>'refunds', p->>'discounts', p->>'postings'),
               '/dashboard/accounting/controls#after-hours', 'afterhours:' || (p->>'user_id') || ':' || v_week, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + case when k > 0 then 1 else 0 end;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.aha_tz(uuid), analytics.aha_windows(uuid),
  analytics.aha_events(uuid, timestamptz, timestamptz), analytics.aha_build(uuid, int, timestamptz),
  analytics.aha_notify_all() from public, anon, authenticated;
revoke all on function analytics.after_hours_watch(uuid, int) from public, anon;
grant execute on function analytics.after_hours_watch(uuid, int) to authenticated;

select cron.schedule('after-hours-watch-daily', '24 11 * * *', 'select analytics.aha_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'after-hours-watch-daily');
