-- Undo 1668 (CRM agents). Quotes, to-dos and queued emails already made by approvals stay; they are ordinary records.
delete from planning.agent_registry where key in ('quote_expiry', 'renewal_quote', 'stale_deal');
drop function if exists planning.approve_quote_expiry(uuid, uuid);
drop function if exists planning.approve_renewal_quote(uuid, uuid);
drop function if exists planning.approve_stale_deal(uuid, uuid);
drop function if exists planning.scan_quote_expiry(uuid);
drop function if exists planning.scan_renewal_quote(uuid);
drop function if exists planning.scan_stale_deal(uuid);
drop function if exists planning.quote_expiry_candidates(uuid);
drop function if exists planning.renewal_quote_candidates(uuid);
drop function if exists planning.renewal_quote_item(uuid, text, uuid, int, text, date, text, uuid, uuid, text, text, jsonb, jsonb, text, uuid, text);
drop function if exists planning.stale_deal_candidates(uuid);
drop function if exists planning.crm_queue_email(uuid, uuid, text, text, text, text, text, text);
drop function if exists planning.crm_email_ok(uuid, text);
drop function if exists planning.crm_proposal(uuid, uuid, text);
delete from supabase_migrations.schema_migrations where name = '1668_crm_agents';
notify pgrst, 'reload schema';
