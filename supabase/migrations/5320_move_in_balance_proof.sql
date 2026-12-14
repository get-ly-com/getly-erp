-- 5320 Move-In Day balance proof (wave 3, pain: "switching software is a nightmare")
-- The one-go switch import (240: public.switch_import_run / switch_import_undo) already brings accounts, customers,
-- vendors, items, open invoices and bills, and the opening trial balance. What was missing is proof that nothing was
-- lost: the old system's trial balance side by side with ours on the switch date, account by account.
--   switch_import_proof(p_tenant, p_import, p_old)  saves the old trial balance the first time (p_old) and returns
--                                                    the comparison every time after (p_old NULL)

ALTER TABLE public.switch_imports ADD COLUMN IF NOT EXISTS old_trial_balance jsonb;

CREATE OR REPLACE FUNCTION public.switch_import_proof(p_tenant uuid, p_import uuid, p_old jsonb DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  imp public.switch_imports;
  v_old jsonb;
  v_rows jsonb;
  v_diff_n int;
  v_old_dr numeric; v_old_cr numeric;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()
                 AND m.role IN ('owner', 'admin', 'accountant')) THEN
    RAISE EXCEPTION 'Only owners, admins and accountants can see the balance proof';
  END IF;
  SELECT * INTO imp FROM public.switch_imports WHERE id = p_import AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import not found'; END IF;

  IF p_old IS NOT NULL THEN
    IF jsonb_typeof(p_old) <> 'array' OR jsonb_array_length(p_old) = 0 OR jsonb_array_length(p_old) > 5000 THEN
      RAISE EXCEPTION 'Send the old trial balance as a list of up to 5,000 accounts';
    END IF;
    IF imp.old_trial_balance IS NULL THEN
      UPDATE public.switch_imports SET old_trial_balance = p_old WHERE id = imp.id;
    END IF;
  END IF;
  v_old := coalesce(imp.old_trial_balance, p_old);
  IF v_old IS NULL THEN
    RETURN jsonb_build_object('ready', false, 'reason', 'The old trial balance was not kept for this import. Upload it again to compare.');
  END IF;

  WITH old AS (
    SELECT btrim(o->>'code') AS code, max(o->>'name') AS name,
           sum(round(coalesce(nullif(o->>'debit', '')::numeric, 0), 2) - round(coalesce(nullif(o->>'credit', '')::numeric, 0), 2)) AS old_net
    FROM jsonb_array_elements(v_old) o
    WHERE coalesce(btrim(o->>'code'), '') <> ''
    GROUP BY 1
  ), ours AS (
    SELECT a.code, a.name, coalesce(sum(l.debit - l.credit), 0) AS our_net
    FROM accounting.accounts a
    LEFT JOIN accounting.journal_lines l ON l.account_id = a.id AND l.tenant_id = p_tenant
    LEFT JOIN accounting.journal_entries e ON e.id = l.entry_id
    WHERE a.tenant_id = p_tenant AND (e.id IS NULL OR e.entry_date <= imp.cutover_date)
    GROUP BY a.code, a.name
  ), cmp AS (
    SELECT coalesce(o.code, u.code) AS code, coalesce(u.name, o.name) AS name,
           coalesce(o.old_net, 0) AS old_net, coalesce(u.our_net, 0) AS our_net,
           coalesce(u.our_net, 0) - coalesce(o.old_net, 0) AS diff
    FROM old o FULL JOIN ours u ON u.code = o.code
    WHERE coalesce(o.old_net, 0) <> 0 OR coalesce(u.our_net, 0) <> 0
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'old', old_net, 'ours', our_net, 'diff', diff,
           'match', abs(diff) < 0.01) ORDER BY abs(diff) < 0.01, code), '[]'),
         count(*) FILTER (WHERE abs(diff) >= 0.01)
    INTO v_rows, v_diff_n
  FROM cmp;

  SELECT coalesce(sum(round(coalesce(nullif(o->>'debit', '')::numeric, 0), 2)), 0),
         coalesce(sum(round(coalesce(nullif(o->>'credit', '')::numeric, 0), 2)), 0)
    INTO v_old_dr, v_old_cr FROM jsonb_array_elements(v_old) o;

  RETURN jsonb_build_object(
    'ready', true, 'import_id', imp.id, 'source', imp.source, 'cutover_date', imp.cutover_date,
    'undone', imp.undone_at IS NOT NULL,
    'old_debits', v_old_dr, 'old_credits', v_old_cr,
    'accounts', jsonb_array_length(v_rows), 'differences', v_diff_n,
    'all_match', v_diff_n = 0,
    'rows', v_rows);
END $$;

REVOKE ALL ON FUNCTION public.switch_import_proof(uuid, uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.switch_import_proof(uuid, uuid, jsonb) TO authenticated;
