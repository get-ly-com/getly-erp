-- 7100 Tip buttons (POS vs Square gap 1).
--
-- The customer taps 10% / 15% / 20% / custom / no tip. Works on the counter till and on table bills.
--   commerce.pos_tip_settings   one row per company: on/off, three presets, tip on the amount before or after tax.
--                               Kept apart from pos_profile because that row needs a trade picked first.
--   tip_settings_get / _set     read for any member, change for POS admins only.
--   record_sale_tip             adds a tip to a counter sale after it is rung up. Same rules as pay_tab:
--                               tips go to commerce.tips, never on the order, so they are not sales.
--                               Safe to repeat: one tip per client id.
--   shift_summary               now shows cash and card tips for the shift. Still internal only (no direct grant).
-- Additive only. No AI.

CREATE TABLE IF NOT EXISTS commerce.pos_tip_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  enabled BOOLEAN NOT NULL DEFAULT false,
  presets NUMERIC(5, 2)[] NOT NULL DEFAULT '{10,15,20}'
    CHECK (cardinality(presets) BETWEEN 1 AND 4 AND 0 < ALL (presets) AND 100 >= ALL (presets)),
  on_pre_tax BOOLEAN NOT NULL DEFAULT true,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE commerce.pos_tip_settings ENABLE ROW LEVEL SECURITY;
-- No direct policies: read and written only through the functions below.

CREATE OR REPLACE FUNCTION commerce.tip_settings_get(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s commerce.pos_tip_settings;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO s FROM commerce.pos_tip_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'enabled', coalesce(s.enabled, false),
    'presets', to_jsonb(coalesce(s.presets, '{10,15,20}'::numeric[])),
    'on_pre_tax', coalesce(s.on_pre_tax, true),
    'can_edit', commerce.pos_is_admin(p_tenant));
END $$;

CREATE OR REPLACE FUNCTION commerce.tip_settings_set(p_tenant UUID, p_enabled BOOLEAN, p_presets NUMERIC[], p_on_pre_tax BOOLEAN)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_presets NUMERIC[];
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT commerce.pos_is_admin(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can change tip settings'; END IF;
  SELECT array_agg(DISTINCT round(x, 2) ORDER BY round(x, 2)) INTO v_presets FROM unnest(p_presets) x WHERE x IS NOT NULL;
  IF v_presets IS NULL OR cardinality(v_presets) NOT BETWEEN 1 AND 4 THEN RAISE EXCEPTION 'Give between 1 and 4 tip amounts'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(v_presets) x WHERE x <= 0 OR x > 100) THEN RAISE EXCEPTION 'Each tip must be more than 0%% and at most 100%%'; END IF;
  INSERT INTO commerce.pos_tip_settings (tenant_id, enabled, presets, on_pre_tax, updated_by, updated_at)
    VALUES (p_tenant, coalesce(p_enabled, false), v_presets, coalesce(p_on_pre_tax, true), auth.uid(), now())
    ON CONFLICT (tenant_id) DO UPDATE SET enabled = excluded.enabled, presets = excluded.presets,
      on_pre_tax = excluded.on_pre_tax, updated_by = excluded.updated_by, updated_at = now();
  RETURN commerce.tip_settings_get(p_tenant);
END $$;

