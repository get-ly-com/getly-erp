-- 8240 Deal insights: pipeline health score, win/loss analysis, sales cycle analytics and bottleneck detection.
--
-- Read only, rules only (no AI), no new tables. Everything comes from what the CRM already holds:
--   crm.deals (created_at, closed_at, value, owner_id, source, lost_reason, stage_id), crm.stages (kind open/won/lost, position),
--   crm.deal_history (stage moves) and analytics.hyg_compute (6110, pipeline hygiene) for the "clean deals" part of the score.
--
-- Window: deals CLOSED (stage kind won or lost, closed_at) in the last p_days days (30 to 730, default 365).
--
-- Win/loss: win rate = won / (won + lost), overall and by salesperson, lead source (lower-cased, blank = "unknown") and deal
--   size (quartiles of this company's own closed deal values). Groups with fewer than 3 closed deals fold into "Others".
--   Lost reasons: the top 10 trimmed, lower-cased crm.deals.lost_reason values; a blank reason counts as "No reason given".
-- Sales cycle: days from created_at to closed_at. Median for won and for lost deals, and for won deals per salesperson.
-- Stages: for every open stage, how many deals entered it (a deal_history move into it, or the deal sits in it now, for deals
--   created in the window), how many of those went on to be won, and the median days a deal stays there (completed stays in
--   deal_history, needs 3 or more).
-- Bottleneck (rules): the open stage with the longest median stay, when it is at least 1.5x the median of the other stages'
--   medians; and the stage with the lowest "went on to win" share among stages with 5+ deals entering, when it is 15+ points
--   under the overall win rate. Each carries a plain "why" sentence.
-- Pipeline health score 0 to 100, four parts of 25 points each, each with its own why:
--   clean     share of open deals with no hygiene problem (6110 rules)                    -> share x 25
--   winning   win rate against a 40% benchmark                                             -> min(rate / 40%, 1) x 25
--   fresh     share of open deals younger than 2x the median won-deal cycle (or 90 days)  -> share x 25
--   coverage  probability-weighted open value against the value won in the last 90 days   -> min(ratio, 1) x 25
--   A part with no data gives no points and says so; the score is out of the parts that have data.
-- Owners, admins and accountants only (analytics.ceo_role): staff win rates are in here.
-- Undo: supabase/rollback/8240_deal_insights_down.sql

-- Closed deals in the window. No role check (deal_insights does it).
create or replace function analytics.di8240_closed(p_tenant uuid, p_days int)
returns table (deal_id uuid, owner_id uuid, source text, value numeric, won boolean, reason text, cycle_days int)
language sql stable security definer set search_path to '' as $$
  select d.id, d.owner_id,
         coalesce(nullif(regexp_replace(lower(btrim(coalesce(d.source, ''))), '\s+', ' ', 'g'), ''), 'unknown'),
         coalesce(d.value, 0), s.kind = 'won',
         case when s.kind = 'lost' then coalesce(nullif(lower(btrim(d.lost_reason)), ''), 'no reason given') end,
         greatest(d.closed_at::date - d.created_at::date, 0)
    from crm.deals d
    join crm.stages s on s.id = d.stage_id and s.kind in ('won', 'lost')
   where d.tenant_id = p_tenant and d.closed_at is not null and d.closed_at >= current_date - p_days
$$;

-- Per open stage: deals entering, deals won from there, median stay.
create or replace function analytics.di8240_stages(p_tenant uuid, p_days int)
returns table (stage_id uuid, name text, pipeline text, pos int, entered int, won int, median_days numeric, stays int)
language sql stable security definer set search_path to '' as $$
  with ent as (
    select distinct x.stage_id, x.deal_id from (
      select h.to_stage_id stage_id, h.deal_id from crm.deal_history h
        join crm.deals d on d.id = h.deal_id
       where h.tenant_id = p_tenant and h.to_stage_id is not null and d.created_at >= current_date - p_days
      union all
      select d.stage_id, d.id from crm.deals d where d.tenant_id = p_tenant and d.created_at >= current_date - p_days) x),
  stay as (
    select h.to_stage_id stage_id, extract(epoch from (h.leave_at - h.changed_at)) / 86400.0 days
      from (select x.to_stage_id, x.changed_at,
                   lead(x.changed_at) over (partition by x.deal_id order by x.changed_at, x.id) leave_at
              from crm.deal_history x where x.tenant_id = p_tenant and x.to_stage_id is not null) h
     where h.leave_at is not null and h.leave_at >= current_date - p_days)
  select s.id, s.name, p.name, s.position,
         (select count(*)::int from ent e where e.stage_id = s.id),
         (select count(*)::int from ent e join crm.deals d on d.id = e.deal_id
            join crm.stages ws on ws.id = d.stage_id and ws.kind = 'won' where e.stage_id = s.id),
         (select round(percentile_cont(0.5) within group (order by t.days)::numeric, 1) from stay t where t.stage_id = s.id),
         (select count(*)::int from stay t where t.stage_id = s.id)
    from crm.stages s join crm.pipelines p on p.id = s.pipeline_id
   where s.tenant_id = p_tenant and s.kind = 'open'
$$;

create or replace function analytics.deal_insights(p_tenant uuid, p_days int default 365)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 365), 30), 730);
  v_closed jsonb; v_won int; v_lost int; v_rate numeric; v_won_cycle numeric; v_lost_cycle numeric;
  v_owners jsonb; v_sources jsonb; v_sizes jsonb; v_reasons jsonb; v_stages jsonb; v_cycle_owners jsonb;
  v_open int; v_clean int; v_fresh int; v_weighted numeric; v_won90 numeric; v_age_limit int;
  v_parts jsonb := '[]'::jsonb; v_points numeric := 0; v_max numeric := 0; v_bottlenecks jsonb := '[]'::jsonb;
  v_slow record; v_others_median numeric; v_leak record;
