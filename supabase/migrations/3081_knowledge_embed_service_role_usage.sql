-- 3081: the knowledge-embed edge function connects as service_role, which had no usage on schema core.
-- Usage only lets it see the schema; it can still run just the two functions granted to it in 3080
-- (knowledge_embed_queue, knowledge_embed_save), both of which also check the cron secret.
grant usage on schema core to service_role;
