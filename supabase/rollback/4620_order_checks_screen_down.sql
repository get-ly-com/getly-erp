-- Undo 4620: removes the "Orders to check" functions. Resolutions already written to
-- core_automation.exception_queue and decision_audits stay (they are the record).
DROP FUNCTION IF EXISTS core.resolve_order_check(uuid, uuid, text, text);
DROP FUNCTION IF EXISTS core.order_check(uuid, uuid);
DROP FUNCTION IF EXISTS core.order_checks(uuid, text);
