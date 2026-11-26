-- 1504: save Tax filing checklist ticks against a filing, with who ticked and when.
-- Uses payroll.filing_checklist: item_description holds the checklist card key, item_name the step text.

CREATE UNIQUE INDEX IF NOT EXISTS filing_checklist_filing_step_key
  ON payroll.filing_checklist (filing_id, item_description, item_name);

CREATE OR REPLACE FUNCTION hr.filing_checklist_ticks(p_tenant uuid, p_filing_id uuid)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM access.check(p_tenant, false, hr.can_run_payroll(p_tenant), 'Only people who run payroll can see tax filings');
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('group', c.item_description, 'step', c.item_name,
      'at', c.completed_at, 'by', u.email))
    FROM payroll.filing_checklist c LEFT JOIN auth.users u ON u.id = c.completed_by_user_id
    WHERE c.tenant_id = p_tenant AND c.filing_id = p_filing_id AND c.is_completed), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION hr.filing_checklist_tick(p_tenant uuid, p_filing_id uuid, p_group text, p_step text, p_done boolean)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM access.check(p_tenant, true, hr.can_run_payroll(p_tenant), 'Only people who run payroll can update the checklist');
  IF nullif(trim(p_group), '') IS NULL OR nullif(trim(p_step), '') IS NULL THEN RAISE EXCEPTION 'Missing checklist step'; END IF;
  IF NOT EXISTS (SELECT 1 FROM payroll.tax_filings WHERE id = p_filing_id AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Filing not found';
  END IF;
  INSERT INTO payroll.filing_checklist (tenant_id, filing_id, item_description, item_name, is_required, is_completed, completed_at, completed_by_user_id)
  VALUES (p_tenant, p_filing_id, left(trim(p_group), 80), left(trim(p_step), 300), true, coalesce(p_done, false),
    CASE WHEN p_done THEN now() END, CASE WHEN p_done THEN auth.uid() END)
  ON CONFLICT (filing_id, item_description, item_name) DO UPDATE
    SET is_completed = excluded.is_completed, completed_at = excluded.completed_at, completed_by_user_id = excluded.completed_by_user_id;
  RETURN hr.filing_checklist_ticks(p_tenant, p_filing_id);
END $$;

REVOKE ALL ON FUNCTION hr.filing_checklist_ticks(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.filing_checklist_ticks(uuid, uuid) TO authenticated;
REVOKE ALL ON FUNCTION hr.filing_checklist_tick(uuid, uuid, text, text, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.filing_checklist_tick(uuid, uuid, text, text, boolean) TO authenticated;