CREATE OR REPLACE FUNCTION commerce.record_sale_tip(p_tenant UUID, p_order UUID, p_client_id TEXT, p_amount NUMERIC, p_method TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_order commerce.orders;
  v_tip NUMERIC := round(coalesce(p_amount, 0), 2);
  v_shift UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_client_id IS NULL OR p_client_id !~ '^[A-Za-z0-9_-]{8,64}$' THEN RAISE EXCEPTION 'This tip has no valid id'; END IF;
  IF p_method NOT IN ('cash', 'card') THEN RAISE EXCEPTION 'A tip is paid by cash or card'; END IF;
  IF v_tip <= 0 OR v_tip >= 100000 THEN RAISE EXCEPTION 'That tip amount is not allowed'; END IF;
  SELECT * INTO v_order FROM commerce.orders WHERE id = p_order AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Sale not found'; END IF;
  IF v_order.status = 'cancelled' THEN RAISE EXCEPTION 'This sale was cancelled'; END IF;
  IF v_order.created_at < now() - interval '1 day' THEN RAISE EXCEPTION 'Tips can only be added on the day of the sale'; END IF;
  IF EXISTS (SELECT 1 FROM commerce.tips WHERE tenant_id = p_tenant AND order_id = p_order AND client_id <> p_client_id) THEN
    RAISE EXCEPTION 'This sale already has a tip';
  END IF;
  SELECT id INTO v_shift FROM commerce.shifts WHERE tenant_id = p_tenant AND closed_at IS NULL;
  INSERT INTO commerce.tips (tenant_id, client_id, order_id, shift_id, method, amount, currency, recorded_by)
    VALUES (p_tenant, p_client_id, p_order, coalesce(v_order.shift_id, v_shift), p_method, v_tip, v_order.currency, auth.uid())
    ON CONFLICT (tenant_id, client_id) DO NOTHING;
  RETURN (SELECT jsonb_build_object('order_id', t.order_id, 'amount', t.amount, 'method', t.method, 'currency', t.currency)
            FROM commerce.tips t WHERE t.tenant_id = p_tenant AND t.client_id = p_client_id);
END $$;

-- Same as before plus tips_cash / tips_card. Only called from other functions that already check membership.
CREATE OR REPLACE FUNCTION commerce.shift_summary(p_shift UUID)
RETURNS JSON LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT json_build_object(
    'id', sh.id, 'number', sh.number, 'register', sh.register, 'opened_at', sh.opened_at, 'closed_at', sh.closed_at,
    'opened_by', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = sh.opened_by),
    'closed_by', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = sh.closed_by),
    'opening_float', sh.opening_float, 'counted_cash', sh.counted_cash, 'over_short', sh.over_short, 'note', sh.note,
    'sales', (SELECT count(*) FROM commerce.orders o WHERE o.shift_id = sh.id AND o.channel = 'pos'),
    'sales_total', coalesce((SELECT sum(o.total) FROM commerce.orders o WHERE o.shift_id = sh.id AND o.channel = 'pos'), 0),
    'cash_in', p.cash_in, 'card_in', p.card_in, 'cash_out', r.cash_out, 'card_out', r.card_out,
    'expected_cash', coalesce(sh.expected_cash, sh.opening_float + p.cash_in - r.cash_out),
    'tips_cash', t.tips_cash, 'tips_card', t.tips_card
  )
  FROM commerce.shifts sh,
    LATERAL (SELECT coalesce(sum(amount) FILTER (WHERE method = 'cash'), 0) AS cash_in,
                    coalesce(sum(amount) FILTER (WHERE method = 'card'), 0) AS card_in
             FROM commerce.order_payments WHERE shift_id = sh.id) p,
    LATERAL (SELECT coalesce(sum(amount) FILTER (WHERE method = 'cash'), 0) AS cash_out,
                    coalesce(sum(amount) FILTER (WHERE method = 'card'), 0) AS card_out
             FROM commerce.refunds WHERE shift_id = sh.id) r,
    LATERAL (SELECT coalesce(sum(amount) FILTER (WHERE method = 'cash'), 0) AS tips_cash,
                    coalesce(sum(amount) FILTER (WHERE method = 'card'), 0) AS tips_card
             FROM commerce.tips WHERE shift_id = sh.id) t
  WHERE sh.id = p_shift;
$$;
REVOKE ALL ON FUNCTION commerce.shift_summary(UUID) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION commerce.tip_settings_get(UUID), commerce.tip_settings_set(UUID, BOOLEAN, NUMERIC[], BOOLEAN),
  commerce.record_sale_tip(UUID, UUID, TEXT, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.tip_settings_get(UUID), commerce.tip_settings_set(UUID, BOOLEAN, NUMERIC[], BOOLEAN),
  commerce.record_sale_tip(UUID, UUID, TEXT, NUMERIC, TEXT) TO authenticated;
