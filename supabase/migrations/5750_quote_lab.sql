-- 5750 Quote Win/Loss Lab.
--
-- The Quotes page shows what is waiting on the customer and the overall accept rate. It does not say WHICH quotes win.
-- This reads the quotes a company has already answered and shows the win rate by price band, how fast the quote was sent,
-- who sent it, how much margin it carried and whether the customer was new or returning, plus the reasons quotes were lost.
--
-- Reused, nothing duplicated (no new tables):
--   crm.quotes + crm._quote_lines (5352, 60-Second Quote)  the quote, its lines and each line's cost, so the margin is the
--                                                          same number the quote's own margin card shows
--   crm.quote_settings.target_margin_pct (5352)            the margin bands are drawn around the company's own target
--   core.events 'quote.sent' (3010)                        the moment a quote was sent. crm.quotes has no sent-at column,
--                                                          so the time to send is created_at -> first 'quote.sent' event
--   crm.deals.lost_reason                                  the only loss-reason field there is. Quotes carry no reason of
--                                                          their own, so a reason only shows when the quote hangs off a deal
--
-- How a quote is counted (issued in the window, answered only):
--   won      status accepted, or already turned into an invoice
--   lost     status declined, or sent and past its valid-until date with no answer ("expired")
--   not counted: drafts (never sent), and sent quotes still inside their validity (open, no answer yet)
-- Customer type: "returning" when the same company already had an accepted quote issued earlier, "new" when not, and
-- "no company" when the quote is not tied to a company.
-- Margin: profit over known cost, only when at least half the quote's value has a known cost (else the margin is a guess).
-- Insights are rules, no AI: a dimension gets a sentence when two of its bands each have 5+ answered quotes and their win
-- rates are 15 or more points apart. Fewer than 10 answered quotes in the window = no verdict.
-- Owners, admins and accountants only (analytics.ceo_role), because staff win rates are in there.

-- The answered quotes of one company, one row each
create or replace function analytics.ql_rows(p_tenant uuid, p_from date, p_today date, p_margin boolean)
returns table (quote_id uuid, outcome text, how text, issue_date date, total numeric, margin_pct numeric, staff uuid,
               cust text, hours_to_send numeric, days_to_win numeric, reason text)
language sql stable security definer set search_path to '' as $$
  with q as (
    select x.*, case
        when x.status = 'accepted' or (x.invoice_id is not null and x.status <> 'declined') then 'won'
        when x.status = 'declined' then 'lost'
        when x.status = 'sent' and x.valid_until is not null and x.valid_until < p_today then 'lost'
      end oc
    from crm.quotes x
    where x.tenant_id = p_tenant and x.issue_date between p_from and p_today
  )
  select q.id, q.oc,
    case when q.oc = 'lost' then case when q.status = 'declined' then 'declined' else 'expired' end end,
    q.issue_date, q.total,
    case when p_margin then m.margin end,
    q.created_by,
    case when q.company_id is null then 'no_company'
         when exists (select 1 from crm.quotes p
                       where p.tenant_id = p_tenant and p.company_id = q.company_id and p.id <> q.id
                         and p.status = 'accepted' and p.issue_date < q.issue_date) then 'returning'
         else 'new' end,
    case when s.sent_at >= q.created_at at time zone current_setting('TimeZone')
         then round(extract(epoch from s.sent_at - (q.created_at at time zone current_setting('TimeZone'))) / 3600, 1) end,
    case when q.oc = 'won' and q.accepted_at is not null and q.accepted_at::date >= q.issue_date
         then (q.accepted_at::date - q.issue_date) end,
    nullif(btrim(d.lost_reason), '')
  from q
  left join lateral (select min(e.occurred_at) sent_at from core.events e
                      where e.tenant_id = p_tenant and e.entity_id = q.id and e.event_type = 'quote.sent') s on true
  left join crm.deals d on d.id = q.deal_id and d.tenant_id = p_tenant and q.oc = 'lost'
  left join lateral (
    select case when sum(l.net) filter (where l.unit_cost is not null) >= 0.5 * nullif(sum(l.net), 0)
                 and sum(l.net) filter (where l.unit_cost is not null) > 0
                then round(sum(l.net - l.unit_cost * l.quantity) filter (where l.unit_cost is not null)
                           / sum(l.net) filter (where l.unit_cost is not null) * 100, 1) end margin
      from crm._quote_lines(p_tenant, q.id) l
     where p_margin and q.oc is not null) m on true
  where q.oc is not null
$$;

