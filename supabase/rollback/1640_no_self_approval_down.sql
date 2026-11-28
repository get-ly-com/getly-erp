-- Undo 1640 (no self-approval on money paths).
-- 1640 replaced no existing function, so there are no previous definitions to restore: dropping the new
-- triggers and functions puts every approval path back exactly as it was.
-- Kept on purpose: audit log rows written while 1640 was live ("Self-approved ...", setting changes).
-- They are history; delete them by hand only if you really mean to:
--   delete from accounting.audit_log where schema_name = 'access' and table_name in ('self_approval', 'self_approval_settings');
-- Note: DROP TRIGGER takes a short exclusive lock on each table. Run it at a quiet time.
set local lock_timeout = '10s';

drop trigger if exists a_no_self_approval on accounting.bills;
drop trigger if exists a_no_self_approval on accounting.ap_payment_runs;
drop trigger if exists a_no_self_approval on hr.pay_runs;
drop trigger if exists a_no_self_approval on hr.expense_claims;
drop trigger if exists a_no_self_approval on hr.staff_loans;
drop trigger if exists zz_log_self_approved on accounting.purchase_orders;
drop trigger if exists zz_log_self_approved on procure.requests;

drop function if exists accounting.no_self_approval_bill();
drop function if exists accounting.no_self_approval_payment_run();
drop function if exists hr.no_self_approval_pay_run();
drop function if exists hr.no_self_approval_expense();
drop function if exists hr.no_self_approval_loan();
drop function if exists accounting.log_self_approved_po();
drop function if exists procure.log_self_approved_request();

drop function if exists access.self_approval_set(uuid, boolean, text);
drop function if exists access.self_approval_get(uuid);
drop function if exists access.log_self_approved(uuid, text, uuid, text);
drop function if exists access.no_self_approval(uuid, text, uuid, uuid[], text, text[]);
drop function if exists access.self_approval_on(uuid);
drop table if exists access.self_approval_settings;

delete from supabase_migrations.schema_migrations where name = '1640_no_self_approval';
notify pgrst, 'reload schema';
