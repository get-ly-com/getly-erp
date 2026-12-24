-- 9451: Trends opens faster. The law part unpacks a whole country pack, and without "materialized" Postgres worked it out
-- again for every place that used it. Same answers as 9450; only the two "materialized" words are new.
-- Undo: supabase/rollback/9451_market_trends_speed_down.sql

create or replace function platform.market_rows(p_on date) returns table (country text, name text, region text, checked boolean, score int, known int, signal text, parts jsonb)
language sql stable security definer set search_path to '' as $$
  with signups as (
    select tc.country, count(*)::int as n from public.tenants t join core.tenant_countries tc on tc.tenant_id = t.id and tc.is_home
    where platform.env_of(t.id) = 'live' and t.id <> core.sales_desk() and t.created_at >= p_on - 90 and t.created_at < p_on + 1 group by 1
  ), facts as materialized (
    select cp.country, cp.name, c.region, cp.status = 'verified' as checked, platform.market_law(cp.pack->'einvoicing', cp.status = 'verified', p_on) as law,
      coalesce(s.n, 0) as signups, g.year as growth_year, g.value as growth, g.metric = 'forecast' as is_forecast,
      z.year as gdp_year, z.value as gdp, f.year as firms_year, f.value as firms, o.value as firms_before
    from accounting.country_packs cp
    left join core.country_packs c on c.code = cp.country
    left join signups s on s.country = cp.country
    -- Next year's forecast first, then this year's (early January, before new figures come); without one, the last real year if it is recent
    left join lateral (select x.year, x.value, x.metric from platform.market_facts x where x.country = cp.country
        and ((x.metric = 'forecast' and x.year between extract(year from p_on)::int and extract(year from p_on)::int + 1) or (x.metric = 'growth' and x.year >= extract(year from p_on)::int - 2))
      order by x.metric = 'forecast' desc, x.year desc limit 1) g on true
    left join lateral (select x.year, x.value from platform.market_facts x where x.country = cp.country and x.metric = 'gdp' and x.year >= extract(year from p_on)::int - 5 order by x.year desc limit 1) z on true
    left join lateral (select x.year, x.value from platform.market_facts x where x.country = cp.country and x.metric = 'firms' and x.year >= extract(year from p_on)::int - 5 order by x.year desc limit 1) f on true
    left join platform.market_facts o on o.country = cp.country and o.metric = 'firms' and o.year = f.year - 1
  ), points as materialized (
    select *, (law->>'points')::numeric as p_law, platform.market_between(growth / 6 * 20, 20) as p_growth,
      case when gdp > 0 then platform.market_between(6 * (log(gdp) - 10), 15) end as p_size,
      case when firms > 0 then platform.market_between(6 * (log(firms) - 3), 12) + case when firms_before > 0 then platform.market_between((firms / firms_before - 1) * 80, 8) else 0 end end as p_firms,
      case when firms_before > 0 then 20 else 12 end as m_firms, (array[0, 4, 7, 10])[least(signups, 3) + 1]::numeric as p_own
    from facts
  ), sums as (
    select *, coalesce(p_law, 0) + coalesce(p_growth, 0) + coalesce(p_firms, 0) + coalesce(p_size, 0) + p_own as got,
      (case when p_law is null then 0 else 35 end + case when p_growth is null then 0 else 20 end + case when p_firms is null then 0 else m_firms end
        + case when p_size is null then 0 else 15 end + 10) as max_known from points
  ), scored as (select *, case when max_known >= 50 then round(100 * got / max_known)::int end as total from sums)
  select s.country, s.name, s.region, s.checked, s.total, s.max_known,
    case when platform.market_needs_lawyer(s.country) then 'lawyer' when s.total is null then 'unknown'
      -- "Go" needs a good score, enough facts, a checked country pack, and a reason to buy now: a law or our own sign-ups
      when s.total >= 60 and s.max_known >= 70 and s.checked and (s.p_law >= 20 or s.p_own >= 7) then 'go'
      when s.total >= 45 and s.max_known >= 70 then 'prepare' else 'watch' end,
    jsonb_build_object(
      'law', s.law || jsonb_build_object('max', 35),
      'growth', jsonb_build_object('points', s.p_growth, 'max', 20, 'value', s.growth, 'year', s.growth_year, 'forecast', s.is_forecast),
      'firms', jsonb_build_object('points', s.p_firms, 'max', s.m_firms, 'value', s.firms, 'year', s.firms_year, 'before', s.firms_before),
      'size', jsonb_build_object('points', s.p_size, 'max', 15, 'value', s.gdp, 'year', s.gdp_year),
      'own', jsonb_build_object('points', s.p_own, 'max', 10, 'value', s.signups))
  from scored s $$;
