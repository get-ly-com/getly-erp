-- 6630 Manual journal watch.
--
-- Manual journals are the easiest way to move numbers by hand, so they are where a mistake or a push on the books usually
-- hides. This looks at the manual journals posted in the last 90 days (accounting.journal_entries with source_type 'manual';
-- every system-made entry, and reversals, are left out) and marks each one with plain, checkable reasons:
--   large         at least 5 times the company's median manual journal over the last 12 months (needs 10 or more to compare)
--   round         total of 1,000 or more that is an exact multiple of 1,000 (same rule as the anomaly scan, 112)
--   back_dated    dated in an earlier calendar month than the day it was posted; worse if that month was already closed
--   weekend       posted on a Saturday or Sunday (the day it was entered, from created_at)
--   cash_revenue  has a line on a cash account (accounts.is_cash) or on a revenue account
-- Each reason has a weight (large 2, back-dated 2 or 4 when the month was closed, round 1, weekend 1, cash/revenue 1).
-- A journal is listed when its weight is 2 or more, so a Saturday cash entry alone is not noise; 4 or more is "high".
-- Also shown: per person (who entered them, from the audit trail), how many manual journals, how many flagged.
-- Reuses: the anomaly scan (112) already scores weekend, odd hour, round and rare poster per journal and keeps a case list.
-- This does not replace it; it adds large, back-dated and cash/revenue, a per-user view and a daily heads-up, read only,
-- with no new tables. Rules only, no AI. Owners, admins and accountants (analytics.ceo_role).

-- The whole answer for one company. No role check: callers are manual_journal_watch (checks) and the daily job.
create or replace function analytics.mjw_scan(p_tenant uuid, p_today date default current_date, p_days int default 90)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_median numeric; v_hist int;
  v_from date := p_today - p_days + 1;
  v_manual int; v_flagged int; v_high int; v_amount numeric;
  v_entries jsonb; v_users jsonb; v_counts jsonb; v_sentence text;
