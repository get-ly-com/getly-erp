-- 4692: the daily watchdog (4691) also catches jobs that stopped running altogether.
--
-- platform.cron_failure_watch() now raises, besides crashes:
--   stalled:<job>   an active job scheduled daily or more often whose last run is more than
--                   26 hours old. Jobs with no run at all in cron's history (about 7 days kept)
--                   are skipped, so a newly added job does not alarm on its first day.
--   switched-off:<job>  a job that reported to platform.job_outcomes in the last 40 days but is
--                   now paused or missing from cron.
-- Each goes through platform.note_job_run as 0 ok / 1 failed, so it alarms once a day until fixed.

CREATE OR REPLACE FUNCTION platform.cron_failure_watch()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE j record; j_err jsonb; n int := 0;
BEGIN
  -- 1. crashes cron itself recorded in the last 24 hours
  FOR j IN
    SELECT c.jobname,
           count(*) FILTER (WHERE d.status = 'succeeded') AS ok,
           count(*) FILTER (WHERE d.status = 'failed') AS failed
      FROM cron.job c
      JOIN cron.job_run_details d ON d.jobid = c.jobid
     WHERE c.active AND d.start_time > now() - interval '24 hours'
       AND c.jobname <> 'cron-failure-watch'
     GROUP BY c.jobname
    HAVING count(*) FILTER (WHERE d.status = 'failed') > 0
  LOOP
    SELECT coalesce(jsonb_object_agg(x.msg, x.k), '{}'::jsonb) INTO j_err
      FROM (SELECT left(coalesce(d.return_message, 'unknown'), 150) AS msg, count(*) AS k
              FROM cron.job c JOIN cron.job_run_details d ON d.jobid = c.jobid
             WHERE c.jobname = j.jobname AND d.status = 'failed' AND d.start_time > now() - interval '24 hours'
             GROUP BY 1) x;
    PERFORM platform.note_job_run('cron:' || j.jobname, j.ok::int, j.failed::int, j_err);
    n := n + 1;
  END LOOP;

  -- 2. daily-or-more-often jobs that have stopped running
  FOR j IN
    SELECT c.jobname, max(d.start_time) AS last_run
      FROM cron.job c
      JOIN cron.job_run_details d ON d.jobid = c.jobid
     WHERE c.active AND c.jobname <> 'cron-failure-watch'
       AND split_part(c.schedule, ' ', 3) = '*' AND split_part(c.schedule, ' ', 4) = '*'
       AND split_part(c.schedule, ' ', 5) = '*'
     GROUP BY c.jobname
    HAVING max(d.start_time) < now() - interval '26 hours'
  LOOP
    PERFORM platform.note_job_run('stalled:' || j.jobname, 0, 1,
      jsonb_build_object('No run since ' || to_char(j.last_run AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI') || ' UTC', 1));
    n := n + 1;
  END LOOP;

  -- 3. jobs that were reporting but are now paused or removed
  FOR j IN
    SELECT DISTINCT o.job
      FROM platform.job_outcomes o
     WHERE o.ran_at > now() - interval '40 days'
       AND o.job !~ '^(cron|stalled|switched-off):'
       AND NOT EXISTS (SELECT 1 FROM cron.job c WHERE c.jobname = o.job AND c.active)
  LOOP
    PERFORM platform.note_job_run('switched-off:' || j.job, 0, 1,
      jsonb_build_object('Paused or removed from the schedule', 1));
    n := n + 1;
  END LOOP;
  RETURN n;
END $function$;

REVOKE ALL ON FUNCTION platform.cron_failure_watch() FROM PUBLIC, anon, authenticated;