begin
  perform analytics.ceo_role(p_tenant);

  create temporary table if not exists di8240_c on commit drop as
    select * from analytics.di8240_closed(p_tenant, v_days) with no data;
  truncate pg_temp.di8240_c;
  insert into pg_temp.di8240_c select * from analytics.di8240_closed(p_tenant, v_days);

  select count(*) filter (where won)::int, count(*) filter (where not won)::int,
         percentile_cont(0.5) within group (order by cycle_days) filter (where won),
         percentile_cont(0.5) within group (order by cycle_days) filter (where not won)
    into v_won, v_lost, v_won_cycle, v_lost_cycle from pg_temp.di8240_c;
  v_rate := case when v_won + v_lost > 0 then round(100.0 * v_won / (v_won + v_lost), 1) end;

  -- Groups: salesperson, source, size band. Under 3 closed deals folds into Others.
  with g as (
    select coalesce(u.email, 'Unassigned') k, c.won from pg_temp.di8240_c c left join auth.users u on u.id = c.owner_id),
  n as (select k, count(*) over (partition by k) cnt, won from g),
  f as (select case when cnt >= 3 then k else 'Others' end k, won from n)
  select coalesce(jsonb_agg(jsonb_build_object('name', k, 'won', w, 'lost', l, 'rate', round(100.0 * w / (w + l), 1))
         order by (k = 'Others'), w + l desc), '[]'::jsonb) into v_owners
    from (select k, count(*) filter (where won)::int w, count(*) filter (where not won)::int l from f group by k) x;

  with n as (select source k, count(*) over (partition by source) cnt, won from pg_temp.di8240_c),
  f as (select case when cnt >= 3 then k else 'Others' end k, won from n)
  select coalesce(jsonb_agg(jsonb_build_object('name', k, 'won', w, 'lost', l, 'rate', round(100.0 * w / (w + l), 1))
         order by (k = 'Others'), w + l desc), '[]'::jsonb) into v_sources
    from (select k, count(*) filter (where won)::int w, count(*) filter (where not won)::int l from f group by k) x;

  with b as (select ntile(4) over (order by value) q, value, won from pg_temp.di8240_c)
  select coalesce(jsonb_agg(jsonb_build_object('band', q, 'from', lo, 'to', hi, 'won', w, 'lost', l,
         'rate', round(100.0 * w / (w + l), 1)) order by q), '[]'::jsonb) into v_sizes
    from (select q, min(value) lo, max(value) hi, count(*) filter (where won)::int w, count(*) filter (where not won)::int l
            from b group by q) x
   where (select count(*) from pg_temp.di8240_c) >= 8;

  select coalesce(jsonb_agg(jsonb_build_object('reason', reason, 'deals', n, 'value', v) order by n desc, v desc), '[]'::jsonb)
    into v_reasons
    from (select reason, count(*)::int n, round(sum(value), 2) v from pg_temp.di8240_c where not won
           group by reason order by count(*) desc, sum(value) desc limit 10) x;

  select coalesce(jsonb_agg(jsonb_build_object('name', k, 'won', n, 'median_days', m) order by m), '[]'::jsonb) into v_cycle_owners
    from (select coalesce(u.email, 'Unassigned') k, count(*)::int n,
                 round(percentile_cont(0.5) within group (order by c.cycle_days)::numeric, 1) m
            from pg_temp.di8240_c c left join auth.users u on u.id = c.owner_id
           where c.won group by 1 having count(*) >= 3) x;

  -- Stages and bottlenecks
  create temporary table if not exists di8240_s on commit drop as
    select * from analytics.di8240_stages(p_tenant, v_days) with no data;
  truncate pg_temp.di8240_s;
  insert into pg_temp.di8240_s select * from analytics.di8240_stages(p_tenant, v_days);

  select coalesce(jsonb_agg(jsonb_build_object('id', stage_id, 'name', name, 'pipeline', pipeline, 'entered', entered,
         'won', won, 'win_share', case when entered > 0 then round(100.0 * won / entered, 1) end,
         'median_days', case when stays >= 3 then median_days end, 'stays', stays) order by pipeline, pos), '[]'::jsonb)
    into v_stages from pg_temp.di8240_s;

  select * into v_slow from pg_temp.di8240_s where stays >= 3 order by median_days desc limit 1;
  if v_slow.stage_id is not null then
    select percentile_cont(0.5) within group (order by median_days) into v_others_median
      from pg_temp.di8240_s where stays >= 3 and stage_id <> v_slow.stage_id;
    if v_others_median is not null and v_others_median > 0 and v_slow.median_days >= 1.5 * v_others_median then
      v_bottlenecks := v_bottlenecks || jsonb_build_object('kind', 'slow', 'stage', v_slow.name, 'pipeline', v_slow.pipeline,
        'why', format('Deals stay a typical %s days in %s, against %s days in your other stages. Look at what deals wait for here.',
                      v_slow.median_days, v_slow.name, round(v_others_median::numeric, 1)));
    end if;
  end if;
  if v_rate is not null then
    select * into v_leak from pg_temp.di8240_s where entered >= 5 order by won::numeric / entered, entered desc limit 1;
    if v_leak.stage_id is not null and 100.0 * v_leak.won / v_leak.entered <= v_rate - 15 then
      v_bottlenecks := v_bottlenecks || jsonb_build_object('kind', 'leak', 'stage', v_leak.name, 'pipeline', v_leak.pipeline,
        'why', format('Only %s%% of the %s deals that reached %s were won, against a %s%% win rate overall. Deals are dropping out here.',
                      round(100.0 * v_leak.won / v_leak.entered), v_leak.entered, v_leak.name, v_rate));
    end if;
  end if;

  -- Health score
  select count(*)::int, count(*) filter (where not (f_stale or f_no_next or f_close_past or f_no_value or f_stuck))::int
    into v_open, v_clean from analytics.hyg_compute(p_tenant, current_date);
  v_age_limit := coalesce(round(2 * v_won_cycle)::int, 90);
  if v_age_limit < 14 then v_age_limit := 14; end if;
  select count(*) filter (where d.created_at >= current_date - v_age_limit)::int,
         coalesce(sum(coalesce(d.value, 0) * s.probability / 100.0), 0)
    into v_fresh, v_weighted
    from crm.deals d join crm.stages s on s.id = d.stage_id and s.kind = 'open' where d.tenant_id = p_tenant;
  select coalesce(sum(coalesce(d.value, 0)), 0) into v_won90
    from crm.deals d join crm.stages s on s.id = d.stage_id and s.kind = 'won'
   where d.tenant_id = p_tenant and d.closed_at >= current_date - 90;

  if v_open > 0 then
    v_parts := v_parts || jsonb_build_object('key', 'clean', 'label', 'Deals kept up to date', 'points', round(25.0 * v_clean / v_open, 1),
      'why', format('%s of %s open deals have a next step, recent activity, a value and a close date that has not passed.', v_clean, v_open));
    v_points := v_points + 25.0 * v_clean / v_open; v_max := v_max + 25;
    v_parts := v_parts || jsonb_build_object('key', 'fresh', 'label', 'Deals moving', 'points', round(25.0 * v_fresh / v_open, 1),
      'why', format('%s of %s open deals were opened in the last %s days (twice your typical time to win).', v_fresh, v_open, v_age_limit));
    v_points := v_points + 25.0 * v_fresh / v_open; v_max := v_max + 25;
  else
    v_parts := v_parts || jsonb_build_object('key', 'clean', 'label', 'Deals kept up to date', 'points', null, 'why', 'No open deals yet.');
  end if;
  if v_rate is not null then
    v_parts := v_parts || jsonb_build_object('key', 'winning', 'label', 'Winning deals', 'points', round(25 * least(v_rate / 40.0, 1), 1),
      'why', format('You won %s of %s closed deals (%s%%). 40%% or more earns full points.', v_won, v_won + v_lost, v_rate));
    v_points := v_points + 25 * least(v_rate / 40.0, 1); v_max := v_max + 25;
  else
    v_parts := v_parts || jsonb_build_object('key', 'winning', 'label', 'Winning deals', 'points', null, 'why', 'No deals closed in this period yet.');
  end if;
  if v_won90 > 0 then
    v_parts := v_parts || jsonb_build_object('key', 'coverage', 'label', 'Enough in the pipeline', 'points', round(25 * least(v_weighted / v_won90, 1), 1),
      'why', format('Open deals are worth %s after their stage chance, against %s won in the last 90 days. The same or more earns full points.',
                    round(v_weighted, 2), round(v_won90, 2)));
    v_points := v_points + 25 * least(v_weighted / v_won90, 1); v_max := v_max + 25;
  else
    v_parts := v_parts || jsonb_build_object('key', 'coverage', 'label', 'Enough in the pipeline', 'points', null, 'why', 'Nothing won in the last 90 days to compare against.');
  end if;

  return jsonb_build_object(
    'days', v_days,
    'health', jsonb_build_object('score', case when v_max > 0 then round(100 * v_points / v_max) end,
      'band', case when v_max = 0 then 'unknown' when 100 * v_points / v_max >= 70 then 'healthy'
                   when 100 * v_points / v_max >= 45 then 'fair' else 'weak' end, 'parts', v_parts),
    'winloss', jsonb_build_object('won', v_won, 'lost', v_lost, 'rate', v_rate, 'owners', v_owners, 'sources', v_sources,
      'sizes', v_sizes, 'reasons', v_reasons),
    'cycle', jsonb_build_object('won_median_days', round(v_won_cycle::numeric, 1), 'lost_median_days', round(v_lost_cycle::numeric, 1),
      'owners', v_cycle_owners, 'stages', v_stages),
    'bottlenecks', v_bottlenecks);
end $$;

revoke all on function analytics.di8240_closed(uuid, int), analytics.di8240_stages(uuid, int) from public, anon, authenticated;
revoke all on function analytics.deal_insights(uuid, int) from public, anon;
grant execute on function analytics.deal_insights(uuid, int) to authenticated;
