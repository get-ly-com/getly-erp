-- Undo 4915: staff_audit goes back to the 4914 version (no emails, no lead); the notify function goes.
-- Keeps the planning.staff_audits.notified column (harmless).
CREATE OR REPLACE FUNCTION planning.staff_audit(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE r jsonb; v_id uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM planning.ai_staff_runs WHERE tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Run the AI staff first';
  END IF;
  r := planning.staff_audit_build(p_tenant);
  INSERT INTO planning.staff_audits (tenant_id, run_by, found, minutes, on_its_own, money, currency, report)
  VALUES (p_tenant, auth.uid(), (r->>'found')::int, (r->>'minutes')::numeric, (r->>'on_its_own')::int,
          (SELECT coalesce(sum((m->>'amount')::numeric), 0) FROM jsonb_array_elements(r->'money') m), r->>'currency', r)
  RETURNING id INTO v_id;
  RETURN r || jsonb_build_object('id', v_id);
END $$;
DROP FUNCTION IF EXISTS planning.staff_audit_notify(uuid);
