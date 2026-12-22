-- 9290 Quote and proforma lines are always a list.
--
-- Test data loaded straight into the tables in November 2026 saved '{}' as the lines. That crashed the quote and proforma pages,
-- and everything that reads lines (customer's quote link, signing, invoicing). The app itself has always saved a list.
-- Repairs only the empty '{}' rows; anything else that isn't a list stops the migration, so nothing is lost.
-- Rollback: supabase/rollback/9290_document_lines_are_lists_down.sql

set local lock_timeout = '5s';

-- The repair is not a new version of the quote
alter table crm.quotes disable trigger revenue_quote_version;
update crm.quotes set line_items = '[]'::jsonb where line_items = '{}'::jsonb;
alter table crm.quotes enable trigger revenue_quote_version;

update revenue.quote_versions set line_items = '[]'::jsonb where line_items = '{}'::jsonb;
update accounting.proformas set line_items = '[]'::jsonb where line_items = '{}'::jsonb;

alter table crm.quotes add constraint quotes_lines_are_a_list check (jsonb_typeof(line_items) = 'array');
alter table revenue.quote_versions add constraint quote_versions_lines_are_a_list check (jsonb_typeof(line_items) = 'array');
alter table accounting.proformas add constraint proformas_lines_are_a_list check (jsonb_typeof(line_items) = 'array');
