-- 8763: Turn the two access-expiry timers back on, every 5 minutes.
--
-- Found 2026-12-22: on 2026-12-18 (~08:23 UTC) 15 every-minute cron jobs were switched off to cut database load
-- during the schema-cache outages. Two of them end temporary access:
--   core-elevation-expiry  -> core.elevation_tick(): puts a temporary admin/accountant back to their own role
--   support-view-expire    -> sysadmin.support_expire(): closes ErpJoy support sessions inside a customer company
-- With them off, an expired elevation or support session stayed open until someone happened to call the
-- matching functions for that company. At the time of this fix none were open (0 elevations, 0 open support
-- sessions), so nobody kept access they should not have.
--
-- Both are small (elevation_tick averaged ~0.3 s over 4,623 runs). Every 5 minutes keeps load low; access
-- now ends at most 5 minutes late.

select cron.alter_job(jobid, schedule := '*/5 * * * *', active := true)
  from cron.job where jobname in ('core-elevation-expiry', 'support-view-expire');
