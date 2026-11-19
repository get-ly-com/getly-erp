-- 136: Coupons and discounts for subscriptions
-- A coupon takes a percent or a fixed amount off a subscription's bills, for one bill,
-- a set number of bills, or for as long as the subscription runs. The discount goes on the
-- invoice as a negative line, taxed with the same rate as the credit line, so tax is worked
-- out on the discounted amount exactly like plan-change credit already is.

CREATE TABLE billing.coupons (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code TEXT NOT NULL CHECK (code ~ '^[A-Z0-9_-]{2,40}$'),
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  discount_type TEXT NOT NULL CHECK (discount_type IN ('percent', 'fixed')),
  percent_off NUMERIC(5,2) CHECK (percent_off > 0 AND percent_off <= 100),
  amount_off NUMERIC(14,2) CHECK (amount_off > 0),
  currency TEXT,
  duration TEXT NOT NULL CHECK (duration IN ('once', 'repeating', 'forever')),
  duration_periods INT CHECK (duration_periods BETWEEN 1 AND 120),
  max_redemptions INT CHECK (max_redemptions > 0),
  valid_until DATE,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, code),
  CHECK ((discount_type = 'percent' AND percent_off IS NOT NULL AND amount_off IS NULL AND currency IS NULL)
      OR (discount_type = 'fixed' AND amount_off IS NOT NULL AND currency IS NOT NULL AND percent_off IS NULL)),
  CHECK ((duration = 'repeating') = (duration_periods IS NOT NULL))
);

CREATE TABLE billing.subscription_coupons (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  subscription_id UUID NOT NULL REFERENCES billing.subscriptions(id) ON DELETE CASCADE,
  coupon_id UUID NOT NULL REFERENCES billing.coupons(id),
  periods_applied INT NOT NULL DEFAULT 0,
  remaining INT,            -- bills left; NULL means forever
  applied_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  applied_by UUID DEFAULT auth.uid(),
  last_applied_at TIMESTAMPTZ,
  removed_at TIMESTAMPTZ
);
CREATE UNIQUE INDEX subscription_coupons_one_live ON billing.subscription_coupons (subscription_id) WHERE removed_at IS NULL;
CREATE INDEX subscription_coupons_coupon ON billing.subscription_coupons (coupon_id);

ALTER TABLE billing.coupons ENABLE ROW LEVEL SECURITY;
ALTER TABLE billing.subscription_coupons ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON billing.coupons FOR SELECT TO authenticated USING (billing.is_member(tenant_id));
CREATE POLICY tenant_rows ON billing.subscription_coupons FOR SELECT TO authenticated USING (billing.is_member(tenant_id));
REVOKE ALL ON billing.coupons, billing.subscription_coupons FROM PUBLIC, anon;
GRANT SELECT ON billing.coupons, billing.subscription_coupons TO authenticated;

-- ---------- helpers ----------

CREATE FUNCTION billing.coupon_json(p_c billing.coupons)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT jsonb_build_object('id', p_c.id, 'code', p_c.code, 'name', p_c.name, 'discount_type', p_c.discount_type,
    'percent_off', p_c.percent_off, 'amount_off', p_c.amount_off, 'currency', p_c.currency,
    'duration', p_c.duration, 'duration_periods', p_c.duration_periods, 'max_redemptions', p_c.max_redemptions,
    'valid_until', p_c.valid_until, 'is_active', p_c.is_active, 'created_at', p_c.created_at,
    'redemptions', (SELECT count(*) FROM billing.subscription_coupons sc WHERE sc.coupon_id = p_c.id),
    'live', (SELECT count(*) FROM billing.subscription_coupons sc WHERE sc.coupon_id = p_c.id AND sc.removed_at IS NULL
              AND (sc.remaining IS NULL OR sc.remaining > 0)),
    'label', CASE WHEN p_c.discount_type = 'percent' THEN rtrim(rtrim(p_c.percent_off::text, '0'), '.') || '% off'
                  ELSE p_c.amount_off::text || ' ' || p_c.currency || ' off' END);
$$;

