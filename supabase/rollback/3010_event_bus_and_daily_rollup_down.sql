-- Undo 3010 (event bus and daily rollup). Removes the two schedules, the trigger on core.events, the new
-- functions and tables, and every subscription, delivery and daily row in them. core.events, the webhooks
-- and their deliveries are left as they are.
select cron.unschedule(jobid) from cron.job where jobname in ('core-event-bus', 'analytics-daily-rollup');
drop trigger if exists bus_fanout on core.events;
drop function if exists core.bus_replay(uuid, uuid, timestamptz, timestamptz, uuid);
drop function if exists core.bus_retry(uuid, uuid);
drop function if exists core.bus_log(uuid, uuid, text);
drop function if exists core.bus_delete(uuid, uuid);
drop function if exists core.bus_save(uuid, uuid, text, text[], text, uuid, boolean);
drop function if exists core.bus_overview(uuid);
drop function if exists core.bus_tick();
drop function if exists core.bus_fanout();
drop table if exists core.event_deliveries;
drop table if exists core.event_subscriptions;
drop table if exists core.event_handlers;
drop function if exists core.bus_h_record_check(uuid, jsonb);
drop function if exists core.bus_h_notify_managers(uuid, jsonb);
drop function if exists core.bus_matches(text[], text);
drop function if exists analytics.rollup_rebuild(uuid);
drop function if exists analytics.rollup_series(uuid, date, date);
drop function if exists analytics.rollup_all();
drop function if exists analytics.rollup_refresh(uuid, date, date);
drop table if exists analytics.daily_rollup;
delete from supabase_migrations.schema_migrations where name = '3010_event_bus_and_daily_rollup';
notify pgrst, 'reload schema';
