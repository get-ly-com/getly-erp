-- 8739: remove the 8706 cold-email prototype.
-- It never sent mail (rows were only marked 'sent'), its dashboard could not load,
-- and its webhooks had no auth. Live data at removal: 10 seed cities, 5 seed objection
-- replies, nothing else. No cron jobs referenced it.
-- Outreach to discovered prospects goes through crm sequences (see 8740).
DROP SCHEMA IF EXISTS cold_email CASCADE;