begin
  -- the company's usual manual journal size over the last 12 months
  select percentile_cont(0.5) within group (order by s.total), count(*) into v_median, v_hist
    from (select coalesce(sum(l.debit), 0) total
            from accounting.journal_entries e
            join accounting.journal_lines l on l.entry_id = e.id
           where e.tenant_id = p_tenant and e.source_type = 'manual' and e.reversal_of is null
             and e.created_at::date > p_today - 365 and e.created_at::date <= p_today
           group by e.id) s;

  with r as materialized (
  select f.id, f.entry_number, f.entry_date, f.posted_on, f.memo, f.total, f.who, f.flags, f.reasons, f.score,
         case when f.score >= 4 then 'high' when f.score >= 2 then 'medium' else 'low' end as risk
    from (
      select x.*,
        array_remove(array[
          case when x.is_large then 'large' end, case when x.is_round then 'round' end,
          case when x.is_back then 'back_dated' end, case when x.is_weekend then 'weekend' end,
          case when x.is_cash or x.is_rev then 'cash_revenue' end], null) flags,
        array_remove(array[
          case when x.is_large then format('%s times the usual manual journal (usual: %s)',
            round(x.total / v_median, 1), to_char(v_median, 'FM999,999,999,990')) end,
          case when x.is_round then 'round amount' end,
          case when x.is_back then format('dated %s day%s before it was posted, in an earlier month%s',
            x.days_back, case when x.days_back = 1 then '' else 's' end,
            case when x.after_close then ' that was already closed' else '' end) end,
          case when x.is_weekend then 'posted on a ' || trim(to_char(x.created_at, 'Day')) end,
          case when x.is_cash and x.is_rev then 'touches both cash and revenue'
               when x.is_cash then 'moves cash' when x.is_rev then 'touches revenue' end], null) reasons,
        (case when x.is_large then 2 else 0 end + case when x.is_round then 1 else 0 end
          + case when x.is_back then case when x.after_close then 4 else 2 end else 0 end
          + case when x.is_weekend then 1 else 0 end + case when x.is_cash or x.is_rev then 1 else 0 end) score
      from (
        select e.id, e.entry_number, e.entry_date, e.created_at, e.created_at::date posted_on, e.memo, t.total,
          coalesce(po.user_email, 'Unknown') who,
          (v_hist >= 10 and v_median > 0 and t.total >= 5 * v_median) is_large,
          (t.total >= 1000 and mod(t.total, 1000) = 0) is_round,
          (date_trunc('month', e.entry_date) < date_trunc('month', e.created_at)) is_back,
          (e.created_at::date - e.entry_date) days_back,
          exists (select 1 from accounting.close_periods cp
                   where cp.tenant_id = p_tenant and cp.period_month = date_trunc('month', e.entry_date)::date
                     and cp.status = 'closed' and cp.closed_at is not null and e.created_at > cp.closed_at) after_close,
          (extract(isodow from e.created_at) in (6, 7)) is_weekend,
          coalesce(t.has_cash, false) is_cash, coalesce(t.has_rev, false) is_rev
          from accounting.journal_entries e
          cross join lateral (
            select coalesce(sum(l.debit), 0) total, bool_or(a.is_cash) has_cash, bool_or(a.type = 'revenue') has_rev
              from accounting.journal_lines l join accounting.accounts a on a.id = l.account_id
             where l.entry_id = e.id) t
          left join lateral (
            select a2.user_email from accounting.audit_log a2
             where a2.tenant_id = p_tenant and a2.table_name = 'journal_entries' and a2.action = 'insert'
               and a2.row_id = e.id::text order by a2.created_at limit 1) po on true
         where e.tenant_id = p_tenant and e.source_type = 'manual' and e.reversal_of is null
           and e.created_at is not null and e.created_at::date between v_from and p_today
      ) x
    ) f
  )
  select (select count(*) from r), (select count(*) from r where score >= 2), (select count(*) from r where score >= 4),
         (select coalesce(sum(total), 0) from r where score >= 2),
         (select coalesce(jsonb_agg(jsonb_build_object(
            'entry_id', q.id, 'number', q.entry_number, 'entry_date', q.entry_date, 'posted_on', q.posted_on,
            'user', q.who, 'total', round(q.total, 2), 'memo', left(q.memo, 80), 'flags', to_jsonb(q.flags),
            'reasons', to_jsonb(q.reasons), 'score', q.score, 'risk', q.risk) order by q.score desc, q.total desc), '[]'::jsonb)
            from (select * from r where score >= 2 order by score desc, total desc limit 15) q),
         (select coalesce(jsonb_agg(jsonb_build_object('user', u.who, 'manual', u.n, 'flagged', u.fl, 'high', u.hi,
            'flagged_amount', round(u.amt, 2)) order by u.fl desc, u.n desc), '[]'::jsonb)
            from (select who, count(*) n, count(*) filter (where score >= 2) fl, count(*) filter (where score >= 4) hi,
                         coalesce(sum(total) filter (where score >= 2), 0) amt
                    from r group by who order by 3 desc, 2 desc limit 8) u),
         (select jsonb_build_object(
            'large', count(*) filter (where 'large' = any (flags)), 'round', count(*) filter (where 'round' = any (flags)),
            'back_dated', count(*) filter (where 'back_dated' = any (flags)),
            'weekend', count(*) filter (where 'weekend' = any (flags)),
            'cash_revenue', count(*) filter (where 'cash_revenue' = any (flags))) from r)
    into v_manual, v_flagged, v_high, v_amount, v_entries, v_users, v_counts;

  v_sentence := case
    when v_manual = 0 then format('No manual journals were posted in the last %s days.', p_days)
    when v_flagged = 0 then format('%s manual journal%s posted in the last %s days and none stand out.', v_manual,
      case when v_manual = 1 then ' was' else 's were' end, p_days)
    else format('%s of %s manual journals posted in the last %s days need a look%s.', v_flagged, v_manual, p_days,
      case when v_high > 0 then format(', %s of them high risk', v_high) else '' end) end;

  return jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'today', p_today, 'days', p_days,
    'manual_count', v_manual, 'flagged_count', v_flagged, 'high_count', v_high, 'flagged_amount', round(v_amount, 2),
    'median_manual', case when v_hist >= 10 then round(v_median, 2) end, 'flag_counts', v_counts,
    'by_user', v_users, 'entries', v_entries, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.manual_journal_watch(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.mjw_scan(p_tenant, current_date, 90);
end $$;

-- Daily: tell the owners once a week when a high-risk manual journal was posted in the last 7 days.
create or replace function analytics.mjw_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW');
begin
  for t in
    select distinct o.tenant_id from public.tenant_members o
     where o.role = 'owner'
       and exists (select 1 from accounting.journal_entries e
                    where e.tenant_id = o.tenant_id and e.source_type = 'manual' and e.created_at >= current_date - 7)
  loop
    begin
      g := analytics.mjw_scan(t.tenant_id, current_date, 7);
      if (g->>'high_count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               format('%s high-risk manual journal%s this week', g->>'high_count', case when g->>'high_count' = '1' then '' else 's' end),
               g->>'sentence', '/dashboard/accounting/controls#manual-journals', 'mjw:high:' || v_key, 'insights'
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

revoke all on function analytics.mjw_scan(uuid, date, int), analytics.mjw_notify_all() from public, anon, authenticated;
revoke all on function analytics.manual_journal_watch(uuid) from public, anon;
grant execute on function analytics.manual_journal_watch(uuid) to authenticated;

select cron.schedule('manual-journal-watch-daily', '39 11 * * *', 'select analytics.mjw_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'manual-journal-watch-daily');
