drop function if exists hr.opportunity_decide(uuid, uuid, uuid, boolean);
drop function if exists hr.opportunity_interest_set(uuid, uuid, text, boolean);
drop function if exists hr.opportunity_save(uuid, jsonb);
drop function if exists hr.marketplace_overview(uuid);
drop function if exists hr.tm_match(uuid, uuid[]);
drop table if exists hr.opportunity_interest;
drop table if exists hr.opportunities;
