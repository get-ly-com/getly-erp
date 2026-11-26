-- 1172: Payment terms screen (/saas/accounting/payment-terms). The table accounting.payment_terms had no
-- grants or policies, so the page reads and writes through these functions. Anyone in the company can read;
-- owners, admins and accountants (accounting.ar_manager) can add, change or retire a term.

CREATE OR REPLACE FUNCTION accounting.payment_terms_list(p_tenant UUID)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT platform.is_member(p_tenant) THEN RAISE EXCEPTION 'Not a member of this company' USING ERRCODE = '42501'; END IF;
  RETURN coalesce((SELECT jsonb_agg(to_jsonb(t) - 'tenant_id' ORDER BY t.is_active DESC, t.term_code)
    FROM accounting.payment_terms t WHERE t.tenant_id = p_tenant), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION accounting.payment_term_save(p_tenant UUID, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_id UUID := nullif(p_data->>'id', '')::uuid;
  v_code TEXT := nullif(trim(p_data->>'term_code'), '');
  v_net INT := nullif(p_data->>'net_days', '')::int;
  v_pct NUMERIC := nullif(nullif(p_data->>'discount_percent', ''), '0')::numeric;
  v_days INT := nullif(nullif(p_data->>'discount_days', ''), '0')::int;
  v_row accounting.payment_terms;
BEGIN
  IF NOT accounting.ar_manager(p_tenant) THEN RAISE EXCEPTION 'Only an owner, admin or accountant can change payment terms' USING ERRCODE = '42501'; END IF;
  IF v_code IS NULL THEN RAISE EXCEPTION 'Give the term a code, for example NET 30'; END IF;
  IF v_net IS NULL OR v_net < 0 OR v_net > 365 THEN RAISE EXCEPTION 'Days to pay must be between 0 and 365'; END IF;
  IF (v_pct IS NULL) <> (v_days IS NULL) THEN RAISE EXCEPTION 'Enter both the early-pay discount and its days, or neither'; END IF;
  IF v_pct IS NOT NULL AND (v_pct <= 0 OR v_pct >= 100) THEN RAISE EXCEPTION 'The discount must be between 0 and 100 percent'; END IF;
  IF v_days IS NOT NULL AND v_days > v_net THEN RAISE EXCEPTION 'The discount days can’t be longer than the days to pay'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO accounting.payment_terms (tenant_id, term_code, description, net_days, discount_percent, discount_days, notes, is_active)
    VALUES (p_tenant, v_code, nullif(p_data->>'description', ''), v_net, v_pct, v_days, nullif(p_data->>'notes', ''), true)
    RETURNING * INTO v_row;
  ELSE
    UPDATE accounting.payment_terms SET term_code = v_code, description = nullif(p_data->>'description', ''), net_days = v_net,
      discount_percent = v_pct, discount_days = v_days, notes = nullif(p_data->>'notes', ''),
      is_active = coalesce((p_data->>'is_active')::boolean, is_active), updated_at = now()
    WHERE id = v_id AND tenant_id = p_tenant RETURNING * INTO v_row;
    IF v_row.id IS NULL THEN RAISE EXCEPTION 'Payment term not found'; END IF;
  END IF;
  RETURN to_jsonb(v_row) - 'tenant_id';
END $$;

REVOKE ALL ON FUNCTION accounting.payment_terms_list(UUID), accounting.payment_term_save(UUID, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.payment_terms_list(UUID), accounting.payment_term_save(UUID, jsonb) TO authenticated;
