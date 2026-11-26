-- 500: integrations.job_status() read cron.job_run_details (~100k rows, no index we can add:
-- table is owned by supabase_admin) with 8 separate seq scans (a LATERAL "latest run" plus a
-- "failed today" count per job). Rewritten as one scan with window functions. Same signature,
-- same output keys and ordering. Called by integrations.overview() (Integrations page).
CREATE OR REPLACE FUNCTION integrations.job_status()
RETURNS json
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path = ''
AS $$
  WITH jobs AS (
    SELECT j.jobid, j.jobname, j.schedule, j.active FROM cron.job j
    WHERE j.jobname IN ('integrations-webhooks', 'integrations-cleanup', 'crm-automations', 'analytics-snapshots')
  ), runs AS (
    SELECT d.jobid, d.status, d.start_time, d.return_message,
      row_number() OVER (PARTITION BY d.jobid ORDER BY d.start_time DESC) AS rn,
      count(*) FILTER (WHERE d.status = 'failed' AND d.start_time > now() - interval '1 day')
        OVER (PARTITION BY d.jobid) AS failed_today
    FROM cron.job_run_details d
    WHERE d.jobid IN (SELECT jobid FROM jobs)
  )
  SELECT coalesce(json_agg(r ORDER BY r.name), '[]'::json) FROM (
    SELECT j.jobname AS name, j.schedule, j.active,
      CASE j.jobname
        WHEN 'integrations-webhooks' THEN 'Sends queued webhook events and retries failed ones'
        WHEN 'integrations-cleanup' THEN 'Deletes webhook, API and incoming webhook logs older than 30 days, and old job history'
        WHEN 'crm-automations' THEN 'Runs time-based CRM rules and task reminders, and deletes alerts older than 90 days'
        WHEN 'analytics-snapshots' THEN 'Saves a daily copy of key numbers (money owed, pipeline, stock, staff) for trends'
      END AS description,
      last.status AS last_status, last.start_time AS last_run,
      CASE WHEN last.status = 'failed' THEN left(last.return_message, 200) END AS last_error,
      coalesce(last.failed_today, 0) AS failed_today
    FROM jobs j
    LEFT JOIN runs last ON last.jobid = j.jobid AND last.rn = 1
  ) r;
$$;
