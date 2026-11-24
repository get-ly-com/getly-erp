-- 742: Studio memberships and class packs: recurring dues, freeze, cancel, session credits.
-- Dues are raised as Accounting invoices (or collected by a linked billing subscription).

CREATE OR REPLACE FUNCTION scheduler.studio_step(p_day DATE, p_period TEXT)
RETURNS DATE LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT (p_day + CASE p_period WHEN 'week' THEN interval '7 days' WHEN 'year' THEN interval '1 year' ELSE interval '1 month' END)::date;
$$;

-- Class rules on a service: late-cancel window and fee, no-show fee, online deposit, credits used
CREATE OR REPLACE FUNCTION scheduler.studio_save_rules(p_tenant UUID, p_service UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  UPDATE scheduler.services SET
    late_cancel_hours = coalesce(nullif(p_data->>'late_cancel_hours', '')::int, late_cancel_hours),
    late_cancel_fee = coalesce(nullif(p_data->>'late_cancel_fee', '')::numeric, late_cancel_fee),
    no_show_fee = coalesce(nullif(p_data->>'no_show_fee', '')::numeric, no_show_fee),
    deposit_pct = coalesce(nullif(p_data->>'deposit_pct', '')::numeric, deposit_pct),
    credits_per_booking = coalesce(nullif(p_data->>'credits_per_booking', '')::int, credits_per_booking),
    capacity = coalesce(nullif(p_data->>'capacity', '')::int, capacity),
    updated_at = now()
  WHERE id = p_service AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Service not found'; END IF;
  RETURN (SELECT row_to_json(s) FROM (SELECT id, name, capacity, late_cancel_hours, late_cancel_fee, no_show_fee, deposit_pct, credits_per_booking
    FROM scheduler.services WHERE id = p_service) s);
END $$;

CREATE OR REPLACE FUNCTION scheduler.studio_save_plan(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  pid UUID := nullif(p_data->>'id', '')::uuid;
  k TEXT := coalesce(nullif(p_data->>'kind', ''), 'membership');
  row_id UUID;
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF k NOT IN ('membership', 'pack') THEN RAISE EXCEPTION 'Choose membership or class pack'; END IF;
  IF k = 'pack' AND nullif(p_data->>'credits', '') IS NULL THEN RAISE EXCEPTION 'A class pack needs a number of classes'; END IF;
  IF pid IS NULL THEN
    INSERT INTO scheduler.studio_plans (tenant_id, name, kind, price, period, credits, valid_days, freeze_max_days, active)
      VALUES (p_tenant, btrim(p_data->>'name'), k, coalesce(nullif(p_data->>'price', '')::numeric, 0),
        coalesce(nullif(p_data->>'period', ''), 'month'), nullif(p_data->>'credits', '')::int, nullif(p_data->>'valid_days', '')::int,
        coalesce(nullif(p_data->>'freeze_max_days', '')::int, 60), coalesce((p_data->>'active')::boolean, true))
      RETURNING id INTO row_id;
  ELSE
    UPDATE scheduler.studio_plans SET name = btrim(p_data->>'name'), kind = k, price = coalesce(nullif(p_data->>'price', '')::numeric, 0),
      period = coalesce(nullif(p_data->>'period', ''), 'month'), credits = nullif(p_data->>'credits', '')::int,
      valid_days = nullif(p_data->>'valid_days', '')::int, freeze_max_days = coalesce(nullif(p_data->>'freeze_max_days', '')::int, 60),
      active = coalesce((p_data->>'active')::boolean, true)
    WHERE id = pid AND tenant_id = p_tenant RETURNING id INTO row_id;
    IF row_id IS NULL THEN RAISE EXCEPTION 'Plan not found'; END IF;
  END IF;
  RETURN json_build_object('id', row_id);
EXCEPTION WHEN unique_violation THEN
  RAISE EXCEPTION 'A plan with this name already exists';
END $$;

-- Sell a membership or pack: first dues invoice now, credits loaded
CREATE OR REPLACE FUNCTION scheduler.studio_start_membership(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  p scheduler.studio_plans;
  who UUID := nullif(p_data->>'contact_id', '')::uuid;
  starts DATE := coalesce(nullif(p_data->>'started_on', '')::date, current_date);
  sub UUID := nullif(p_data->>'subscription_id', '')::uuid;
  inv UUID;
  mid UUID;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO p FROM scheduler.studio_plans WHERE id = nullif(p_data->>'plan_id', '')::uuid AND tenant_id = p_tenant AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose a plan'; END IF;
  IF NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = who AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the member'; END IF;
  IF sub IS NOT NULL AND NOT EXISTS (SELECT 1 FROM billing.subscriptions WHERE id = sub AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Billing subscription not found'; END IF;
  -- Dues collected by a billing subscription are not invoiced here as well
  IF p.price > 0 AND sub IS NULL THEN
    inv := scheduler.studio_invoice(p_tenant, who,
      p.name || CASE WHEN p.kind = 'pack' THEN ' (' || p.credits || ' classes)' ELSE ' dues from ' || to_char(starts, 'DD Mon YYYY') END,
      p.price, 'Studio ' || p.kind);
  END IF;
  INSERT INTO scheduler.studio_memberships (tenant_id, plan_id, contact_id, started_on, next_due, expires_on, credits_left,
      subscription_id, last_invoice_id, notes, created_by)
    VALUES (p_tenant, p.id, who, starts,
      CASE WHEN p.kind = 'membership' THEN scheduler.studio_step(starts, p.period) END,
      CASE WHEN p.valid_days IS NOT NULL THEN starts + p.valid_days END,
      p.credits, sub, inv, nullif(btrim(coalesce(p_data->>'notes', '')), ''), auth.uid())
    RETURNING id INTO mid;
  IF p.credits IS NOT NULL THEN
    INSERT INTO scheduler.studio_credit_moves (tenant_id, membership_id, change, reason, created_by)
      VALUES (p_tenant, mid, p.credits, 'Started ' || p.name, auth.uid());
  END IF;
  RETURN json_build_object('id', mid, 'invoice_id', inv);
END $$;

-- Freeze, unfreeze, cancel, or add credits
CREATE OR REPLACE FUNCTION scheduler.studio_membership_action(p_tenant UUID, p_membership UUID, p_action TEXT, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  m scheduler.studio_memberships;
  p scheduler.studio_plans;
  d1 DATE;
  d2 DATE;
  n INT;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO m FROM scheduler.studio_memberships WHERE id = p_membership AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Membership not found'; END IF;
  SELECT * INTO p FROM scheduler.studio_plans WHERE id = m.plan_id;
  IF p_action = 'freeze' THEN
    IF m.status <> 'active' THEN RAISE EXCEPTION 'Only an active membership can be frozen'; END IF;
    d1 := coalesce(nullif(p_data->>'from', '')::date, current_date);
    d2 := nullif(p_data->>'until', '')::date;
    IF d2 IS NULL OR d2 <= d1 THEN RAISE EXCEPTION 'Choose when the freeze ends'; END IF;
    IF d2 - d1 > p.freeze_max_days THEN RAISE EXCEPTION 'This plan allows at most % days frozen', p.freeze_max_days; END IF;
    -- Frozen days are not charged: the next due date and pack expiry move out by the freeze
    UPDATE scheduler.studio_memberships SET status = CASE WHEN d1 <= current_date THEN 'frozen' ELSE status END,
      frozen_from = d1, frozen_until = d2,
      next_due = CASE WHEN next_due IS NOT NULL THEN next_due + (d2 - d1) END,
      expires_on = CASE WHEN expires_on IS NOT NULL THEN expires_on + (d2 - d1) END
    WHERE id = m.id;
  ELSIF p_action = 'unfreeze' THEN
    IF m.status <> 'frozen' THEN RAISE EXCEPTION 'This membership is not frozen'; END IF;
    UPDATE scheduler.studio_memberships SET status = 'active',
      next_due = CASE WHEN next_due IS NOT NULL AND frozen_until > current_date THEN next_due - (frozen_until - current_date) ELSE next_due END,
      frozen_until = current_date WHERE id = m.id;
  ELSIF p_action = 'cancel' THEN
    IF m.status IN ('cancelled', 'expired') THEN RAISE EXCEPTION 'This membership has already ended'; END IF;
    d1 := coalesce(nullif(p_data->>'on', '')::date, current_date);
    UPDATE scheduler.studio_memberships SET cancel_on = d1, cancel_reason = nullif(btrim(coalesce(p_data->>'reason', '')), ''),
      status = CASE WHEN d1 <= current_date THEN 'cancelled' ELSE status END,
      next_due = CASE WHEN d1 <= current_date THEN NULL ELSE next_due END
    WHERE id = m.id;
  ELSIF p_action = 'add_credits' THEN
    n := nullif(p_data->>'credits', '')::int;
    IF n IS NULL OR n = 0 OR abs(n) > 500 THEN RAISE EXCEPTION 'Enter the number of credits'; END IF;
    IF m.credits_left IS NULL THEN RAISE EXCEPTION 'This membership is unlimited'; END IF;
    IF m.credits_left + n < 0 THEN RAISE EXCEPTION 'That would leave fewer than 0 credits'; END IF;
    UPDATE scheduler.studio_memberships SET credits_left = credits_left + n WHERE id = m.id;
    INSERT INTO scheduler.studio_credit_moves (tenant_id, membership_id, change, reason, created_by)
      VALUES (p_tenant, m.id, n, left(coalesce(nullif(btrim(coalesce(p_data->>'reason', '')), ''), 'Adjusted by the team'), 200), auth.uid());
  ELSE
    RAISE EXCEPTION 'Unknown action';
  END IF;
  RETURN (SELECT row_to_json(x) FROM scheduler.studio_memberships x WHERE x.id = m.id);
END $$;

-- Run the dues: renew what is due, end cancellations, expire packs, lift finished freezes
CREATE OR REPLACE FUNCTION scheduler.studio_run_dues(p_tenant UUID, p_date DATE)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  d DATE := coalesce(p_date, current_date);
  m RECORD;
  inv UUID;
  billed INT := 0;
  total NUMERIC := 0;
  ended INT := 0;
  expired INT := 0;
  thawed INT := 0;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  UPDATE scheduler.studio_memberships SET status = 'active' WHERE tenant_id = p_tenant AND status = 'frozen' AND frozen_until <= d;
  GET DIAGNOSTICS thawed = ROW_COUNT;
  UPDATE scheduler.studio_memberships SET status = 'frozen' WHERE tenant_id = p_tenant AND status = 'active'
    AND frozen_from <= d AND frozen_until > d;
  UPDATE scheduler.studio_memberships SET status = 'cancelled', next_due = NULL
    WHERE tenant_id = p_tenant AND status IN ('active', 'frozen') AND cancel_on <= d;
  GET DIAGNOSTICS ended = ROW_COUNT;
  UPDATE scheduler.studio_memberships SET status = 'expired'
    WHERE tenant_id = p_tenant AND status = 'active' AND expires_on < d;
  GET DIAGNOSTICS expired = ROW_COUNT;
  FOR m IN SELECT sm.*, p.name plan_name, p.price, p.period, p.credits plan_credits FROM scheduler.studio_memberships sm
      JOIN scheduler.studio_plans p ON p.id = sm.plan_id
      WHERE sm.tenant_id = p_tenant AND sm.status = 'active' AND p.kind = 'membership' AND sm.next_due <= d FOR UPDATE OF sm LOOP
    inv := NULL;
    IF m.price > 0 AND m.subscription_id IS NULL THEN
      inv := scheduler.studio_invoice(p_tenant, m.contact_id, m.plan_name || ' dues from ' || to_char(m.next_due, 'DD Mon YYYY'), m.price, 'Studio membership dues');
      total := total + m.price;
    END IF;
    UPDATE scheduler.studio_memberships SET next_due = scheduler.studio_step(m.next_due, m.period),
      credits_left = m.plan_credits, last_invoice_id = coalesce(inv, last_invoice_id) WHERE id = m.id;
    IF m.plan_credits IS NOT NULL THEN
      INSERT INTO scheduler.studio_credit_moves (tenant_id, membership_id, change, reason, created_by)
        VALUES (p_tenant, m.id, m.plan_credits - coalesce(m.credits_left, 0), 'Renewed: credits reset to ' || m.plan_credits, auth.uid());
    END IF;
    billed := billed + 1;
  END LOOP;
  RETURN json_build_object('renewed', billed, 'invoiced', total, 'cancelled', ended, 'expired', expired, 'unfrozen', thawed);
END $$;

-- Members list with plans, credits and history
CREATE OR REPLACE FUNCTION scheduler.studio_members(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r TEXT := scheduler.role_of(p_tenant);
BEGIN
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'can_edit', r <> 'viewer', 'can_manage', r IN ('owner', 'admin'),
    'plans', coalesce((SELECT json_agg(row_to_json(p) ORDER BY p.kind, p.name) FROM scheduler.studio_plans p WHERE p.tenant_id = p_tenant), '[]'),
    'memberships', coalesce((SELECT json_agg(json_build_object('id', m.id, 'contact_id', m.contact_id, 'member', c.name, 'email', c.email,
        'plan_id', m.plan_id, 'plan', p.name, 'kind', p.kind, 'price', p.price, 'period', p.period, 'status', m.status,
        'started_on', m.started_on, 'next_due', m.next_due, 'expires_on', m.expires_on, 'credits_left', m.credits_left, 'plan_credits', p.credits,
        'frozen_from', m.frozen_from, 'frozen_until', m.frozen_until, 'cancel_on', m.cancel_on, 'cancel_reason', m.cancel_reason,
        'subscription_id', m.subscription_id, 'last_invoice', (SELECT invoice_number FROM accounting.invoices WHERE id = m.last_invoice_id),
        'classes_booked', (SELECT count(*) FROM scheduler.bookings b WHERE b.membership_id = m.id AND b.status = 'booked'),
        'moves', (SELECT coalesce(json_agg(json_build_object('change', cm.change, 'reason', cm.reason, 'at', cm.created_at) ORDER BY cm.created_at DESC), '[]')
          FROM (SELECT * FROM scheduler.studio_credit_moves WHERE membership_id = m.id ORDER BY created_at DESC LIMIT 10) cm))
      ORDER BY m.status, c.name)
      FROM scheduler.studio_memberships m JOIN crm.contacts c ON c.id = m.contact_id JOIN scheduler.studio_plans p ON p.id = m.plan_id
      WHERE m.tenant_id = p_tenant), '[]'),
    'contacts', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name, 'email', email) ORDER BY name)
      FROM (SELECT id, name, email FROM crm.contacts WHERE tenant_id = p_tenant ORDER BY name LIMIT 500) c), '[]')
  );
END $$;

DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY['studio_save_rules(uuid,uuid,jsonb)','studio_save_plan(uuid,jsonb)','studio_start_membership(uuid,jsonb)',
    'studio_membership_action(uuid,uuid,text,jsonb)','studio_run_dues(uuid,date)','studio_members(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION scheduler.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION scheduler.%s TO authenticated', f);
  END LOOP;
END $$;
