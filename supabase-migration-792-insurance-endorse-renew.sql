-- 792: Insurance policy administration, the steps after quote -> bind (ins_quote_convert / issue_policy):
-- mid-term endorsements with pro-rata additional or return premium, and renewals into a successor policy.
-- Additional premium becomes a new instalment on accounting.ins_premium_schedule, so run_premium_invoices bills it.
ALTER TABLE accounting.ins_policies ADD COLUMN IF NOT EXISTS renewed_from uuid REFERENCES accounting.ins_policies(id);
ALTER TABLE accounting.ins_policies ADD COLUMN IF NOT EXISTS renewal_status text;
DO $$ BEGIN
  ALTER TABLE accounting.ins_policies ADD CONSTRAINT ins_policies_renewal_status_chk CHECK (renewal_status IS NULL OR renewal_status IN ('invited','renewed','lapsed'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
CREATE INDEX IF NOT EXISTS ins_policies_renewed_from_idx ON accounting.ins_policies (renewed_from);

CREATE TABLE IF NOT EXISTS accounting.ins_endorsements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  policy_id uuid NOT NULL REFERENCES accounting.ins_policies(id) ON DELETE CASCADE,
  number int NOT NULL,
  effective_on date NOT NULL,
  reason text NOT NULL,
  old_sum_insured numeric(16,2) NOT NULL, new_sum_insured numeric(16,2) NOT NULL,
  old_premium numeric(14,2) NOT NULL, new_premium numeric(14,2) NOT NULL,
  premium_adjustment numeric(14,2) NOT NULL,
  details text,
  created_by uuid, created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (policy_id, number)
);
CREATE INDEX IF NOT EXISTS ins_endorsements_tenant_idx ON accounting.ins_endorsements (tenant_id, policy_id);
ALTER TABLE accounting.ins_endorsements ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.ins_endorsements FROM anon, authenticated;

CREATE OR REPLACE FUNCTION accounting.ins_admin_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'policies', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'number', p.number, 'insured', c.name, 'product', pr.name, 'line', pr.line, 'term_months', pr.term_months,
        'start_date', p.start_date, 'end_date', p.end_date, 'sum_insured', p.sum_insured, 'premium', p.premium, 'status', p.status, 'renewal_status', p.renewal_status,
        'renewed_from_number', (SELECT number FROM accounting.ins_policies o WHERE o.id = p.renewed_from),
        'renewed_to_number', (SELECT number FROM accounting.ins_policies n WHERE n.renewed_from = p.id ORDER BY n.created_at DESC LIMIT 1),
        'days_left', p.end_date - current_date,
        'endorsements', coalesce((SELECT jsonb_agg(to_jsonb(e) - 'tenant_id' ORDER BY e.number) FROM accounting.ins_endorsements e WHERE e.policy_id = p.id), '[]'::jsonb))
      ORDER BY p.end_date, p.number)
      FROM accounting.ins_policies p JOIN accounting.ins_products pr ON pr.id = p.product_id LEFT JOIN crm.contacts c ON c.id = p.contact_id
      WHERE p.tenant_id = p_tenant), '[]'::jsonb));
END $$;

