-- 5310 Never-Fined Shield (wave 2, pain: "tax deadlines scare me; fines kill me")
-- Pieces that already existed: country packs carry the return cycle (core.country_packs, 125), core.add_tax_dates
-- writes tax deadlines into grc.key_dates, and grc.send_alerts (cron governance-alerts) reminds inside remind_days.
-- Gaps closed here:
--   1. Dates were only added when an owner pressed a button. A daily job now keeps the next 4 returns on file for
--      every company whose country pack has a cycle.
--   2. A filed tax return did not tick off its deadline. The job now marks a deadline done when a filed return
--      (einvoice.tax_returns) covers the same period end.
--   3. No single screen. core.tax_shield gives the status list with days left and what is missing in setup.
-- Fine amounts are NOT shown: the country packs hold no verified penalty data, and we do not guess.

-- The date writer without the sign-in check, so the daily job can use it. add_tax_dates keeps its owner check.
CREATE OR REPLACE FUNCTION core._add_tax_dates(p_tenant uuid, p_count int, p_owner uuid)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c record; v_months int; v_period_end date; v_due date; v_title text; v_added int := 0; i int; guard int;
BEGIN
  FOR c IN SELECT p.* FROM core.country_packs p JOIN core.tenant_countries t ON t.country = p.code AND t.tenant_id = p_tenant
            WHERE p.tax_return_every IS NOT NULL AND p.tax_return_due_days IS NOT NULL LOOP
    v_months := CASE c.tax_return_every WHEN 'month' THEN 1 WHEN 'two_months' THEN 2 WHEN 'quarter' THEN 3 ELSE 12 END;
    v_period_end := (date_trunc('year', current_date)
                     + make_interval(months => ((extract(month FROM current_date)::int - 1) / v_months) * v_months))::date - 1;
    i := 0; guard := 0;
    WHILE i < least(greatest(coalesce(p_count, 4), 1), 12) AND guard < 30 LOOP
      guard := guard + 1;
      v_due := v_period_end + c.tax_return_due_days;
      IF v_due >= current_date THEN
        v_title := coalesce(c.tax_name, 'Tax') || ' return, ' || c.name || ', period to ' || to_char(v_period_end, 'DD Mon YYYY');
        IF NOT EXISTS (SELECT 1 FROM grc.key_dates k WHERE k.tenant_id = p_tenant AND k.kind = 'tax' AND k.title = v_title) THEN
          INSERT INTO grc.key_dates (tenant_id, title, kind, due_on, repeats, remind_days, owner_id, note)
          VALUES (p_tenant, v_title, 'tax', v_due, 'none', 14, p_owner,
                  'Added from the ' || c.name || ' country pack. Usual cycle: every ' || replace(c.tax_return_every, '_', ' ') || ', due '
                  || c.tax_return_due_days || ' days after the period. Check your own filing frequency.');
          v_added := v_added + 1;
        END IF;
        i := i + 1;
      END IF;
      v_period_end := ((v_period_end + 1) + make_interval(months => v_months))::date - 1;
    END LOOP;
  END LOOP;
  RETURN v_added;
END $$;

CREATE OR REPLACE FUNCTION core.add_tax_dates(p_tenant uuid, p_count int DEFAULT 4)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can add tax dates';
  END IF;
  RETURN core._add_tax_dates(p_tenant, p_count, auth.uid());
END $$;

-- The period end written in a tax deadline title ("..., period to 31 Dec 2026")
CREATE OR REPLACE FUNCTION core.tax_title_period_end(p_title text)
RETURNS date LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE m text;
BEGIN
  m := substring(p_title FROM 'period to ([0-9]{2} [A-Za-z]{3} [0-9]{4})$');
  IF m IS NULL THEN RETURN NULL; END IF;
  RETURN to_date(m, 'DD Mon YYYY');
EXCEPTION WHEN others THEN RETURN NULL;
END $$;

