-- 9450: Trends for platform admins: which country to sell in next, and why.
-- Every country gets a score from 0 to 100 made of five parts. Each part is a dated fact from a named source:
--   35  a new e-invoicing law, which makes companies buy software   (our own checked country packs)
--   20  growth of the economy: next year's forecast, or the last real year where there is none   (World Bank)
--   20  new companies registered each year, and whether that is rising   (World Bank)
--   15  size of the economy   (World Bank)
--   10  live companies that signed up with us in the last 90 days   (our own sign-ups)
-- A part with no usable figure is left out of the sum and shown as unknown; it is never guessed.
-- Prospects are not counted: we choose where to search for them, so they say nothing about demand.
-- The figures are fetched every Monday, and by hand from the page. Rules only, no AI.
-- After 9400 (admin roles) these functions are for owners until they are added to sysadmin.admin_actions.
-- Undo: supabase/rollback/9450_market_trends_down.sql

create table platform.market_facts (
  country text not null, metric text not null check (metric in ('gdp', 'firms', 'forecast', 'growth')),
  year int not null, value numeric not null, fetched_at timestamptz not null default now(),
  primary key (country, metric, year)
);
create table platform.market_fetches (
  metric text primary key, request_id bigint, sent_at timestamptz not null default now(), ok_at timestamptz, error text
);
create table platform.market_history (
  country text not null, on_date date not null, score int, signal text not null, primary key (country, on_date)
);
create table platform.market_choices (
  country text primary key, choice text not null check (choice in ('go', 'prepare', 'no')), note text check (length(note) <= 500),
  set_by uuid not null, set_at timestamptz not null default now()
);
alter table platform.market_facts enable row level security;
alter table platform.market_fetches enable row level security;
alter table platform.market_history enable row level security;
alter table platform.market_choices enable row level security;
revoke all on platform.market_facts, platform.market_fetches, platform.market_history, platform.market_choices from public, anon, authenticated;

-- Countries under wide sanctions or at war. A high score there must never read as "go": a lawyer decides first.
create function platform.market_needs_lawyer(p_country text) returns boolean language sql immutable set search_path to '' as $$
  select p_country in ('AF', 'BY', 'CD', 'CF', 'CU', 'IR', 'KP', 'LY', 'MM', 'PS', 'RU', 'SD', 'SO', 'SS', 'SY', 'UA', 'VE', 'YE') $$;

-- The e-invoicing part, from a country pack. points is null when the pack does not say, or has not been checked.
create function platform.market_law(p_einv jsonb, p_checked boolean, p_on date) returns jsonb language plpgsql immutable set search_path to '' as $$
declare v_dates jsonb; v_next jsonb; v_last date; v_points int; v_mandate text := p_einv->>'mandate';
begin
  if not coalesce(p_checked, false) or coalesce(v_mandate, 'unknown') = 'unknown' then return jsonb_build_object('points', null, 'dates', '[]'::jsonb); end if;
  if v_mandate = 'none' then return jsonb_build_object('points', 0, 'mandate', v_mandate, 'dates', '[]'::jsonb); end if;
  with raw as (
    select coalesce(x->>'live', x->>'from') as d, x->>'who' as who from jsonb_array_elements(case jsonb_typeof(p_einv->'phases') when 'array' then p_einv->'phases' else '[]' end) x
    union all
    select coalesce(x->>'deadline', x->>'start'), 'Yearly revenue above ' || to_char((x->>'threshold')::numeric, 'FM999,999,999,999') || ' in local money' from jsonb_array_elements(case jsonb_typeof(p_einv->'waves') when 'array' then p_einv->'waves' else '[]' end) x
  ), steps as (
    select d, who from raw union all select p_einv->>'from', null where not exists (select 1 from raw)
  )
  select jsonb_agg(jsonb_build_object('date', d, 'who', who) order by d) into v_dates from steps
  where d ~ '^\d{4}-\d{2}-\d{2}$' and coalesce(who, '') !~* '(voluntary|pilot|government|individual)';
  select x into v_next from jsonb_array_elements(coalesce(v_dates, '[]')) x where (x->>'date')::date > p_on order by x->>'date' limit 1;
  select max((x->>'date')::date) into v_last from jsonb_array_elements(coalesce(v_dates, '[]')) x where (x->>'date')::date <= p_on;
  v_points := greatest(
    case when v_next is null then 0 when (v_next->>'date')::date <= p_on + 183 then 35 when (v_next->>'date')::date <= p_on + 365 then 30
      when (v_next->>'date')::date <= p_on + 730 then 20 when (v_next->>'date')::date <= p_on + 1095 then 8 else 3 end,
    case when v_last is null then 0 when v_last > p_on - 183 then 25 else 8 end,
    case when v_dates is null then 5 else 0 end);
  return jsonb_build_object('points', v_points, 'mandate', v_mandate, 'last', v_last,
    'dates', coalesce((select jsonb_agg(x order by x->>'date') from jsonb_array_elements(v_dates) x where (x->>'date')::date > p_on), '[]'));
