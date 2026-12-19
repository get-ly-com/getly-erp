-- Rollback: 6941_attach_pricing
-- Removes attach pricing feature

-- Drop functions
drop function if exists sysadmin.get_module_price(uuid, text, text) cascade;
drop function if exists sysadmin.attach_module(uuid, text, numeric) cascade;
drop function if exists sysadmin.unattach_module(uuid, text) cascade;
drop function if exists sysadmin.list_module_pricing(uuid) cascade;

-- Drop table
drop table if exists sysadmin.module_attach_pricing cascade;

-- Remove columns from subscriptions
alter table if exists billing.subscriptions
  drop column if exists attach_modules,
  drop column if exists module_pricing_updated_at;