-- Tick off deadlines whose return has been filed. Returns how many were ticked.
CREATE OR REPLACE FUNCTION core._tax_shield_sync(p_tenant uuid)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n int;
BEGIN
  UPDATE grc.key_dates k SET done_on = r.filed_on
  FROM einvoice.tax_returns r
  WHERE k.tenant_id = p_tenant AND k.kind = 'tax' AND k.done_on IS NULL
    AND r.tenant_id = p_tenant AND r.status = 'filed' AND r.filed_on IS NOT NULL
    AND r.period_to = core.tax_title_period_end(k.title);
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

-- Daily: keep 4 returns ahead for every company with a country cycle, and tick off filed ones
CREATE OR REPLACE FUNCTION core.tax_shield_daily()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t record; v_added int := 0; v_done int := 0;
BEGIN
  FOR t IN
    SELECT DISTINCT tc.tenant_id,
      (SELECT m.user_id FROM public.tenant_members m WHERE m.tenant_id = tc.tenant_id AND m.role = 'owner' ORDER BY m.user_id LIMIT 1) AS owner
    FROM core.tenant_countries tc JOIN core.country_packs p ON p.code = tc.country
    WHERE p.tax_return_every IS NOT NULL AND p.tax_return_due_days IS NOT NULL
  LOOP
    BEGIN
      v_done := v_done + core._tax_shield_sync(t.tenant_id);
      v_added := v_added + core._add_tax_dates(t.tenant_id, 4, t.owner);
    EXCEPTION WHEN others THEN
      RAISE WARNING 'Tax shield for % failed: %', t.tenant_id, SQLERRM;
    END;
  END LOOP;
  RETURN jsonb_build_object('added', v_added, 'ticked', v_done);
END $$;

-- The screen
CREATE OR REPLACE FUNCTION core.tax_shield(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text;
BEGIN
  SELECT m.role INTO v_role FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid();
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM core._tax_shield_sync(p_tenant);
  RETURN jsonb_build_object(
    'can_edit', v_role IN ('owner', 'admin'),
    'countries', (SELECT coalesce(jsonb_agg(jsonb_build_object('code', p.code, 'name', p.name, 'is_home', tc.is_home,
        'tax_name', p.tax_name, 'every', p.tax_return_every, 'due_days', p.tax_return_due_days,
        'has_cycle', p.tax_return_every IS NOT NULL AND p.tax_return_due_days IS NOT NULL)
        ORDER BY NOT coalesce(tc.is_home, false), p.name), '[]')
      FROM core.tenant_countries tc JOIN core.country_packs p ON p.code = tc.country WHERE tc.tenant_id = p_tenant),
    'items', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', k.id, 'title', k.title, 'due_on', k.due_on,
        'days_left', k.due_on - current_date, 'done_on', k.done_on,
        'period_end', core.tax_title_period_end(k.title),
        'status', CASE WHEN k.done_on IS NOT NULL THEN 'done'
                       WHEN k.due_on < current_date THEN 'late'
                       WHEN k.due_on - current_date <= 7 THEN 'urgent'
                       WHEN k.due_on - current_date <= 14 THEN 'soon' ELSE 'ok' END)
        ORDER BY (k.done_on IS NOT NULL), k.due_on), '[]')
      FROM grc.key_dates k
      WHERE k.tenant_id = p_tenant AND k.kind = 'tax'
        AND (k.done_on IS NULL OR k.done_on >= current_date - 90)),
    'filed_recent', (SELECT count(*) FROM einvoice.tax_returns r WHERE r.tenant_id = p_tenant AND r.status = 'filed'
                     AND r.filed_on >= current_date - 365));
END $$;

REVOKE ALL ON FUNCTION core._add_tax_dates(uuid, int, uuid), core._tax_shield_sync(uuid), core.tax_shield_daily()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION core.tax_shield(uuid), core.add_tax_dates(uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.tax_shield(uuid), core.add_tax_dates(uuid, int) TO authenticated;

SELECT cron.unschedule('tax-shield-daily') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'tax-shield-daily');
SELECT cron.schedule('tax-shield-daily', '30 5 * * *', $$SELECT core.tax_shield_daily()$$);