-- The answered quotes as a table again (the rows travel as jsonb so the function can stay read-only)
create or replace function analytics.ql_w(p_all jsonb)
returns table (quote_id uuid, outcome text, how text, issue_date date, total numeric, margin_pct numeric, staff uuid,
               cust text, hours_to_send numeric, days_to_win numeric, reason text)
language sql immutable set search_path to '' as $$
  select * from jsonb_to_recordset(p_all) as w(quote_id uuid, outcome text, how text, issue_date date, total numeric,
    margin_pct numeric, staff uuid, cust text, hours_to_send numeric, days_to_win numeric, reason text)
$$;

-- A group of rows -> one band per label: answered, won, lost, win rate
create or replace function analytics.ql_bands(p_rows jsonb)
returns jsonb language sql immutable set search_path to '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'label', b.label, 'won', b.won, 'lost', b.lost, 'answered', b.won + b.lost,
      'win_rate', round(100.0 * b.won / (b.won + b.lost), 1), 'won_value', b.won_value) order by b.ord), '[]'::jsonb)
  from (select x->>'label' label, min((x->>'ord')::int) ord,
               count(*) filter (where x->>'oc' = 'won') won, count(*) filter (where x->>'oc' = 'lost') lost,
               coalesce(round(sum((x->>'total')::numeric) filter (where x->>'oc' = 'won'), 2), 0) won_value
          from jsonb_array_elements(p_rows) x group by x->>'label') b
$$;

-- The whole answer for one company. No role check: callers are quote_lab (checks) and the weekly job.
create or replace function analytics.ql_build(p_tenant uuid, p_today date default current_date, p_days int default 365,
                                              p_margin boolean default true)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 365), 90), 730);
  v_from date := p_today - v_days;
  v_target numeric := coalesce((select s.target_margin_pct from crm.quote_settings s where s.tenant_id = p_tenant), 30);
  v_e1 numeric := round(v_target * 2 / 3); v_e2 numeric := round(v_target); v_e3 numeric := round(v_target * 4 / 3);
  v_p numeric[]; v_won int; v_lost int; v_declined int; v_expired int;
  v_rows jsonb; v_price jsonb; v_send jsonb; v_margin jsonb; v_staff jsonb; v_cust jsonb; v_reasons jsonb; v_tail jsonb;
  v_recent record; v_prev record; v_insights jsonb; v_open record; v_med numeric; v_lost_reasoned int; v_no_reason int;
  v_status text; v_all jsonb;