end $$;

-- strict: an unknown figure stays unknown instead of counting as zero
create function platform.market_between(p numeric, p_max numeric) returns numeric language sql immutable strict set search_path to '' as $$
  select round(least(greatest(p, 0), p_max), 1) $$;

-- Every country with its parts, score and signal on a day
create function platform.market_rows(p_on date) returns table (country text, name text, region text, checked boolean, score int, known int, signal text, parts jsonb)
language sql stable security definer set search_path to '' as $$
  with signups as (
    select tc.country, count(*)::int as n from public.tenants t join core.tenant_countries tc on tc.tenant_id = t.id and tc.is_home
    where platform.env_of(t.id) = 'live' and t.id <> core.sales_desk() and t.created_at >= p_on - 90 and t.created_at < p_on + 1 group by 1
  ), facts as (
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
  ), points as (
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

-- Asks the World Bank for its latest figures. The answers are read by market_collect.
create function platform.market_send() returns void language plpgsql security definer set search_path to '' as $$
declare v record; v_year int := extract(year from now())::int; v_req bigint;
begin
  for v in select * from (values
      ('gdp', 'NY.GDP.MKTP.CD?mrnev=1'), ('firms', 'IC.BUS.NREG?mrnev=2'), ('growth', 'NY.GDP.MKTP.KD.ZG?mrnev=1'),
      ('forecast', 'NYGDPMKTPKDZ?source=27&date=' || v_year || ':' || v_year + 2)) x(metric, path) loop
    v_req := net.http_get(url := 'https://api.worldbank.org/v2/country/all/indicator/' || v.path || '&format=json&per_page=1000', timeout_milliseconds := 60000);
    insert into platform.market_fetches (metric, request_id, sent_at) values (v.metric, v_req, now())
      on conflict (metric) do update set request_id = excluded.request_id, sent_at = excluded.sent_at, error = null;
  end loop;
end $$;

-- Saves one answer and says how many figures it held. Anything that is not a figure for a country we know is left out.
create function platform.market_save(p_metric text, p_content text) returns int language plpgsql security definer set search_path to '' as $$
declare j jsonb := p_content::jsonb; n int;
begin
  if jsonb_typeof(j) is distinct from 'array' or jsonb_typeof(j->1) is distinct from 'array' then return 0; end if;
  insert into platform.market_facts (country, metric, year, value)
  select distinct on (1, 3) x->'country'->>'id', p_metric, (x->>'date')::int, (x->>'value')::numeric
  from jsonb_array_elements(j->1) x join accounting.country_packs cp on cp.country = x->'country'->>'id'
  where jsonb_typeof(x->'value') = 'number' and x->>'date' ~ '^\d{4}$'
  on conflict (country, metric, year) do update set value = excluded.value, fetched_at = now();
  get diagnostics n = row_count;
  return n;
end $$;

-- Keeps today's scores, so the page can say what is rising, and tells the admins when a country becomes a "go"
create function platform.market_snapshot() returns void language plpgsql security definer set search_path to '' as $$
declare v_before date; v_names text; v_codes text;
begin
  select max(on_date) into v_before from platform.market_history where on_date < current_date;
  insert into platform.market_history (country, on_date, score, signal) select r.country, current_date, r.score, r.signal from platform.market_rows(current_date) r
    on conflict (country, on_date) do update set score = excluded.score, signal = excluded.signal;
  delete from platform.market_history where on_date < current_date - 800;
  if v_before is null then return; end if;
  select string_agg(cp.name, ', ' order by n.score desc), string_agg(n.country, ',' order by n.country) into v_names, v_codes from platform.market_history n
    left join platform.market_history o on o.country = n.country and o.on_date = v_before
    join accounting.country_packs cp on cp.country = n.country
    left join platform.market_choices c on c.country = n.country
    where n.on_date = current_date and n.signal = 'go' and o.signal is distinct from 'go' and c.choice is null;
  if v_names is not null then
    perform platform.tell_admins('New market to enter: ' || v_names, 'The score is now high enough, and companies there have a reason to buy. Open Trends to see why.', '/dashboard/platform/trends', 'market:' || current_date || ':' || v_codes, false);
  end if;
end $$;

-- Reads the answers that came. Returns how many are still on their way.
create function platform.market_collect() returns int language plpgsql security definer set search_path to '' as $$
declare f record; v_error text; v_read boolean := false; v_left int;
begin
  if not pg_try_advisory_xact_lock(hashtext('platform.market_collect')) then return (select count(*) from platform.market_fetches where request_id is not null); end if;
  for f in select m.metric, m.sent_at, h.id as answer, h.status_code, h.content, h.timed_out from platform.market_fetches m
      left join net._http_response h on h.id = m.request_id where m.request_id is not null loop
    if f.answer is null and f.sent_at > now() - interval '3 minutes' then continue; end if;
    v_error := null;
    begin
      if f.answer is null or f.timed_out or f.status_code is null then v_error := 'The World Bank did not answer';
      elsif f.status_code <> 200 then v_error := 'The World Bank answered with error ' || f.status_code;
      elsif platform.market_save(f.metric, f.content) = 0 then v_error := 'The World Bank sent no figures';
      end if;
    exception when others then v_error := 'The answer could not be read';
    end;
    -- After an error the older figures stay in use, and the page says so
    update platform.market_fetches set request_id = null, error = v_error, ok_at = case when v_error is null then now() else ok_at end where metric = f.metric;
    v_read := true;
  end loop;
  select count(*) into v_left from platform.market_fetches where request_id is not null;
  if v_read and v_left = 0 and exists (select 1 from platform.market_facts) then perform platform.market_snapshot(); end if;
  return v_left;
end $$;

create function public.platform_trends() returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform sysadmin.require_admin();
  return jsonb_build_object(
    'markets', (select jsonb_agg(jsonb_build_object('country', r.country, 'name', r.name, 'region', r.region, 'checked', r.checked, 'score', r.score, 'known', r.known,
        'signal', r.signal, 'parts', r.parts, 'before', h.score, 'before_on', h.on_date, 'choice', c.choice, 'note', c.note, 'choice_at', c.set_at) order by r.score desc nulls last, r.name)
      from platform.market_rows(current_date) r left join platform.market_choices c on c.country = r.country
      left join lateral (select x.score, x.on_date from platform.market_history x where x.country = r.country and x.on_date between current_date - 45 and current_date - 28 order by x.on_date desc limit 1) h on true),
    'fetches', coalesce((select jsonb_agg(jsonb_build_object('metric', metric, 'ok_at', ok_at, 'error', error, 'waiting', request_id is not null) order by metric) from platform.market_fetches), '[]'),
    'signups_without_country', (select count(*) from public.tenants t
      where platform.env_of(t.id) = 'live' and t.id <> core.sales_desk() and t.created_at >= current_date - 90
        and not exists (select 1 from core.tenant_countries tc where tc.tenant_id = t.id and tc.is_home)));
end $$;

-- The page calls this until nothing is waiting: the first call asks for new figures, the next ones read them
create function public.platform_trends_refresh(p_start boolean) returns int language plpgsql security definer set search_path to '' as $$
declare v_left int; v_waiting boolean;
begin
  perform sysadmin.require_admin();
  v_waiting := exists (select 1 from platform.market_fetches where request_id is not null);
  v_left := platform.market_collect();
  -- An answer from an earlier try was just read: keep it. An error below would throw it away.
  if p_start is not true or v_waiting then return v_left; end if;
  perform pg_advisory_xact_lock(hashtext('platform.market_refresh'));
  if exists (select 1 from platform.market_fetches where sent_at > now() - case when error is null then interval '5 minutes' else interval '30 seconds' end) then raise exception 'The figures were fetched a moment ago. Try again in a few minutes.'; end if;
  perform platform.market_send();
  perform sysadmin.log('market_refresh', null, null, '{}');
  return 4;
end $$;

-- An empty choice clears it
create function public.platform_market_choose(p_country text, p_choice text, p_note text) returns void language plpgsql security definer set search_path to '' as $$
declare v_admin uuid := sysadmin.require_admin(); v_note text := nullif(btrim(p_note), '');
begin
  if not exists (select 1 from accounting.country_packs where country = p_country) then raise exception 'We do not know that country'; end if;
  if nullif(p_choice, '') is null then delete from platform.market_choices where country = p_country;
  else
    if p_choice not in ('go', 'prepare', 'no') then raise exception 'Choose go, prepare or not now'; end if;
    if length(v_note) > 500 then raise exception 'Keep the note under 500 letters'; end if;
    insert into platform.market_choices (country, choice, note, set_by) values (p_country, p_choice, v_note, v_admin)
      on conflict (country) do update set choice = excluded.choice, note = excluded.note, set_by = excluded.set_by, set_at = now();
  end if;
  perform sysadmin.log('market_choice', null, null, jsonb_build_object('country', p_country, 'choice', nullif(p_choice, ''), 'note', v_note));
end $$;

do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig, n.nspname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'platform' and p.proname in ('market_needs_lawyer', 'market_law', 'market_between', 'market_rows', 'market_send', 'market_save', 'market_snapshot', 'market_collect'))
      or (n.nspname = 'public' and p.proname in ('platform_trends', 'platform_trends_refresh', 'platform_market_choose')) loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.nspname = 'public' then execute format('grant execute on function %s to authenticated', f.sig); end if;
  end loop;
end $$;

select cron.schedule('platform-market-send', '25 5 * * 1', 'select platform.market_send()');
select cron.schedule('platform-market-collect', '32 5 * * 1', 'select platform.market_collect()');
