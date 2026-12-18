-- 8501 Event catalog: the list of events a company can send out, what each means, which fields it carries,
-- and a sample. The sample is the company's own latest event of that type when there is one, else an
-- empty record with the real field names. Read by owners and admins through core.bus_catalog.

create table if not exists core.event_catalog (
  event_type   text primary key check (event_type ~ '^[a-z][a-z0-9_]*\.[a-z][a-z0-9_]*$'),
  module       text not null,
  entity_table text,
  label        text not null,
  description  text not null
);
alter table core.event_catalog enable row level security;
-- Samples and 30-day counts per type
create index if not exists events_tenant_type_time on core.events (tenant_id, event_type, occurred_at desc);
revoke all on core.event_catalog from public, anon, authenticated;

-- Record changes from 8500
insert into core.event_catalog (event_type, module, entity_table, label, description)
select v.entity || '.' || a.act, v.module, v.tbl,
  v.noun || ' ' || a.act,
  case a.act
    when 'created' then 'A ' || lower(v.noun) || ' was added. Carries the full record.'
    when 'updated' then 'A ' || lower(v.noun) || ' was changed. Carries the record, the changed fields and their old values.'
    else 'A ' || lower(v.noun) || ' was deleted. Carries the record as it was.'
  end
from (values
  ('customer', 'Sales', 'accounting.customers', 'Customer'),
  ('supplier', 'Purchasing', 'accounting.vendors', 'Supplier'),
  ('invoice', 'Sales', 'accounting.invoices', 'Invoice'),
  ('bill', 'Purchasing', 'accounting.bills', 'Bill'),
  ('credit_note', 'Sales', 'accounting.credit_notes', 'Credit note'),
  ('payment', 'Accounting', 'accounting.payments', 'Payment'),
  ('po', 'Purchasing', 'accounting.purchase_orders', 'Purchase order'),
  ('contact', 'CRM', 'crm.contacts', 'Contact'),
  ('company', 'CRM', 'crm.companies', 'Company'),
  ('lead', 'CRM', 'crm.leads', 'Lead'),
  ('deal', 'CRM', 'crm.deals', 'Deal'),
  ('quote', 'Sales', 'crm.quotes', 'Quote'),
  ('product', 'Inventory', 'inventory.items', 'Product'),
  ('stock_move', 'Inventory', 'inventory.movements', 'Stock movement'),
  ('employee', 'HR', 'hr.employees', 'Employee'),
  ('leave', 'HR', 'hr.leave_requests', 'Leave request'),
  ('order', 'Sales', 'revenue.orders', 'Sales order'),
  ('shop_order', 'Shop', 'commerce.orders', 'Shop order'),
  ('job', 'Field service', 'field.jobs', 'Job'),
  ('booking', 'Bookings', 'scheduler.bookings', 'Booking'),
  ('project', 'Projects', 'projects.projects', 'Project'),
  ('task', 'Projects', 'projects.tasks', 'Task'),
  ('ticket', 'Support', 'chat.tickets', 'Support ticket')
) v(entity, module, tbl, noun)
cross join (values ('created'), ('updated'), ('deleted')) a(act)
on conflict (event_type) do update set module = excluded.module, entity_table = excluded.entity_table,
  label = excluded.label, description = excluded.description;

-- Business moments that already existed before 8500
insert into core.event_catalog (event_type, module, entity_table, label, description) values
  ('invoice.sent', 'Sales', 'accounting.invoices', 'Invoice sent', 'An invoice was sent to the customer.'),
  ('invoice.paid', 'Sales', 'accounting.invoices', 'Invoice paid', 'An invoice is fully paid.'),
  ('invoice.void', 'Sales', 'accounting.invoices', 'Invoice voided', 'An invoice was voided.'),
  ('bill.open', 'Purchasing', 'accounting.bills', 'Bill approved', 'A bill was approved and is waiting to be paid.'),
  ('bill.void', 'Purchasing', 'accounting.bills', 'Bill voided', 'A bill was voided.'),
  ('payment.received', 'Accounting', 'accounting.payments', 'Payment received', 'Money came in from a customer.'),
  ('payment.made', 'Accounting', 'accounting.payments', 'Payment made', 'Money went out to a supplier.'),
  ('payment.voided', 'Accounting', 'accounting.payments', 'Payment voided', 'A payment was voided.'),
  ('po.approved', 'Purchasing', 'accounting.purchase_orders', 'Purchase order approved', 'A purchase order was approved.'),
  ('po.received', 'Purchasing', 'procure.receipts', 'Goods received', 'Goods on a purchase order arrived.'),
  ('po.billed', 'Purchasing', 'accounting.purchase_orders', 'Purchase order billed', 'A bill was made for a purchase order.'),
  ('quote.sent', 'Sales', 'crm.quotes', 'Quote sent', 'A quote was sent to the customer.'),
  ('quote.accepted', 'Sales', 'crm.quotes', 'Quote accepted', 'The customer accepted a quote.'),
  ('quote.declined', 'Sales', 'crm.quotes', 'Quote declined', 'The customer declined a quote.'),
  ('order.confirmed', 'Sales', 'revenue.orders', 'Order confirmed', 'A sales order was confirmed.'),
  ('job.completed', 'Field service', 'field.jobs', 'Job completed', 'A field job was finished.'),
  ('job.invoiced', 'Field service', 'field.jobs', 'Job invoiced', 'A field job was invoiced.'),
  ('stock.low', 'Inventory', 'inventory.items', 'Stock low', 'A product fell to its reorder level.'),
  ('request.approved', 'Purchasing', 'procure.requests', 'Purchase request approved', 'A purchase request was approved.'),
  ('request.rejected', 'Purchasing', 'procure.requests', 'Purchase request rejected', 'A purchase request was rejected.')
on conflict (event_type) do update set module = excluded.module, entity_table = excluded.entity_table,
  label = excluded.label, description = excluded.description;

-- The catalog for one company: every listed event, plus any other event type the company produced in the
-- last 90 days, each with its field names and a sample.
create or replace function core.bus_catalog(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  return (select coalesce(json_agg(r order by r.module, r.event_type), '[]'::json) from (
    select x.event_type, coalesce(c.module, 'Other') as module, coalesce(c.label, x.event_type) as label,
      coalesce(c.description, 'Sent by the system when this happens.') as description,
      c.entity_table,
      (select json_agg(col.column_name order by col.ordinal_position) from information_schema.columns col
        where c.entity_table is not null and col.table_schema = split_part(c.entity_table, '.', 1)
          and col.table_name = split_part(c.entity_table, '.', 2)
          and col.column_name !~* '(^|_)(token|secret|password|passcode|hash|salt|iban|cvv|pin)(_|$)|bank_account|account_number|card_number') as fields,
      (select e.payload from core.events e where e.tenant_id = p_tenant and e.event_type = x.event_type
        order by e.occurred_at desc limit 1) as sample,
      (select count(*) from core.events e where e.tenant_id = p_tenant and e.event_type = x.event_type
        and e.occurred_at > now() - interval '30 days') as last_30_days
    from (
      select k.event_type from core.event_catalog k
      union
      select distinct e.event_type from core.events e where e.tenant_id = p_tenant and e.occurred_at > now() - interval '90 days'
    ) x
    left join core.event_catalog c on c.event_type = x.event_type
  ) r);
end;
$$;
revoke all on function core.bus_catalog(uuid) from public, anon;
grant execute on function core.bus_catalog(uuid) to authenticated;
