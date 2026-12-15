drop function if exists crm.g8230_account_tree(uuid, uuid);
drop function if exists crm.g8230_set_parent(uuid, uuid, uuid);
drop function if exists crm.g8230_member(uuid, boolean);
drop index if exists crm.idx_crm_companies_parent;
alter table crm.companies drop constraint if exists companies_parent_not_self;
alter table crm.companies drop column if exists parent_company_id;
