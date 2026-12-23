\set ON_ERROR_STOP on
begin;
set local client_min_messages = warning;
create function pg_temp.ok(p boolean, what text) returns void language plpgsql as $$ begin if p is not true then raise exception 'FAILED: %', what; end if; raise info 'ok  %', what; end $$;
create function pg_temp.fails(q text, pattern text, what text) returns void language plpgsql as $$ begin
  begin execute q; exception when others then if sqlerrm ~* pattern then raise info 'ok  %', what; return; end if; raise exception 'FAILED: % (got: %)', what, sqlerrm; end;
  raise exception 'FAILED: % (nothing was refused)', what; end $$;
create function pg_temp.y(int) returns int language sql as $$ select extract(year from now())::int + $1 $$;
create function pg_temp.pack(p_country text, p_einv jsonb, p_status text default 'verified') returns void language sql as $$
  insert into accounting.country_packs (country, name, status, pack) values (p_country, 'Land ' || p_country, p_status, jsonb_build_object('einvoicing', p_einv));
  insert into core.country_packs values (p_country, 'Europe') $$;
create function pg_temp.fact(p_country text, p_metric text, p_year int, p_value numeric) returns void language sql as $$ insert into platform.market_facts values (p_country, p_metric, pg_temp.y(p_year), p_value) $$;
create function pg_temp.r(p_country text) returns platform.market_history language sql as $$ select r.country, current_date, r.score, r.signal from platform.market_rows(current_date) r where r.country = p_country $$;
create function pg_temp.part(p_country text, p_part text) returns jsonb language sql as $$ select parts->p_part from platform.market_rows(current_date) where country = p_country $$;
create function pg_temp.wb(p_rows jsonb) returns text language sql as $$ select jsonb_build_array('{"page": 1}'::jsonb, (select jsonb_agg(jsonb_build_object('country', jsonb_build_object('id', x->>0), 'date', x->>1, 'value', x->2)) from jsonb_array_elements(p_rows) x))::text $$;

