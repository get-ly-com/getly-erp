-- Undo 4914. Drops the audit functions; keeps the planning.staff_audits table (it holds
-- who ran an audit) unless you drop it by hand.
DROP FUNCTION IF EXISTS planning.staff_audits_all(int);
DROP FUNCTION IF EXISTS planning.staff_audit_latest(uuid);
DROP FUNCTION IF EXISTS planning.staff_audit(uuid);
DROP FUNCTION IF EXISTS planning.staff_audit_build(uuid);
DROP FUNCTION IF EXISTS planning.audit_auto_agents();
DROP FUNCTION IF EXISTS planning.audit_money_group(text);
