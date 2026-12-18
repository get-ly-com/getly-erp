-- 8620: run 15 light every-minute jobs one after another in ONE scheduler connection instead of 15.
-- Why: pg_cron opens a new connection per job; 23 jobs starting in the same second on the small server made each
-- take ~1 s (work itself 0.07-0.46 s) and slowed the API's schema reload, which caused app-wide 503s (2026-12-18).
-- Each job still runs in its own transaction (COMMIT after each), and a failure is logged and skipped, so one bad
-- job cannot stop the others. Sending jobs (campaigns, push, WhatsApp, SMS, chat email, message hub, journeys) and
-- the sandbox procedure stay as their own cron jobs on purpose.
-- Undo: select cron.unschedule('minute-batch');
--       select cron.alter_job(jobid, active := true) from cron.job where jobname in (select jobname from sysadmin.minute_batch);

CREATE TABLE IF NOT EXISTS sysadmin.minute_batch (
  jobname  TEXT PRIMARY KEY,
  command  TEXT NOT NULL CHECK (command ~ '^select [a-z_]+\.[a-z_]+\(\)$'),
  position INT NOT NULL,
  enabled  BOOLEAN NOT NULL DEFAULT true
);
ALTER TABLE sysadmin.minute_batch ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON sysadmin.minute_batch FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS sysadmin.minute_batch_errors (
  id      BIGSERIAL PRIMARY KEY,
  at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  jobname TEXT NOT NULL,
  error   TEXT NOT NULL
);
ALTER TABLE sysadmin.minute_batch_errors ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON sysadmin.minute_batch_errors FROM PUBLIC, anon, authenticated;
CREATE INDEX IF NOT EXISTS idx_minute_batch_errors_at ON sysadmin.minute_batch_errors (at DESC);

INSERT INTO sysadmin.minute_batch (jobname, command, position) VALUES
  ('support-view-expire',      'select sysadmin.support_expire()',              1),
  ('core-elevation-expiry',    'select core.elevation_tick()',                  2),
  ('core-event-bus',           'select core.bus_tick()',                        3),
  ('integrations-webhooks',    'select integrations.process_queue()',           4),
  ('integrations-flows',       'select integrations.flow_tick()',               5),
  ('fbr-queue',                'select einvoice.fbr_kick()',                    6),
  ('gst-irp-queue',            'select einvoice.gst_kick()',                    7),
  ('myinvois-queue',           'select einvoice.my_kick()',                     8),
  ('direct-einvoice-queue',    'select einvoice.direct_kick()',                 9),
  ('shopify-stock-push',       'select planning.shopify_stock_push()',         10),
  ('marketing-growth',         'select marketing.growth_cron()',               11),
  ('portability-export-work',  'select accounting.portability_export_work()',  12),
  ('platform-lifecycle-erase', 'select platform.lifecycle_erase_work()',       13),
  ('knowledge-index',          'select core.knowledge_index_tick()',           14),
  ('iot-jobs',                 'select iot.run_jobs()',                        15)
ON CONFLICT (jobname) DO UPDATE SET command = EXCLUDED.command, position = EXCLUDED.position;

-- Called by pg_cron at top level (CALL), so COMMIT between jobs is allowed.
CREATE OR REPLACE PROCEDURE sysadmin.run_minute_batch()
LANGUAGE plpgsql  -- no SET clause: a procedure with one cannot COMMIT; every name below is schema-qualified
AS $$
DECLARE
  r RECORD;
  v_cmds TEXT[];
  v_names TEXT[];
  i INT;
BEGIN
  SELECT array_agg(command ORDER BY position), array_agg(jobname ORDER BY position)
    INTO v_cmds, v_names FROM sysadmin.minute_batch WHERE enabled;
  COMMIT;
  IF v_cmds IS NULL THEN RETURN; END IF;
  FOR i IN 1 .. cardinality(v_cmds) LOOP
    BEGIN
      EXECUTE v_cmds[i];
    EXCEPTION WHEN OTHERS THEN
      INSERT INTO sysadmin.minute_batch_errors (jobname, error) VALUES (v_names[i], left(SQLERRM, 1000));
    END;
    COMMIT;
  END LOOP;
  DELETE FROM sysadmin.minute_batch_errors WHERE at < now() - interval '14 days';
  COMMIT;
END;
$$;
REVOKE ALL ON PROCEDURE sysadmin.run_minute_batch() FROM PUBLIC, anon, authenticated;

-- Switch over: pause the 15 separate jobs, then schedule the batch.
SELECT cron.alter_job(j.jobid, active := false)
  FROM cron.job j JOIN sysadmin.minute_batch b ON b.jobname = j.jobname
 WHERE j.active;
SELECT cron.schedule('minute-batch', '* * * * *', 'CALL sysadmin.run_minute_batch()');
