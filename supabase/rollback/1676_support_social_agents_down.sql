-- Undo 1676 (support and social agents). Ticket replies, queued emails, to-dos and social posts already created by
-- approvals stay; they are ordinary records handled on their own screens.
delete from planning.agent_registry where key in ('ticket_reply_draft', 'social_reply_draft', 'social_post_draft');
drop function if exists planning.approve_ticket_reply_draft(uuid, uuid);
drop function if exists planning.approve_social_reply_draft(uuid, uuid);
drop function if exists planning.approve_social_post_draft(uuid, uuid);
drop function if exists planning.scan_ticket_reply_draft(uuid);
drop function if exists planning.scan_social_reply_draft(uuid);
drop function if exists planning.scan_social_post_draft(uuid);
drop function if exists planning.ticket_reply_candidates(uuid);
drop function if exists planning.social_reply_candidates(uuid);
drop function if exists planning.social_post_candidates(uuid);
drop function if exists planning.social_next_free_slot(uuid);
drop function if exists planning.sup_has_blank(text);
drop function if exists planning.sup_fill(text, text, text, text, text);
drop function if exists planning.sup_score(text[], text);
drop function if exists planning.sup_words(text);
drop function if exists planning.sup_proposal(uuid, uuid, text);
delete from supabase_migrations.schema_migrations where name = '1676_support_social_agents';
notify pgrst, 'reload schema';
