-- Undo 4503. Leads already created stay in the sales desk's CRM; the saved briefs are dropped with the table.
drop function if exists core.request_price(uuid, jsonb);
drop function if exists core.sales_desk();
drop table if exists core.price_requests;