begin
  select coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) into v_all from analytics.ql_rows(p_tenant, v_from, p_today, p_margin) r;

  select count(*) filter (where outcome = 'won'), count(*) filter (where outcome = 'lost'),
         count(*) filter (where how = 'declined'), count(*) filter (where how = 'expired')
    into v_won, v_lost, v_declined, v_expired from analytics.ql_w(v_all);
  v_status := case when v_won + v_lost >= 10 then 'ok' else 'not_enough' end;

  select * into v_open from (
    select count(*) n, coalesce(round(sum(q.total), 2), 0) v from crm.quotes q
     where q.tenant_id = p_tenant and q.status = 'sent' and q.invoice_id is null
       and (q.valid_until is null or q.valid_until >= p_today)) o;
  select percentile_cont(0.5) within group (order by days_to_win) into v_med from analytics.ql_w(v_all) where days_to_win is not null;

  if v_status = 'not_enough' then
    return jsonb_build_object('status', v_status, 'days', v_days, 'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
      'min_answered', 10, 'answered', v_won + v_lost, 'won', v_won, 'lost', v_lost,
      'open_quotes', v_open.n, 'open_value', v_open.v, 'insights', '[]'::jsonb);
  end if;

  v_p := (select array[percentile_cont(0.25) within group (order by total), percentile_cont(0.5) within group (order by total),
                       percentile_cont(0.75) within group (order by total)] from analytics.ql_w(v_all));

  -- price bands: quartiles of this company's own answered quotes
  select analytics.ql_bands(coalesce(jsonb_agg(jsonb_build_object('oc', outcome, 'total', total, 'ord', k, 'label',
      case k when 1 then 'Up to ' || to_char(round(v_p[1]), 'FM999,999,999,990')
             when 2 then to_char(round(v_p[1]), 'FM999,999,999,990') || ' to ' || to_char(round(v_p[2]), 'FM999,999,999,990')
             when 3 then to_char(round(v_p[2]), 'FM999,999,999,990') || ' to ' || to_char(round(v_p[3]), 'FM999,999,999,990')
             else 'Over ' || to_char(round(v_p[3]), 'FM999,999,999,990') end)), '[]'::jsonb))
    into v_price
    from (select w.*, case when total <= v_p[1] then 1 when total <= v_p[2] then 2 when total <= v_p[3] then 3 else 4 end k
            from analytics.ql_w(v_all) w) z;

  -- speed to send (only quotes whose send time is known)
  select analytics.ql_bands(coalesce(jsonb_agg(jsonb_build_object('oc', outcome, 'total', total, 'ord', k, 'label',
      case k when 1 then 'Within 4 hours' when 2 then '4 to 24 hours' when 3 then '1 to 3 days' else 'Over 3 days' end)), '[]'::jsonb))
    into v_send
    from (select w.*, case when hours_to_send < 4 then 1 when hours_to_send < 24 then 2 when hours_to_send < 72 then 3 else 4 end k
            from analytics.ql_w(v_all) w where hours_to_send is not null) z;

  -- margin bands around the company's own target
  select analytics.ql_bands(coalesce(jsonb_agg(jsonb_build_object('oc', outcome, 'total', total, 'ord', k, 'label',
      case k when 1 then 'Under ' || v_e1 || '%' when 2 then v_e1 || ' to ' || v_e2 || '%'
             when 3 then v_e2 || ' to ' || v_e3 || '%' else v_e3 || '% and over' end)), '[]'::jsonb))
    into v_margin
    from (select w.*, case when margin_pct < v_e1 then 1 when margin_pct < v_e2 then 2 when margin_pct < v_e3 then 3 else 4 end k
            from analytics.ql_w(v_all) w where margin_pct is not null) z;

  -- who sent it: people with fewer than 3 answered quotes are folded into "Others"
  select analytics.ql_bands(coalesce(jsonb_agg(jsonb_build_object('oc', outcome, 'total', total, 'ord', ord, 'label', label)), '[]'::jsonb))
    into v_staff
    from (select z.outcome, z.total, case when z.n >= 3 then z.nm else 'Others (under 3 quotes each)' end label,
                 case when z.n >= 3 then 1 else 2 end ord
            from (select w.outcome, w.total, w.staff,
                         case when w.staff is null then 'Not recorded'
                              else coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), u.email, 'Unknown') end nm,
                         count(*) over (partition by w.staff) n
                    from analytics.ql_w(v_all) w left join auth.users u on u.id = w.staff) z) y;

  select analytics.ql_bands(coalesce(jsonb_agg(jsonb_build_object('oc', outcome, 'total', total,
      'ord', case cust when 'new' then 1 when 'returning' then 2 else 3 end,
      'label', case cust when 'new' then 'New customer' when 'returning' then 'Returning customer' else 'Not tied to a company' end)), '[]'::jsonb))
    into v_cust from analytics.ql_w(v_all);

  -- loss reasons from the deal, when there is one
  select count(*) filter (where reason is not null), count(*) filter (where reason is null)
    into v_lost_reasoned, v_no_reason from analytics.ql_w(v_all) where outcome = 'lost';
  select coalesce(jsonb_agg(jsonb_build_object('reason', r.reason, 'quotes', r.n, 'value', r.v) order by r.n desc, r.reason), '[]'::jsonb)
    into v_reasons
    from (select initcap(lower(left(reason, 80))) reason, count(*) n, round(sum(total), 2) v
            from analytics.ql_w(v_all) where outcome = 'lost' and reason is not null
           group by lower(left(reason, 80)) order by count(*) desc, lower(left(reason, 80)) limit 6) r;

  -- trend: last 90 days of quotes against the 90 before (quotes are only counted once answered)
  select count(*) filter (where outcome = 'won') w, count(*) filter (where outcome = 'lost') l into v_recent
    from analytics.ql_w(v_all) where issue_date > p_today - 90;
  select count(*) filter (where outcome = 'won') w, count(*) filter (where outcome = 'lost') l into v_prev
    from analytics.ql_w(v_all) where issue_date <= p_today - 90 and issue_date > p_today - 180;

  -- rule-based sentences: for each dimension, the best and worst band (5+ answered each) when 15+ points apart
  select coalesce(jsonb_agg(i.s order by i.gap desc), '[]'::jsonb) into v_insights
  from (
    select d.gap, format('By %s, "%s" wins %s%% of quotes (%s answered) and "%s" only %s%% (%s answered).',
             d.dim, d.best_label, round(d.best_rate), d.best_n, d.worst_label, round(d.worst_rate), d.worst_n) s
    from (
      select dd.dim,
             (array_agg(b->>'label' order by (b->>'win_rate')::numeric desc))[1] best_label,
             max((b->>'win_rate')::numeric) best_rate,
             (array_agg(b->>'answered' order by (b->>'win_rate')::numeric desc))[1] best_n,
             (array_agg(b->>'label' order by (b->>'win_rate')::numeric asc))[1] worst_label,
             min((b->>'win_rate')::numeric) worst_rate,
             (array_agg(b->>'answered' order by (b->>'win_rate')::numeric asc))[1] worst_n,
             max((b->>'win_rate')::numeric) - min((b->>'win_rate')::numeric) gap
        from (values ('price', v_price), ('speed to send', v_send), ('margin', v_margin), ('who sent it', v_staff), ('customer type', v_cust)) dd(dim, bands),
             lateral jsonb_array_elements(dd.bands) b
       where (b->>'answered')::int >= 5
       group by dd.dim having count(*) >= 2
    ) d where d.gap >= 15 order by d.gap desc limit 5
  ) i;

  return jsonb_build_object(
    'status', v_status, 'days', v_days, 'currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'today', p_today,
    'target_margin_pct', v_target,
    'answered', v_won + v_lost, 'won', v_won, 'lost', v_lost, 'declined', v_declined, 'expired', v_expired,
    'win_rate', round(100.0 * v_won / (v_won + v_lost), 1),
    'won_value', (select coalesce(round(sum(total), 2), 0) from analytics.ql_w(v_all) where outcome = 'won'),
    'lost_value', (select coalesce(round(sum(total), 2), 0) from analytics.ql_w(v_all) where outcome = 'lost'),
    'median_days_to_win', round(v_med, 1),
    'open_quotes', v_open.n, 'open_value', v_open.v,
    'recent_win_rate', case when v_recent.w + v_recent.l >= 10 then round(100.0 * v_recent.w / (v_recent.w + v_recent.l), 1) end,
    'recent_answered', v_recent.w + v_recent.l,
    'previous_win_rate', case when v_prev.w + v_prev.l >= 10 then round(100.0 * v_prev.w / (v_prev.w + v_prev.l), 1) end,
    'previous_answered', v_prev.w + v_prev.l,
    'by_price', v_price, 'by_send_speed', v_send, 'by_margin', v_margin, 'by_staff', v_staff, 'by_customer', v_cust,
    'send_time_known', (select count(*) from analytics.ql_w(v_all) where hours_to_send is not null),
    'margin_known', (select count(*) from analytics.ql_w(v_all) where margin_pct is not null),
    'lost_reasons', v_reasons, 'lost_with_reason', v_lost_reasoned, 'lost_without_reason', v_no_reason,
    'insights', v_insights);