-- The discount a subscription gets on a bill of p_amount, from its live coupon (if any)
CREATE FUNCTION billing.coupon_for(p_sub uuid, p_amount numeric)
RETURNS TABLE (link_id uuid, description text, amount numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT sc.id,
    format('Discount: %s (%s)', c.name, c.code),
    CASE WHEN c.discount_type = 'percent' THEN least(round(p_amount * c.percent_off / 100, 2), p_amount)
         WHEN c.currency = s.currency THEN least(c.amount_off, p_amount)
         ELSE 0 END
  FROM billing.subscription_coupons sc
  JOIN billing.coupons c ON c.id = sc.coupon_id
  JOIN billing.subscriptions s ON s.id = sc.subscription_id
  WHERE sc.subscription_id = p_sub AND sc.removed_at IS NULL AND (sc.remaining IS NULL OR sc.remaining > 0)
    AND p_amount > 0
  LIMIT 1;
$$;

-- ---------- coupon management ----------

CREATE FUNCTION billing.list_coupons(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM billing.require_reader(p_tenant);
  RETURN coalesce((SELECT json_agg(billing.coupon_json(c) ORDER BY c.is_active DESC, c.created_at DESC)
    FROM billing.coupons c WHERE c.tenant_id = p_tenant), '[]');
END;
$$;

CREATE FUNCTION billing.save_coupon(p_tenant uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_type TEXT := p_data->>'discount_type';
  v_duration TEXT := coalesce(p_data->>'duration', 'once');
  v_code TEXT := upper(btrim(coalesce(p_data->>'code', '')));
  row billing.coupons;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_code !~ '^[A-Z0-9_-]{2,40}$' THEN
    RAISE EXCEPTION 'Use 2 to 40 letters, numbers, dashes or underscores for the code';
  END IF;
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN
    RAISE EXCEPTION 'Give the coupon a name';
  END IF;
  IF v_type NOT IN ('percent', 'fixed') THEN
    RAISE EXCEPTION 'Choose a percent or a fixed amount off';
  END IF;
  IF v_type = 'percent' AND NOT coalesce((p_data->>'percent_off')::numeric BETWEEN 0.01 AND 100, false) THEN
    RAISE EXCEPTION 'The percent off must be between 0.01 and 100';
  END IF;
  IF v_type = 'fixed' AND (coalesce((p_data->>'amount_off')::numeric, 0) <= 0 OR coalesce(p_data->>'currency', '') = '') THEN
    RAISE EXCEPTION 'Enter the amount off and its currency';
  END IF;
  IF v_duration = 'repeating' AND NOT coalesce((p_data->>'duration_periods')::int BETWEEN 1 AND 120, false) THEN
    RAISE EXCEPTION 'Say how many bills the discount lasts (1 to 120)';
  END IF;
  IF EXISTS (SELECT 1 FROM billing.coupons WHERE tenant_id = p_tenant AND code = v_code) THEN
    RAISE EXCEPTION 'You already have a coupon with the code %', v_code;
  END IF;

  INSERT INTO billing.coupons (tenant_id, code, name, discount_type, percent_off, amount_off, currency, duration,
      duration_periods, max_redemptions, valid_until)
    VALUES (p_tenant, v_code, btrim(p_data->>'name'), v_type,
      CASE WHEN v_type = 'percent' THEN (p_data->>'percent_off')::numeric END,
      CASE WHEN v_type = 'fixed' THEN (p_data->>'amount_off')::numeric END,
      CASE WHEN v_type = 'fixed' THEN upper(p_data->>'currency') END,
      v_duration,
      CASE WHEN v_duration = 'repeating' THEN (p_data->>'duration_periods')::int END,
      nullif(p_data->>'max_redemptions', '')::int,
      nullif(p_data->>'valid_until', '')::date)
    RETURNING * INTO row;
  RETURN billing.coupon_json(row);
END;
$$;

CREATE FUNCTION billing.set_coupon_active(p_tenant uuid, p_id uuid, p_active boolean)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  row billing.coupons;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE billing.coupons SET is_active = coalesce(p_active, false) WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO row;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Coupon not found';
  END IF;
  RETURN billing.coupon_json(row);
END;
$$;

-- ---------- coupons on a subscription ----------

CREATE FUNCTION billing.subscription_coupon(p_tenant uuid, p_sub uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  sub billing.subscriptions;
  sc billing.subscription_coupons;
  c billing.coupons;
  off NUMERIC;
  monthly_off NUMERIC;
BEGIN
  PERFORM billing.require_reader(p_tenant);
  SELECT * INTO sub FROM billing.subscriptions WHERE id = p_sub AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Subscription not found';
  END IF;
  SELECT * INTO sc FROM billing.subscription_coupons
    WHERE subscription_id = p_sub AND removed_at IS NULL AND (remaining IS NULL OR remaining > 0);
  IF NOT FOUND THEN
    RETURN json_build_object('active', null, 'mrr', billing.current_mrr(sub), 'mrr_after_discount', billing.current_mrr(sub));
  END IF;
  SELECT * INTO c FROM billing.coupons WHERE id = sc.coupon_id;
  off := coalesce((SELECT x.amount FROM billing.coupon_for(p_sub, billing.period_amount(p_sub)) x), 0);
  monthly_off := CASE WHEN billing.current_mrr(sub) = 0 THEN 0
    ELSE round(billing.to_base(p_tenant, sub.currency, off / billing.period_months(sub.interval_unit, sub.interval_count)), 2) END;
  RETURN json_build_object(
    'active', billing.coupon_json(c) || jsonb_build_object('link_id', sc.id, 'periods_applied', sc.periods_applied,
       'remaining', sc.remaining, 'applied_at', sc.applied_at, 'next_bill_discount', off),
    'mrr', billing.current_mrr(sub),
    'mrr_after_discount', greatest(billing.current_mrr(sub) - monthly_off, 0));
END;
$$;

CREATE FUNCTION billing.apply_coupon(p_tenant uuid, p_sub uuid, p_code text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  sub billing.subscriptions;
  c billing.coupons;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO sub FROM billing.subscriptions WHERE id = p_sub AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Subscription not found';
  END IF;
  IF sub.status IN ('cancelled', 'expired') THEN
    RAISE EXCEPTION 'This subscription has ended, so a coupon can’t be added';
  END IF;
  SELECT * INTO c FROM billing.coupons WHERE tenant_id = p_tenant AND code = upper(btrim(coalesce(p_code, ''))) FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No coupon with that code';
  END IF;
  IF NOT c.is_active THEN
    RAISE EXCEPTION 'That coupon is switched off';
  END IF;
  IF c.valid_until IS NOT NULL AND c.valid_until < current_date THEN
    RAISE EXCEPTION 'That coupon ran out on %', to_char(c.valid_until, 'DD Mon YYYY');
  END IF;
  IF c.max_redemptions IS NOT NULL AND (SELECT count(*) FROM billing.subscription_coupons WHERE coupon_id = c.id) >= c.max_redemptions THEN
    RAISE EXCEPTION 'That coupon has been used the most times it can be';
  END IF;
  IF c.discount_type = 'fixed' AND c.currency <> sub.currency THEN
    RAISE EXCEPTION 'That coupon is in %, but this subscription bills in %', c.currency, sub.currency;
  END IF;
  IF EXISTS (SELECT 1 FROM billing.subscription_coupons WHERE subscription_id = p_sub AND coupon_id = c.id) THEN
    RAISE EXCEPTION 'This subscription has already used that coupon';
  END IF;

  -- One discount at a time: a new coupon replaces the current one
  UPDATE billing.subscription_coupons SET removed_at = now() WHERE subscription_id = p_sub AND removed_at IS NULL;
  INSERT INTO billing.subscription_coupons (tenant_id, subscription_id, coupon_id, remaining)
    VALUES (p_tenant, p_sub, c.id, CASE c.duration WHEN 'once' THEN 1 WHEN 'repeating' THEN c.duration_periods ELSE NULL END);
  PERFORM billing.log_event(p_sub, 'coupon_applied', jsonb_build_object('code', c.code, 'name', c.name), 'team', now());
  RETURN billing.subscription_coupon(p_tenant, p_sub);
END;
$$;

CREATE FUNCTION billing.remove_coupon(p_tenant uuid, p_sub uuid)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_code TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE billing.subscription_coupons sc SET removed_at = now()
    FROM billing.coupons c
    WHERE c.id = sc.coupon_id AND sc.subscription_id = p_sub AND sc.tenant_id = p_tenant AND sc.removed_at IS NULL
    RETURNING c.code INTO v_code;
  IF v_code IS NULL THEN
    RAISE EXCEPTION 'This subscription has no coupon';
  END IF;
  PERFORM billing.log_event(p_sub, 'coupon_removed', jsonb_build_object('code', v_code), 'team', now());
  RETURN billing.subscription_coupon(p_tenant, p_sub);
END;
$$;

-- ---------- billing run: same as before, plus the coupon line ----------

CREATE OR REPLACE FUNCTION billing.run_due(p_tenant uuid, p_through date, p_links boolean)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  sub billing.subscriptions;
  period_end DATE;
  slot UUID;
  lines JSONB;
  usage_lines JSONB;
  positive NUMERIC;
  applied NUMERIC;
  tax UUID;
  invoice UUID;
  created INT := 0;
  ended INT := 0;
  linked INT := 0;
  guard INT;
  late_rentals INT;
  dunning INT;
  created_before INT;
  linked_before INT;
  ended_before INT;
  failures JSONB := '[]';
  coupon_link UUID;
  coupon_text TEXT;
  discount NUMERIC;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 5602));

  FOR sub IN
    SELECT * FROM billing.subscriptions
    WHERE tenant_id = p_tenant AND status IN ('trial', 'active', 'past_due') AND next_billing_date <= p_through
    ORDER BY number FOR UPDATE
  LOOP
   created_before := created; linked_before := linked; ended_before := ended;
   -- One subscription's problem (say, an item out of stock) doesn't stop the others
   BEGIN
    guard := 0;
    LOOP
      EXIT WHEN sub.next_billing_date > p_through OR guard >= 60;
      guard := guard + 1;

      IF sub.cancel_at_period_end THEN
        UPDATE billing.subscriptions SET status = 'cancelled', cancel_at_period_end = false, ended_at = sub.next_billing_date::timestamptz WHERE id = sub.id;
        PERFORM billing.log_event(sub.id, 'cancelled', jsonb_build_object('reason', sub.churn_reason, 'at_period_end', true), 'billing', sub.next_billing_date::timestamptz);
        ended := ended + 1;
        EXIT;
      END IF;
      IF NOT sub.auto_renew AND sub.end_date IS NOT NULL AND sub.next_billing_date >= sub.end_date THEN
        UPDATE billing.subscriptions SET status = 'expired', ended_at = sub.end_date::timestamptz WHERE id = sub.id;
        PERFORM billing.log_event(sub.id, 'expired', jsonb_build_object('end_date', sub.end_date), 'billing', sub.end_date::timestamptz);
        ended := ended + 1;
        EXIT;
      END IF;
      IF sub.status = 'trial' THEN
        UPDATE billing.subscriptions SET status = 'active' WHERE id = sub.id;
        PERFORM billing.log_event(sub.id, 'trial_converted', '{}', 'billing', sub.next_billing_date::timestamptz);
        sub.status := 'active';
      END IF;

      period_end := billing.add_interval(sub.next_billing_date, sub.interval_unit, sub.interval_count, sub.billing_day);

      INSERT INTO billing.subscription_invoices (tenant_id, subscription_id, kind, period_key, period_start, period_end)
        VALUES (p_tenant, sub.id, 'period', to_char(sub.next_billing_date, 'YYYY-MM-DD'), sub.next_billing_date, period_end)
        ON CONFLICT (subscription_id, period_key) DO NOTHING
        RETURNING id INTO slot;

      IF slot IS NOT NULL THEN
        SELECT p.tax_rate_id INTO tax FROM billing.subscription_lines l JOIN billing.plans p ON p.id = l.plan_id
          WHERE l.subscription_id = sub.id ORDER BY p.name LIMIT 1;

        SELECT coalesce(jsonb_agg(x.line ORDER BY x.sort), '[]') INTO lines FROM (
          SELECT 1 AS sort, jsonb_strip_nulls(jsonb_build_object(
              'description', format('%s (%s to %s)', p.name, to_char(sub.next_billing_date, 'DD Mon YYYY'), to_char(period_end - 1, 'DD Mon YYYY')),
              'quantity', l.quantity, 'unit_price', l.unit_price, 'tax_rate_id', p.tax_rate_id, 'item_id', p.item_id)) AS line
            FROM billing.subscription_lines l JOIN billing.plans p ON p.id = l.plan_id WHERE l.subscription_id = sub.id
          UNION ALL
          SELECT 2, jsonb_build_object('description', 'Setup fee: ' || p.name, 'quantity', 1, 'unit_price', l.setup_fee, 'tax_rate_id', p.tax_rate_id)
            FROM billing.subscription_lines l JOIN billing.plans p ON p.id = l.plan_id
            WHERE l.subscription_id = sub.id AND l.setup_fee > 0 AND NOT l.setup_billed
        ) x;

        SELECT coalesce(jsonb_agg(jsonb_build_object(
            'description', format('%s: %s %s', a.name, rtrim(to_char(u.total, 'FM999999999990.###'), '.'), a.unit_label),
            'quantity', u.total, 'unit_price', (a.prices->>sub.currency)::numeric, 'tax_rate_id', p.tax_rate_id)), '[]')
          INTO usage_lines
          FROM (SELECT addon_id, sum(quantity) AS total FROM billing.usage
                WHERE subscription_id = sub.id AND invoice_id IS NULL AND recorded_at < (sub.next_billing_date + 1)::timestamptz
                GROUP BY addon_id) u
          JOIN billing.addons a ON a.id = u.addon_id
          JOIN billing.plans p ON p.id = a.plan_id
          WHERE a.prices ? sub.currency;
        lines := lines || usage_lines;

        SELECT coalesce(sum((l->>'quantity')::numeric * (l->>'unit_price')::numeric), 0) INTO positive FROM jsonb_array_elements(lines) l;

        -- Coupon: a negative line taxed like the credit line, so tax is on the discounted amount
        coupon_link := NULL; coupon_text := NULL; discount := NULL;
        SELECT c.link_id, c.description, c.amount INTO coupon_link, coupon_text, discount FROM billing.coupon_for(sub.id, positive) c;
        discount := coalesce(discount, 0);
        IF discount > 0 THEN
          lines := lines || jsonb_build_object('description', coupon_text, 'quantity', 1, 'unit_price', -discount, 'tax_rate_id', tax);
          positive := positive - discount;
          UPDATE billing.subscription_coupons SET periods_applied = periods_applied + 1, last_applied_at = now(),
              remaining = CASE WHEN remaining IS NULL THEN NULL ELSE remaining - 1 END
            WHERE id = coupon_link;
        END IF;

        applied := least(sub.credit_balance, positive);
        IF applied > 0 THEN
          lines := lines || jsonb_build_object('description', 'Credit from an earlier plan change', 'quantity', 1, 'unit_price', -applied, 'tax_rate_id', tax);
        END IF;

        invoice := NULL;
        IF positive - applied > 0 THEN
          invoice := accounting.issue_invoice_from_lines(p_tenant, sub.customer_id, sub.next_billing_date,
            sub.next_billing_date + sub.due_days, sub.currency, NULL, NULL, lines,
            format('Subscription SUB-%s', lpad(sub.number::text, 4, '0')), true);
          UPDATE billing.subscription_invoices SET invoice_id = invoice WHERE id = slot;
          UPDATE billing.usage SET invoice_id = invoice
            WHERE subscription_id = sub.id AND invoice_id IS NULL AND recorded_at < (sub.next_billing_date + 1)::timestamptz;
          created := created + 1;
          IF p_links AND sub.pay_link = 'online' AND billing.attach_link(p_tenant, invoice) THEN
            linked := linked + 1;
          END IF;
        END IF;
        UPDATE billing.subscription_lines SET setup_billed = true WHERE subscription_id = sub.id;
        UPDATE billing.subscriptions SET credit_balance = credit_balance - applied WHERE id = sub.id;
        PERFORM billing.log_event(sub.id, 'invoiced', jsonb_build_object('invoice_id', invoice,
          'invoice_number', (SELECT invoice_number FROM accounting.invoices WHERE id = invoice),
          'amount', (SELECT amount FROM accounting.invoices WHERE id = invoice),
          'period_start', sub.next_billing_date, 'period_end', period_end, 'credit_used', applied)
          || CASE WHEN discount > 0 THEN jsonb_build_object('discount', discount) ELSE '{}'::jsonb END, 'billing',
          least(now(), sub.next_billing_date::timestamptz));
      END IF;

      UPDATE billing.subscriptions SET current_period_start = sub.next_billing_date, next_billing_date = period_end,
          periods_billed = periods_billed + 1
        WHERE id = sub.id
        RETURNING * INTO sub;
    END LOOP;
   EXCEPTION WHEN OTHERS THEN
    created := created_before; linked := linked_before; ended := ended_before;
    failures := failures || jsonb_build_object('number', 'SUB-' || lpad(sub.number::text, 4, '0'), 'error', SQLERRM);
   END;
  END LOOP;

  dunning := billing.refresh_dunning(p_tenant);

  UPDATE billing.rental_orders SET status = 'late', updated_at = now()
    WHERE tenant_id = p_tenant AND status = 'picked_up' AND return_at < now();
  GET DIAGNOSTICS late_rentals = ROW_COUNT;

  RETURN json_build_object('invoices', created, 'ended', ended, 'payment_links', linked, 'dunning_changes', dunning,
    'late_rentals', late_rentals, 'failed', failures);
END;
$function$;

REVOKE ALL ON FUNCTION billing.coupon_json(billing.coupons), billing.coupon_for(uuid, numeric),
  billing.list_coupons(uuid), billing.save_coupon(uuid, jsonb), billing.set_coupon_active(uuid, uuid, boolean),
  billing.subscription_coupon(uuid, uuid), billing.apply_coupon(uuid, uuid, text), billing.remove_coupon(uuid, uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION billing.list_coupons(uuid), billing.save_coupon(uuid, jsonb), billing.set_coupon_active(uuid, uuid, boolean),
  billing.subscription_coupon(uuid, uuid), billing.apply_coupon(uuid, uuid, text), billing.remove_coupon(uuid, uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
