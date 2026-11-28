-- Undo 3060 (group overview, transfer pricing notes, group approvals). Removes the approval trigger, the new
-- functions and the three new tables with their rows; existing group, intercompany and consolidation data is untouched.
drop trigger if exists guard_group_approval_limit on accounting.intercompany_entries;
drop function if exists accounting.guard_group_approval_limit();
drop function if exists accounting.decide_group_request(uuid, uuid, boolean, text);
drop function if exists accounting.request_group_intercompany(uuid, jsonb);
drop function if exists accounting.group_request_post(accounting.group_requests);
drop function if exists accounting.save_group_approval_limit(uuid, numeric);
drop function if exists accounting.delete_transfer_pricing(uuid, uuid);
drop function if exists accounting.save_transfer_pricing(uuid, uuid, jsonb);
drop function if exists accounting.group_entities_overview(uuid);
drop function if exists accounting.group_open_intercompany(uuid);
drop function if exists accounting.group_next_tax_return(text);
drop function if exists accounting.group_amount_of(uuid, text, numeric, date);
drop function if exists accounting.group_company_currency(uuid);
drop table if exists accounting.group_requests;
drop table if exists accounting.group_settings;
drop table if exists accounting.group_transfer_pricing;
delete from supabase_migrations.schema_migrations where name = '3060_group_entities_overview';
notify pgrst, 'reload schema';
