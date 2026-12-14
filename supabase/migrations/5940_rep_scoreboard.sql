-- 5940 Rep Scoreboard.
--
-- Per salesperson, from what is already booked (no new inputs, no AI):
--   who they are     the deal owner (crm.deals.owner_id). Invoices carry no salesperson column, so deals are the
--                    only real owner; unowned deals are shown together as "Unassigned"
--   revenue          value of deals they won (stage kind 'won') in the last 90 days, by the day the deal was closed
--   average deal     revenue / deals won
--   win rate         won / (won + lost) over the same 90 days; shown with the number of deals decided
--   open pipeline    value of their open deals, and the same weighted by each stage's chance
--   gross margin     from the deal's accepted (else sent) quote: each line's cost comes from the stock item's average cost,
--                    else its last purchase price (crm._quote_lines, the 60-Second Quote 5352). Only lines with a known
--                    cost count, and the number of won deals that could be costed is shown next to the margin
--   target           the person's own monthly target in crm.targets (the table behind the Forecast page's "Set targets"),
--                    compared with what they have won this month and with the pace for today's date
-- Overlap: crm.forecast already lists won / commit / pipeline per person against crm.targets for a chosen month.
-- This adds the 90-day view (win rate, average deal, margin, pace) and the weekly note; targets are reused, not new.
--
-- Pace = target x day of the month / days in the month. Status: ahead (at or over pace), on pace (70% to 100%),
-- behind (under 70%), no target (none set for this month).
-- Owners, admins and accountants only (same as the CEO view). A weekly job (Mondays 08:08 UTC) tells owners once a week
-- when anyone is behind pace (from day 8 of the month, so early-month noise is skipped).

-- One row per person with deals or a target. No role check (callers are the view and the weekly job).
create or replace function analytics.rs_compute(p_tenant uuid, p_today date default current_date, p_margin boolean default true)
returns table (owner_id uuid, won_deals int, lost_deals int, revenue numeric, avg_deal numeric, win_rate numeric,
               open_deals int, open_value numeric, open_weighted numeric, month_won numeric, month_target numeric,
               costed_deals int, cost_known_net numeric, profit numeric)
language sql stable security definer set search_path to '' as $$
  with m as (select date_trunc('month', p_today)::date m0),
  d as (
    select d.id, d.owner_id, coalesce(d.value, 0) v, s.kind, s.probability, d.closed_at::date closed_on
      from crm.deals d join crm.stages s on s.id = d.stage_id
     where d.tenant_id = p_tenant),
  agg as (
    select d.owner_id,
           count(*) filter (where kind = 'won' and closed_on > p_today - 90 and closed_on <= p_today)::int won_n,
           count(*) filter (where kind = 'lost' and closed_on > p_today - 90 and closed_on <= p_today)::int lost_n,
           coalesce(sum(v) filter (where kind = 'won' and closed_on > p_today - 90 and closed_on <= p_today), 0) rev,
           count(*) filter (where kind = 'open')::int open_n,
           coalesce(sum(v) filter (where kind = 'open'), 0) open_v,
           coalesce(sum(v * probability / 100.0) filter (where kind = 'open'), 0) open_w,
           coalesce(sum(v) filter (where kind = 'won' and closed_on >= (select m0 from m) and closed_on <= p_today), 0) mwon
      from d group by d.owner_id),
  tg as (
    select t.user_id, sum(t.amount) amt from crm.targets t, m
     where t.tenant_id = p_tenant and t.user_id is not null and t.month = m.m0 group by t.user_id),
  won90 as (
    select d.id, d.owner_id from d
     where p_margin and d.kind = 'won' and d.closed_on > p_today - 90 and d.closed_on <= p_today),
  q as (
    select distinct on (cq.deal_id) cq.deal_id, cq.id
      from crm.quotes cq join won90 w on w.id = cq.deal_id
     where cq.tenant_id = p_tenant and cq.status in ('accepted', 'sent')
     order by cq.deal_id, (cq.status = 'accepted') desc, coalesce(cq.issue_date, cq.created_at::date) desc, cq.id),
  ml as (
    select w.owner_id, q.deal_id,
           coalesce(sum(l.net) filter (where l.unit_cost is not null), 0) kn,
           coalesce(sum(l.net - l.unit_cost * l.quantity) filter (where l.unit_cost is not null), 0) pr
      from won90 w join q on q.deal_id = w.id
      cross join lateral crm._quote_lines(p_tenant, q.id) l
     group by w.owner_id, q.deal_id),
  mg as (
    select owner_id, count(*) filter (where kn > 0)::int costed, sum(kn) kn, sum(pr) pr from ml group by owner_id),
  people as (select owner_id from agg union select user_id from tg)
  select pe.owner_id, coalesce(a.won_n, 0), coalesce(a.lost_n, 0), round(coalesce(a.rev, 0), 2),
         case when coalesce(a.won_n, 0) > 0 then round(a.rev / a.won_n, 2) end,
         case when coalesce(a.won_n, 0) + coalesce(a.lost_n, 0) > 0 then round(a.won_n * 100.0 / (a.won_n + a.lost_n), 1) end,
         coalesce(a.open_n, 0), round(coalesce(a.open_v, 0), 2), round(coalesce(a.open_w, 0), 2),
         round(coalesce(a.mwon, 0), 2), tg.amt,
         coalesce(mg.costed, 0), round(coalesce(mg.kn, 0), 2), round(coalesce(mg.pr, 0), 2)
    from people pe
    left join agg a on a.owner_id is not distinct from pe.owner_id
    left join tg on tg.user_id = pe.owner_id
    left join mg on mg.owner_id is not distinct from pe.owner_id
