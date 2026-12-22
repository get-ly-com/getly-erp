-- Needs safety-setup.sql in front of it
savepoint a;
-- 1. A backup without records must not empty the company
update backup.runs set include_data = false where id = (select run from v);
select pg_temp.fails(format('select core.backup_restore_start(%L, %L, null, null, null, ''rewind'')', t, run), 'files only', 'going back to a files-only backup is refused') from v;
rollback to a;
insert into backup.restores (tenant_id, upload_path, file_name, mode) select t, t || '/uploads/x', 'x', 'rewind' from v;
select planning.backup_srv_claim(pg_temp.k());
select pg_temp.fails(format('select planning.backup_srv_restore_tables(pg_temp.k(), %L, ''[]'', ''[]'', false, now())', id), 'files only', 'and so is an uploaded one') from backup.restores where file_name = 'x';
rollback to a;
-- ... and a list the backup never saw is left alone
select pg_temp.check_it('rewind', 'crm.contacts');
select pg_temp.ok(not exists (select 1 from backup.restore_tables where restore_id = res and tbl = 'crm.contacts') and pg_temp.contacts() > 0, 'a list the backup knows nothing about is not touched') from v;
rollback to a;

-- 2. New customer with an electronic invoicing record: that part can't go back, and it says so before anyone confirms
insert into accounting.customers (id, tenant_id, name) select '00000000-0000-4000-8000-0000000000c1', t, 'Newer customer' from v;
insert into einvoice.buyers (customer_id, tenant_id) select '00000000-0000-4000-8000-0000000000c1', t from v on conflict do nothing;
select pg_temp.check_it('rewind');
select pg_temp.ok(blocked = 1 and newer = 1 and note like '%kept for good%', 'the check says what stands in the way: ' || note) from backup.restore_tables, v where restore_id = res and tbl = 'accounting.customers';
select pg_temp.confirm(array['accounting']);
select pg_temp.step('compare');
select pg_temp.fails('select pg_temp.step(''apply'')', 'kept for good', 'and a restore that is confirmed anyway stops');
select pg_temp.ok(exists (select 1 from einvoice.buyers where customer_id = '00000000-0000-4000-8000-0000000000c1') and exists (select 1 from accounting.customers where id = '00000000-0000-4000-8000-0000000000c1'), 'with everything still there');
rollback to a;

-- 3. The same with a part nobody ticked
insert into accounting.customers (id, tenant_id, name) select '00000000-0000-4000-8000-0000000000c1', t, 'Newer customer' from v;
insert into commerce.loyalty (customer_id, tenant_id) select '00000000-0000-4000-8000-0000000000c1', t from v;
delete from einvoice.buyers where customer_id = '00000000-0000-4000-8000-0000000000c1';
select pg_temp.check_it('rewind');
savepoint b;
select pg_temp.confirm(array['accounting']);
select pg_temp.fails('select pg_temp.step(''apply'')', 'not ticked', 'records in a part that was not ticked are not removed');
rollback to b;
select pg_temp.confirm(array['accounting', 'commerce']);
select pg_temp.step('apply');
select pg_temp.ok(not exists (select 1 from accounting.customers where id = '00000000-0000-4000-8000-0000000000c1') and not exists (select 1 from commerce.loyalty where customer_id = '00000000-0000-4000-8000-0000000000c1'), 'with both parts ticked it goes back');
rollback to a;

-- 4. Ordinary history leaves with its record, is counted first, and comes back with undo
set local session_replication_role = replica;
insert into accounting.invoices select (jsonb_populate_record(i, '{"id":"00000000-0000-4000-8000-0000000000d1","invoice_number":"SAFETY-1"}')).* from accounting.invoices i where i.id = (select x.id from accounting.invoices x, v where x.tenant_id = v.t order by x.id limit 1);
insert into accounting.reminder_log (tenant_id, invoice_id, step, step_label, to_address, subject, body, status) select t, '00000000-0000-4000-8000-0000000000d1', 'due', 'Due today', 'a@example.test', 's', 'b', 'sent' from v;
set local session_replication_role = origin;
select pg_temp.check_it('rewind');
select pg_temp.ok(newer = 1 and goes_with = 1 and blocked = 0, 'the check counts the history that goes with a newer invoice') from backup.restore_tables, v where restore_id = res and tbl = 'accounting.invoices';
select pg_temp.confirm(array['accounting']);
select pg_temp.step('apply'); select pg_temp.step('done');
select pg_temp.ok(not exists (select 1 from accounting.reminder_log where invoice_id = '00000000-0000-4000-8000-0000000000d1'), 'it left with the invoice');
select core.backup_restore_undo(t, res) from v; select planning.backup_srv_claim(pg_temp.k()); select pg_temp.step('undo');
select pg_temp.ok(exists (select 1 from accounting.reminder_log where invoice_id = '00000000-0000-4000-8000-0000000000d1') and exists (select 1 from accounting.invoices where invoice_number = 'SAFETY-1' and tenant_id = v.t), 'undo brings both back') from v;
rollback to a;

rollback;
