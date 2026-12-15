-- Undo 4913. First stop any follow-up that was switched on, then drop the new functions.
-- save_agent_policy and agent_queue_drafts keep 4913's small edits (harmless once the list is gone,
-- so restore them from 4913's anchors by hand if a clean copy is needed).
UPDATE brain.agent_policies SET mode = 'suggest', updated_at = now()
 WHERE agent = ANY ('{receipt_chase,docchase,bookings,quotes,stale_deal,chase}') AND mode = 'auto';
DROP FUNCTION IF EXISTS planning.follow_ups_list(uuid);
DROP FUNCTION IF EXISTS planning.save_follow_up(uuid, text, boolean, integer);
CREATE OR REPLACE FUNCTION planning.follow_up_agents()
RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$ SELECT '{}'::text[] $$;