$$;

-- What the card calls.
create or replace function analytics.rep_scoreboard(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_today date := current_date;
  v_dim int := extract(day from (date_trunc('month', current_date) + interval '1 month - 1 day'))::int;
  v_day int := extract(day from current_date)::int;
  v_out jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  with c as (select * from analytics.rs_compute(p_tenant, v_today, true)),
  r as (
    select c.*, u.email,
           case when c.month_target > 0 then round(c.month_target * v_day / v_dim, 2) end pace,
           row_number() over (order by c.revenue desc, c.month_won desc, c.owner_id nulls last) rn
      from c left join auth.users u on u.id = c.owner_id
     where c.won_deals > 0 or c.lost_deals > 0 or c.open_deals > 0 or c.month_target is not null)
  select jsonb_build_object(
    'today', v_today, 'day_of_month', v_day, 'days_in_month', v_dim, 'window_days', 90,
    'totals', jsonb_build_object('reps', count(*) filter (where owner_id is not null), 'revenue', coalesce(sum(revenue), 0),
        'won_deals', coalesce(sum(won_deals), 0), 'lost_deals', coalesce(sum(lost_deals), 0),
        'open_value', coalesce(sum(open_value), 0), 'behind', count(*) filter (where pace is not null and month_won < 0.7 * pace)),
    'reps', coalesce(jsonb_agg(jsonb_build_object(
        'user_id', owner_id, 'email', email, 'won_deals', won_deals, 'lost_deals', lost_deals, 'revenue', revenue,
        'avg_deal', avg_deal, 'win_rate_pct', win_rate, 'decided', won_deals + lost_deals,
        'open_deals', open_deals, 'open_value', open_value, 'open_weighted', open_weighted,
        'month_won', month_won, 'month_target', month_target, 'pace', pace,
        'pct_of_target', case when month_target > 0 then round(month_won * 100 / month_target, 1) end,
        'pct_of_pace', case when pace > 0 then round(month_won * 100 / pace, 1) end,
        'status', case when pace is null then 'no_target' when month_won >= pace then 'ahead'
                       when month_won >= 0.7 * pace then 'on_pace' else 'behind' end,
        'pipeline_short', month_target > 0 and open_value < greatest(month_target - month_won, 0),
        'margin_pct', case when cost_known_net > 0 then round(profit * 100 / cost_known_net, 1) end,
        'profit', case when cost_known_net > 0 then profit end,
        'costed_deals', costed_deals) order by rn), '[]'::jsonb))
  into v_out from r;
  return v_out;
end $$;

-- Weekly: one note per owner per ISO week when someone with a target is behind pace this month.
create or replace function analytics.rep_score_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare
  t record; b record; n int := 0; k int; failed int := 0;
  v_day int := extract(day from current_date)::int;
  v_dim int := extract(day from (date_trunc('month', current_date) + interval '1 month - 1 day'))::int;
  v_week text := to_char(current_date, 'IYYY-"W"IW');
  v_list text; v_count int;
begin
  if v_day < 8 then return 0; end if;
  for t in select distinct g.tenant_id from crm.targets g
            where g.month = date_trunc('month', current_date)::date and g.user_id is not null and g.amount > 0 loop
    begin
      select count(*), string_agg(coalesce(x.email, 'A former member') || ' (' || round(x.month_won * 100 / x.pace) || '% of pace)', ', ' order by x.rk)
                       filter (where x.rk <= 3)
        into v_count, v_list
        from (select s.month_won, s.pace, s.email, row_number() over (order by s.month_won / s.pace, s.email) rk
                from (select r.month_won, round(r.month_target * v_day / v_dim, 2) pace, u.email
                        from analytics.rs_compute(t.tenant_id, current_date, false) r
                        left join auth.users u on u.id = r.owner_id
                       where r.owner_id is not null and r.month_target > 0) s
               where s.pace > 0 and s.month_won < 0.7 * s.pace) x;
      if v_count > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               v_count || ' of your salespeople ' || case when v_count = 1 then 'is' else 'are' end || ' behind target pace this month',
               left('Behind pace on day ' || v_day || ' of ' || v_dim || ': ' || v_list
                    || case when v_count > 3 then ' and ' || (v_count - 3) || ' more' else '' end
                    || '. Open the rep scoreboard to see pipeline and win rate for each.', 2000),
               '/dashboard/crm#rep-scoreboard', 'repscore:' || v_week, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end if;
    exception when others then
      failed := failed + 1;
      raise warning 'rep_score_notify_all: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'rep_score_notify_all: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.rs_compute(uuid, date, boolean), analytics.rep_score_notify_all() from public, anon, authenticated;
revoke all on function analytics.rep_scoreboard(uuid) from public, anon;
grant execute on function analytics.rep_scoreboard(uuid) to authenticated;

select cron.schedule('rep-scoreboard-weekly', '8 8 * * 1', 'select analytics.rep_score_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'rep-scoreboard-weekly');