-- Mid-term change. Pro-rata adjustment = (new - old annual premium) x days left from effective date / days of cover.
CREATE OR REPLACE FUNCTION accounting.ins_policy_endorse(p_tenant uuid, p_policy uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p accounting.ins_policies; v_eff date := nullif(p_data->>'effective_on','')::date;
  v_sum numeric := round(coalesce(nullif(p_data->>'sum_insured','')::numeric, 0), 2); v_prem numeric := round(coalesce(nullif(p_data->>'premium','')::numeric, 0), 2);
  v_adj numeric; v_days int; v_left int; v_no int; v_left_uninv numeric; v_n int; r record; v_cut numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO p FROM accounting.ins_policies WHERE id = p_policy AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR p.status <> 'active' THEN RAISE EXCEPTION 'Active policy not found'; END IF;
  IF coalesce(trim(p_data->>'reason'),'') = '' THEN RAISE EXCEPTION 'Say what is changing'; END IF;
  IF v_eff IS NULL OR v_eff < p.start_date OR v_eff > p.end_date THEN RAISE EXCEPTION 'The change must take effect during the cover period'; END IF;
  IF v_sum <= 0 THEN v_sum := p.sum_insured; END IF;
  IF v_prem <= 0 THEN v_prem := p.premium; END IF;
  IF v_sum = p.sum_insured AND v_prem = p.premium AND coalesce(trim(p_data->>'details'),'') = '' THEN RAISE EXCEPTION 'Nothing changes on this endorsement'; END IF;
  v_days := p.end_date - p.start_date + 1; v_left := p.end_date - v_eff + 1;
  v_adj := round((v_prem - p.premium) * v_left / v_days, 2);
  SELECT coalesce(max(number), 0) + 1 INTO v_no FROM accounting.ins_endorsements WHERE policy_id = p.id;
  IF v_adj > 0 THEN
    SELECT coalesce(max(n), 0) + 1 INTO v_n FROM accounting.ins_premium_schedule WHERE policy_id = p.id;
    INSERT INTO accounting.ins_premium_schedule (policy_id, tenant_id, n, due_date, period_start, period_end, amount)
    VALUES (p.id, p_tenant, v_n, greatest(v_eff, current_date), v_eff, p.end_date, v_adj);
  ELSIF v_adj < 0 THEN
    -- return premium comes off instalments not yet invoiced, latest first
    SELECT coalesce(sum(amount), 0) INTO v_left_uninv FROM accounting.ins_premium_schedule WHERE policy_id = p.id AND invoice_id IS NULL AND NOT cancelled;
    IF v_left_uninv < -v_adj THEN RAISE EXCEPTION 'The return premium (%) is more than the premium not yet invoiced (%). Issue a credit note for the difference first.', -v_adj, v_left_uninv; END IF;
    v_cut := -v_adj;
    FOR r IN SELECT n, amount FROM accounting.ins_premium_schedule WHERE policy_id = p.id AND invoice_id IS NULL AND NOT cancelled ORDER BY n DESC LOOP
      EXIT WHEN v_cut <= 0;
      IF r.amount <= v_cut THEN
        UPDATE accounting.ins_premium_schedule SET cancelled = true WHERE policy_id = p.id AND n = r.n; v_cut := v_cut - r.amount;
      ELSE
        UPDATE accounting.ins_premium_schedule SET amount = amount - v_cut WHERE policy_id = p.id AND n = r.n; v_cut := 0;
      END IF;
    END LOOP;
  END IF;
  INSERT INTO accounting.ins_endorsements (tenant_id, policy_id, number, effective_on, reason, old_sum_insured, new_sum_insured, old_premium, new_premium, premium_adjustment, details, created_by)
  VALUES (p_tenant, p.id, v_no, v_eff, trim(left(p_data->>'reason', 200)), p.sum_insured, v_sum, p.premium, v_prem, v_adj, nullif(trim(left(p_data->>'details', 1000)),''), auth.uid());
  UPDATE accounting.ins_policies SET sum_insured = v_sum, premium = v_prem WHERE id = p.id;
  RETURN jsonb_build_object('number', v_no, 'adjustment', v_adj);
END $$;

-- Invite to renew (status only) or renew: issue the successor policy through issue_policy.
CREATE OR REPLACE FUNCTION accounting.ins_policy_renew(p_tenant uuid, p_policy uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p accounting.ins_policies; v_new uuid; v_prem numeric := round(nullif(p_data->>'premium','')::numeric, 2);
  v_sum numeric := round(nullif(p_data->>'sum_insured','')::numeric, 2); act text := coalesce(nullif(p_data->>'action',''), 'renew');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO p FROM accounting.ins_policies WHERE id = p_policy AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Policy not found'; END IF;
  IF p.renewal_status = 'renewed' THEN RAISE EXCEPTION 'This policy has already been renewed'; END IF;
  IF act = 'invite' THEN
    IF p.status <> 'active' THEN RAISE EXCEPTION 'Only an active policy can be invited to renew'; END IF;
    UPDATE accounting.ins_policies SET renewal_status = 'invited' WHERE id = p.id; RETURN p.id;
  ELSIF act = 'lapse' THEN
    UPDATE accounting.ins_policies SET renewal_status = 'lapsed' WHERE id = p.id; RETURN p.id;
  END IF;
  IF p.status <> 'active' THEN RAISE EXCEPTION 'A cancelled policy cannot be renewed; write a new one'; END IF;
  v_new := accounting.issue_policy(p_tenant, jsonb_build_object('product_id', p.product_id, 'contact_id', p.contact_id,
    'start_date', p.end_date + 1, 'end_date', nullif(p_data->>'end_date',''),
    'premium', coalesce(v_prem, p.premium), 'sum_insured', coalesce(v_sum, p.sum_insured),
    'instalments', coalesce(nullif(p_data->>'instalments','')::int, p.instalments), 'reinsurance_share', p.reinsurance_share,
    'notes', coalesce(nullif(trim(p_data->>'notes'),''), format('Renewal of policy %s', p.number))));
  UPDATE accounting.ins_policies SET renewed_from = p.id, intermediary_id = p.intermediary_id, commission_rate = p.commission_rate WHERE id = v_new;
  UPDATE accounting.ins_policies SET renewal_status = 'renewed' WHERE id = p.id;
  RETURN v_new;
END $$;

REVOKE ALL ON FUNCTION accounting.ins_admin_overview(uuid), accounting.ins_policy_endorse(uuid, uuid, jsonb), accounting.ins_policy_renew(uuid, uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.ins_admin_overview(uuid), accounting.ins_policy_endorse(uuid, uuid, jsonb), accounting.ins_policy_renew(uuid, uuid, jsonb) TO authenticated;
