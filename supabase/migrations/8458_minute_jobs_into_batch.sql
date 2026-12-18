-- 8458 (applied live 2026-12-18 by SQL): chat was slow (3-6 s) because 11 every-minute cron jobs fired at once.
-- Moves 9 of them into sysadmin.minute_batch, which runs its jobs one after another on one connection.
-- sandbox-copy-worker stays on its own (it is a CALL with its own commits).
-- Undo: delete the 9 rows from sysadmin.minute_batch and cron.schedule each job again '* * * * *' with its old command.
with moved as (
  select j.jobname, 'select ' || substring(lower(j.command) from '([a-z_]+\.[a-z_]+\(\))') cmd, 100 + row_number() over (order by j.jobname) pos
  from cron.job j where j.active and j.schedule = '* * * * *'
   and j.jobname in ('discuss-reminders','marketing-campaigns','marketing-push','marketing-whatsapp','marketing-sms',
                     'marketing-journeys','chat-email-send','messages-hub','discuss-scheduled')
   and not exists (select 1 from sysadmin.minute_batch b where b.jobname = j.jobname)),
ins as (insert into sysadmin.minute_batch (jobname, command, position, enabled) select jobname, cmd, pos, true from moved returning jobname)
select jobname, cron.unschedule(jobname) from ins;

-- Part 2: every 5 minutes ~25 jobs started in the same second and slowed each other to 9-11 s
-- (a chat request took 29 s). Jobs on */5, */10, */15, */30 now start on spread-out minutes; same frequency.
-- Undo: cron.alter_job(jobid, schedule := '*/N * * * *') for each.
with j as (
  select jobid, (substring(schedule from '^\*/(\d+) '))::int n,
         row_number() over (partition by schedule order by jobname) rn
  from cron.job where active and schedule ~ '^\*/(5|10|15|30) \* \* \* \*$'),
s as (select jobid, (select string_agg(m::text, ',') from generate_series(1 + (rn - 1) % (n - 1), 59, n) m) || ' * * * *' new_schedule from j)
select cron.alter_job(jobid, schedule := new_schedule) from s;
