-- Undo 8900. Roll back the screens and accounting-service first: they send salesperson_id.
-- The targets in crm.targets stay. Who sold each invoice (salesperson_id) and the target settings are lost.
drop trigger if exists a_salesperson on accounting.invoices;
drop trigger if exists zz_invoice_salesperson on crm.quotes;
drop trigger if exists zz_invoice_salesperson on inventory.van_sales;
drop trigger if exists zz_invoice_salesperson on commerce.orders;
drop function if exists crm.sales_targets_year(uuid, int), crm.target_plan(uuid, uuid), crm.save_sales_targets(uuid, int, jsonb),
  crm.save_target_settings(uuid, text, numeric, numeric), crm.st8900_invoices(uuid, date, date), crm.st8900_scope(uuid),
  crm.quote_invoice_salesperson(), inventory.van_sale_salesperson(), commerce.order_invoice_salesperson(), accounting.invoice_salesperson(),
  accounting.salesperson_ok(uuid, uuid), accounting.can_move_sales_credit(uuid);
drop table if exists crm.target_settings;
drop index if exists accounting.idx_invoices_salesperson;
alter table accounting.invoices drop column if exists salesperson_id;
