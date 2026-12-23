-- Undo 9450. The admins' own choices and notes on markets are lost; everything else can be fetched again.
select cron.unschedule('platform-market-send');
select cron.unschedule('platform-market-collect');
drop function public.platform_market_choose(text, text, text), public.platform_trends_refresh(boolean), public.platform_trends();
drop function platform.market_collect(), platform.market_snapshot(), platform.market_save(text, text), platform.market_send(), platform.market_rows(date),
  platform.market_between(numeric, numeric), platform.market_law(jsonb, boolean, date), platform.market_needs_lawyer(text);
drop table platform.market_choices, platform.market_history, platform.market_fetches, platform.market_facts;