-- The law part
\set D '''2026-12-23''::date'
select pg_temp.ok((platform.market_law('{"mandate": "phased", "phases": [{"who": "Pilot and voluntary", "live": "2027-01-01"}, {"who": "Government entities", "live": "2027-02-01"}, {"who": "Small", "live": "2027-09-01"}]}', true, :D)) @> '{"points": 30, "dates": [{"date": "2027-09-01", "who": "Small"}]}', 'pilots and government dates do not count');
select pg_temp.ok((platform.market_law('{"mandate": "live", "waves": [{"deadline": "2025-01-01", "threshold": 9}, {"deadline": "2027-02-01", "threshold": 5}]}', true, :D)->>'points')::int = 35, 'a wave within six months scores full');
select pg_temp.ok(platform.market_law('{"mandate": "live", "waves": [{"deadline": "2027-02-01", "threshold": 187500}]}', true, :D)->'dates'->0->>'who' = 'Yearly revenue above 187,500 in local money', 'a wave says who it is for');
select pg_temp.ok((platform.market_law('{"mandate": "planned", "from": "2029-04-01"}', true, :D)->>'points')::int = 8, 'a law two years or more away scores little');
select pg_temp.ok((platform.market_law('{"mandate": "live", "from": "2026-09-01"}', true, :D)->>'points')::int = 25, 'a law that just started still counts');
select pg_temp.ok((platform.market_law('{"mandate": "live", "from": "2011-01-01"}', true, :D)->>'points')::int = 8, 'an old law scores little');
select pg_temp.ok((platform.market_law('{"mandate": "planned"}', true, :D)->>'points')::int = 5, 'planned without a date scores a little');
select pg_temp.ok((platform.market_law('{"mandate": "none"}', true, :D)->>'points')::int = 0, 'no law scores nothing');
select pg_temp.ok(platform.market_law('{"mandate": "live", "from": "2027-01-01"}', false, :D)->'points' = 'null' and platform.market_law('{"mandate": "unknown"}', true, :D)->'points' = 'null' and platform.market_law(null, true, :D)->'points' = 'null', 'an unchecked or silent pack is unknown, not zero');
select pg_temp.ok((platform.market_law('{"mandate": "live", "from": "soon", "phases": null}', true, :D)->>'points')::int = 5, 'a date that is no date is ignored');

-- Scores and signals
select pg_temp.pack(c, jsonb_build_object('mandate', 'planned', 'from', current_date + 90), s) from (values ('AA', 'verified'), ('BB', 'starter'), ('RU', 'verified'), ('CC', 'verified')) x(c, s);
select pg_temp.pack('DD', '{"mandate": "none"}');
select pg_temp.fact(c, 'forecast', 1, 6), pg_temp.fact(c, 'gdp', -1, 1e13), pg_temp.fact(c, 'firms', -2, 110000), pg_temp.fact(c, 'firms', -3, 100000) from unnest(array['AA', 'BB', 'RU', 'DD']) c;
select pg_temp.ok((pg_temp.r('AA')).score = 90 and (pg_temp.r('AA')).signal = 'go', 'full marks but no sign-ups is 90 and a go');
select pg_temp.ok((pg_temp.r('BB')).score = 85 and (pg_temp.r('BB')).signal = 'watch', 'an unchecked country pack stays on watch, however good the score');
select pg_temp.ok((pg_temp.r('RU')).signal = 'lawyer', 'a sanctioned country is never a go');
select pg_temp.ok((pg_temp.r('DD')).score = 55 and (pg_temp.r('DD')).signal = 'prepare', 'a good economy with no reason to buy now is not a go');
select pg_temp.ok((pg_temp.r('CC')).score is null and (pg_temp.r('CC')).signal = 'unknown', 'too few facts gives no score');
select pg_temp.fact('CC', 'firms', -6, 5000), pg_temp.fact('CC', 'growth', -1, 3), pg_temp.fact('CC', 'forecast', 0, 9);
select pg_temp.ok(pg_temp.part('CC', 'growth') @> '{"value": 9, "forecast": true}' and pg_temp.part('AA', 'growth') @> '{"value": 6}', 'next year''s forecast first, then this year''s, so January does not empty the page');
delete from platform.market_facts where country = 'CC' and metric = 'forecast';
select pg_temp.ok(pg_temp.part('CC', 'firms')->'points' = 'null', 'figures older than five years are not used');
select pg_temp.ok(pg_temp.part('CC', 'growth') @> '{"value": 3, "forecast": false}', 'without a forecast the last real year is used');
select pg_temp.fact('CC', 'firms', -4, 90000);
select pg_temp.ok((pg_temp.r('CC')).score = 74 and (select known from platform.market_rows(current_date) where country = 'CC') = 77, 'a part we do not know is left out of the sum');
delete from platform.market_facts where country = 'CC' and metric = 'firms';
select pg_temp.fact('CC', 'gdp', -1, 0), pg_temp.fact('CC', 'firms', -1, 0);
select pg_temp.ok(pg_temp.part('CC', 'size')->'points' = 'null' and pg_temp.part('CC', 'firms')->'points' = 'null', 'a zero does not break the sum');

-- Our own sign-ups
insert into public.tenants select ('00000000-0000-0000-0000-0000000000' || x)::uuid, x, now() - make_interval(days => d) from (values ('01', 5), ('02', 80), ('03', 91), ('04', 5), ('05', 5), ('dd', 5)) v(x, d);
insert into platform.company_env select id, case name when '04' then 'test' else 'live' end from public.tenants where name <> '01';   -- 01 has no row, and still is a live company
insert into core.tenant_countries select id, 'DD', true from public.tenants where name <> '05';
select pg_temp.ok(pg_temp.part('DD', 'own') @> '{"value": 2, "points": 7}', 'counts live companies of the last 90 days, not test, older or our own');
select pg_temp.ok((pg_temp.r('DD')).signal = 'go', 'our own sign-ups are a reason to go');

-- Who may use it
select set_config('test.user', '00000000-0000-0000-0000-000000000001', true);
select pg_temp.fails(q, 'Not found', 'only platform admins: ' || q) from unnest(array['select public.platform_trends()', 'select public.platform_trends_refresh(true)', 'select public.platform_market_choose(''AA'', ''go'', null)']) q;
select pg_temp.ok(not has_function_privilege('anon', 'public.platform_trends()', 'execute') and has_function_privilege('authenticated', 'public.platform_trends()', 'execute')
  and not has_function_privilege('authenticated', 'platform.market_send()', 'execute') and not has_function_privilege('authenticated', 'platform.market_rows(date)', 'execute')
  and not has_table_privilege('authenticated', 'platform.market_choices', 'select'), 'the inside parts are closed');
insert into sysadmin.admins values ('00000000-0000-0000-0000-000000000001');
select pg_temp.ok((public.platform_trends()->>'signups_without_country')::int = 1 and jsonb_array_length(public.platform_trends()->'markets') = 5, 'the page gets every country and says how many sign-ups gave none');

-- Fetching
select public.platform_trends_refresh(true) as n \gset
select pg_temp.ok(:n = 4 and (select count(*) from net.asked where url like 'https://api.worldbank.org/v2/country/all/indicator/%') = 4, 'asks for four sets of figures');
select public.platform_trends_refresh(true) as n \gset
select pg_temp.ok(:n = 4 and (select count(*) from net.asked) = 4, 'does not ask twice while waiting');
insert into net._http_response select request_id, 200, pg_temp.wb(jsonb_build_array(jsonb_build_array('AA', pg_temp.y(-1)::text, 2e12), jsonb_build_array('1E', pg_temp.y(-1)::text, 5), jsonb_build_array('BB', pg_temp.y(-1)::text, null))), false from platform.market_fetches where metric = 'gdp';
insert into net._http_response select request_id, 500, 'no', false from platform.market_fetches where metric = 'firms';
insert into net._http_response select request_id, 200, '<html>', false from platform.market_fetches where metric = 'growth';
select pg_temp.ok(public.platform_trends_refresh(false) = 1, 'reads what came and waits for the rest');
insert into net._http_response select request_id, null, null, true from platform.market_fetches where metric = 'forecast';
select pg_temp.ok(public.platform_trends_refresh(true) = 0, 'pressing the button again reads the waiting answers and keeps them');
select pg_temp.ok((select value from platform.market_facts where country = 'AA' and metric = 'gdp') = 2e12 and not exists (select 1 from platform.market_facts where country = '1E'), 'saves new figures, only for countries we know');
select pg_temp.ok((select jsonb_object_agg(metric, error) from platform.market_fetches) = '{"gdp": null, "firms": "The World Bank answered with error 500", "growth": "The answer could not be read", "forecast": "The World Bank did not answer"}', 'says what went wrong');
select pg_temp.ok(exists (select 1 from platform.market_facts where country = 'AA' and metric = 'firms'), 'older figures stay after an error');
select pg_temp.fails('select public.platform_trends_refresh(true)', 'few minutes', 'cannot be hammered');
update platform.market_fetches set sent_at = now() - interval '1 minute', error = 'x' where true;
select public.platform_trends_refresh(true) as n \gset
select pg_temp.ok(:n = 4 and (select count(*) from net.asked) = 8, 'after an error a new try is allowed soon');
update platform.market_fetches set request_id = null where true;

-- History and the alert
select pg_temp.ok((select count(*) from platform.market_history where on_date = current_date) = 5 and not exists (select 1 from platform.told), 'the first scores are kept and nobody is told');
update platform.market_history set on_date = current_date - 30, signal = case country when 'AA' then 'prepare' else signal end, score = 40 where true;
select platform.market_snapshot();
select pg_temp.ok((select count(*) from platform.told) = 1 and (select title from platform.told) = 'New market to enter: Land AA', 'admins hear only about new go markets');
select pg_temp.ok((select x->>'before' from jsonb_array_elements(public.platform_trends()->'markets') x where x->>'country' = 'AA') = '40', 'compares with a month ago');
update platform.market_history set on_date = current_date - 50 where on_date = current_date - 30;
select pg_temp.ok((select x->'before' from jsonb_array_elements(public.platform_trends()->'markets') x where x->>'country' = 'AA') = 'null', 'an old score is not called a month ago');
select pg_temp.pack('EE', jsonb_build_object('mandate', 'planned', 'from', current_date + 90));
select pg_temp.fact('EE', 'forecast', 1, 6), pg_temp.fact('EE', 'gdp', -1, 1e13);
delete from platform.market_history where on_date = current_date;
select platform.market_snapshot();
select pg_temp.ok((select count(distinct key) from platform.told) = 2 and exists (select 1 from platform.told where title like '%Land EE%'), 'a second new market on one day, and a new country, are told too');
delete from accounting.country_packs where country = 'EE';
delete from platform.told where true; delete from platform.market_history where on_date = current_date;
select public.platform_market_choose('AA', 'no', ' Too far ');
select platform.market_snapshot();
select pg_temp.ok(not exists (select 1 from platform.told), 'a market set to not now stays quiet');

-- Choices
select pg_temp.ok((select x->>'note' from jsonb_array_elements(public.platform_trends()->'markets') x where x->>'country' = 'AA') = 'Too far', 'keeps the choice and note');
select pg_temp.fails('select public.platform_market_choose(''ZZ'', ''go'', null)', 'know that country', 'refuses an unknown country');
select pg_temp.fails('select public.platform_market_choose(''AA'', ''maybe'', null)', 'Choose go', 'refuses another choice');
select pg_temp.fails('select public.platform_market_choose(''AA'', ''go'', repeat(''x'', 501))', '500', 'refuses a long note');
select public.platform_market_choose('AA', '', null);
select pg_temp.ok(not exists (select 1 from platform.market_choices) and (select count(*) from sysadmin.audit where action = 'market_choice') = 2, 'an empty choice clears it, and both are logged');
rollback;