end $$;

-- What the card calls
create or replace function analytics.quote_lab(p_tenant uuid, p_days int default 365)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.ql_build(p_tenant, current_date, p_days, true);
end $$;

-- Weekly (Monday): tell the owners once a week when the win rate of the last 90 days is 10+ points below the 90 days before.
create or replace function analytics.quote_lab_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; k int; failed int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (select count(*) from crm.quotes q where q.tenant_id = m.tenant_id and q.issue_date >= current_date - 365
               and q.status in ('sent', 'accepted', 'declined')) >= 10
  loop
    begin
      g := analytics.ql_build(t.tenant_id, current_date, 365, false);
      if g->>'status' = 'ok' and g->>'recent_win_rate' is not null and g->>'previous_win_rate' is not null
         and (g->>'recent_win_rate')::numeric <= (g->>'previous_win_rate')::numeric - 10 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Fewer quotes are being won',
               left(format('Of the quotes you sent in the last 90 days, %s%% were won, down from %s%% in the 90 days before.%s',
                           g->>'recent_win_rate', g->>'previous_win_rate',
                           case when jsonb_array_length(g->'insights') > 0 then ' ' || (g->'insights'->>0) else '' end), 2000),
               '/dashboard/crm/quotes#quote-lab', 'quotelab:drop:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end if;
    exception when others then
      failed := failed + 1;
      raise warning 'quote_lab_notify_all: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'quote_lab_notify_all: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.ql_rows(uuid, date, date, boolean), analytics.ql_w(jsonb), analytics.ql_bands(jsonb),
  analytics.ql_build(uuid, date, int, boolean), analytics.quote_lab_notify_all() from public, anon, authenticated;
revoke all on function analytics.quote_lab(uuid, int) from public, anon;
grant execute on function analytics.quote_lab(uuid, int) to authenticated;

select cron.schedule('quote-lab-weekly', '0 7 * * 1', 'select analytics.quote_lab_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'quote-lab-weekly');
