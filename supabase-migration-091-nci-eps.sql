-- Run after supabase-migration-086.
-- IFRS 10 non-controlling interests and IAS 33 earnings per share.
--   Ownership: each company in a group has an ownership % (default 100) held by the group. One company is
--   the parent (the one flagged, otherwise the first added); the parent is always 100%.
--   accounting.consolidated_nci splits consolidated profit and equity between the owners of the parent and
--   the NCI: NCI profit = subsidiary profit x (1 - ownership %), NCI equity = subsidiary net assets x NCI %.
--   It sits alongside accounting.consolidated_pl and accounting.consolidated_bs and does not change them.
--   EPS: a share register of ordinary share movements and a list of dilutive potential shares.
--   Basic EPS = profit for ordinary owners / time-weighted average ordinary shares (day count, inclusive).
--   Bonus issues and share splits count from the start of the period (IAS 33.28). Diluted EPS adds the
--   potential shares most dilutive first and leaves out any that would raise EPS (anti-dilutive).
-- Nothing here posts to the ledger.

CREATE TABLE accounting.group_ownership (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  ownership_pct NUMERIC(7, 4) NOT NULL DEFAULT 100 CHECK (ownership_pct > 0 AND ownership_pct <= 100),
  is_parent BOOLEAN NOT NULL DEFAULT false,
  updated_by UUID,
  updated_at TIMESTAMP NOT NULL DEFAULT now(),
  FOREIGN KEY (tenant_id) REFERENCES accounting.group_companies(tenant_id) ON DELETE CASCADE
);

CREATE TABLE accounting.share_movements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  movement_date DATE NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('issue', 'buyback', 'bonus')),
  shares NUMERIC(18, 2) NOT NULL CHECK (shares > 0),
  note TEXT CHECK (length(note) <= 500),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_share_movements_tenant ON accounting.share_movements (tenant_id, movement_date);

-- Options: incremental shares = shares x (1 - exercise price / average market price), no profit add-back.
-- Convertibles: all shares on conversion, add back the after-tax interest saved in the period.
CREATE TABLE accounting.dilutive_instruments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  kind TEXT NOT NULL CHECK (kind IN ('option', 'convertible')),
  shares NUMERIC(18, 2) NOT NULL CHECK (shares > 0),
  exercise_price NUMERIC(14, 4) CHECK (exercise_price >= 0),
  market_price NUMERIC(14, 4) CHECK (market_price > 0),
  profit_addback NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (profit_addback >= 0),
  issued_on DATE NOT NULL,
  ends_on DATE,
  created_by UUID,
  created_at TIMESTAMP DEFAULT now(),
  CHECK (kind <> 'option' OR (exercise_price IS NOT NULL AND market_price IS NOT NULL)),
  CHECK (ends_on IS NULL OR ends_on >= issued_on)
);
CREATE INDEX idx_dilutive_instruments_tenant ON accounting.dilutive_instruments (tenant_id);

ALTER TABLE accounting.group_ownership ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.share_movements ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.dilutive_instruments ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.group_ownership FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.share_movements FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.dilutive_instruments FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.group_ownership, accounting.share_movements, accounting.dilutive_instruments TO authenticated;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.group_ownership
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.share_movements
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.dilutive_instruments
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- The parent: the flagged company, otherwise the first one added to the group
CREATE FUNCTION accounting.group_parent(p_group uuid)
 RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT c.tenant_id FROM accounting.group_companies c
  LEFT JOIN accounting.group_ownership o ON o.tenant_id = c.tenant_id
  WHERE c.group_id = p_group
  ORDER BY coalesce(o.is_parent, false) DESC, c.added_at, c.tenant_id
  LIMIT 1;
$function$;

-- The group's share of a company, as a fraction. The parent is always 1.
CREATE FUNCTION accounting.group_share(p_group uuid, p_company uuid)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT CASE WHEN p_company = accounting.group_parent(p_group) THEN 1
    ELSE coalesce((SELECT ownership_pct FROM accounting.group_ownership WHERE tenant_id = p_company), 100) / 100 END;
$function$;

CREATE FUNCTION accounting.set_group_ownership(p_tenant uuid, p_company uuid, p_pct numeric, p_parent boolean)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  the_group UUID := accounting.require_group(p_tenant);
BEGIN
  IF NOT EXISTS (SELECT 1 FROM accounting.group_companies WHERE tenant_id = p_company AND group_id = the_group) THEN
    RAISE EXCEPTION 'That company is not in this group';
  END IF;
  IF coalesce(p_parent, false) THEN
    UPDATE accounting.group_ownership o SET is_parent = false, updated_by = auth.uid(), updated_at = now()
      FROM accounting.group_companies c
      WHERE c.tenant_id = o.tenant_id AND c.group_id = the_group AND o.is_parent AND o.tenant_id <> p_company;
    INSERT INTO accounting.group_ownership (tenant_id, ownership_pct, is_parent, updated_by)
      VALUES (p_company, 100, true, auth.uid())
      ON CONFLICT (tenant_id) DO UPDATE SET ownership_pct = 100, is_parent = true, updated_by = auth.uid(), updated_at = now();
    RETURN;
  END IF;
  IF p_company = accounting.group_parent(the_group) THEN
    RAISE EXCEPTION 'This is the parent company. Make another company the parent first.';
  END IF;
  IF p_pct IS NULL OR p_pct <= 0 OR p_pct > 100 THEN
    RAISE EXCEPTION 'Enter an ownership percentage above 0 and up to 100';
  END IF;
  IF p_pct <= 50 THEN
    RAISE EXCEPTION 'At 50%% or less the group usually does not control the company, so it is not consolidated under IFRS 10. Remove it from the group and account for it as an associate.';
  END IF;
  INSERT INTO accounting.group_ownership (tenant_id, ownership_pct, is_parent, updated_by)
    VALUES (p_company, round(p_pct, 4), false, auth.uid())
    ON CONFLICT (tenant_id) DO UPDATE SET ownership_pct = round(p_pct, 4), is_parent = false, updated_by = auth.uid(), updated_at = now();
END;
$function$;

-- Profit and equity split between the owners of the parent and non-controlling interests
CREATE FUNCTION accounting.consolidated_nci(p_tenant uuid, p_from date, p_to date)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  the_group UUID := accounting.require_group(p_tenant);
  parent UUID;
  pl JSON;
  bs JSON;
  result JSON;
BEGIN
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN
    RAISE EXCEPTION 'Choose a period whose start is on or before its end';
  END IF;
  parent := accounting.group_parent(the_group);
  pl := accounting.consolidated_pl(p_tenant, p_from, p_to);
  bs := accounting.consolidated_bs(p_tenant, p_to);

  WITH members AS (
    SELECT c.tenant_id, t.name AS company, c.tenant_id = parent AS is_parent,
      accounting.group_share(the_group, c.tenant_id) AS share,
      accounting.group_rate(the_group, accounting.base_currency(c.tenant_id), p_to, true) AS average_rate,
      accounting.group_rate(the_group, accounting.base_currency(c.tenant_id), p_to, false) AS closing_rate
    FROM accounting.group_companies c JOIN public.tenants t ON t.id = c.tenant_id
    WHERE c.group_id = the_group
  ), profit AS (
    SELECT l.tenant_id, sum(l.credit - l.debit) AS amount
    FROM accounting.journal_lines l
    JOIN accounting.journal_entries e ON e.id = l.entry_id
    JOIN accounting.accounts a ON a.id = l.account_id
    WHERE l.tenant_id IN (SELECT tenant_id FROM members) AND a.type IN ('revenue', 'expense')
      AND e.entry_date BETWEEN p_from AND p_to AND e.source_type <> 'closing'
    GROUP BY l.tenant_id
  ), net_assets AS (
    SELECT l.tenant_id, sum(l.debit - l.credit) AS amount
    FROM accounting.journal_lines l
    JOIN accounting.journal_entries e ON e.id = l.entry_id
    JOIN accounting.accounts a ON a.id = l.account_id
    WHERE l.tenant_id IN (SELECT tenant_id FROM members) AND a.type IN ('asset', 'liability') AND e.entry_date <= p_to
    GROUP BY l.tenant_id
  ), rows AS (
    SELECT m.tenant_id AS id, m.company AS name, m.is_parent, round(m.share * 100, 4) AS ownership_pct,
      round((1 - m.share) * 100, 4) AS nci_pct,
      round(coalesce(p.amount, 0) * m.average_rate, 2) AS profit,
      round(round(coalesce(p.amount, 0) * m.average_rate, 2) * (1 - m.share), 2) AS nci_profit,
      round(coalesce(n.amount, 0) * m.closing_rate, 2) AS net_assets,
      round(round(coalesce(n.amount, 0) * m.closing_rate, 2) * (1 - m.share), 2) AS nci_equity
    FROM members m
    LEFT JOIN profit p ON p.tenant_id = m.tenant_id
    LEFT JOIN net_assets n ON n.tenant_id = m.tenant_id
  ), totals AS (
    SELECT coalesce(sum(nci_profit), 0) AS nci_profit, coalesce(sum(nci_equity), 0) AS nci_equity FROM rows
  )
  SELECT json_build_object(
    'parent', parent,
    'companies', (SELECT json_agg(r ORDER BY r.is_parent DESC, r.name) FROM rows r),
    'net_income', (pl->>'net_income')::numeric,
    'nci_profit', totals.nci_profit,
    'parent_profit', (pl->>'net_income')::numeric - totals.nci_profit,
    'total_equity', (bs->>'total_equity')::numeric,
    'nci_equity', totals.nci_equity,
    'parent_equity', (bs->>'total_equity')::numeric - totals.nci_equity,
    'balanced', (bs->>'balanced')::boolean
  ) INTO result FROM totals;
  RETURN result;
END;
$function$;

CREATE FUNCTION accounting.add_share_movement(p_tenant uuid, p_date date, p_kind text, p_shares numeric, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
  v_after NUMERIC;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_kind NOT IN ('issue', 'buyback', 'bonus') THEN
    RAISE EXCEPTION 'Choose issue, buy-back or bonus issue';
  END IF;
  IF p_date IS NULL THEN
    RAISE EXCEPTION 'Choose a date';
  END IF;
  IF p_shares IS NULL OR p_shares <= 0 THEN
    RAISE EXCEPTION 'Enter a number of shares above zero';
  END IF;
  INSERT INTO accounting.share_movements (tenant_id, movement_date, kind, shares, note, created_by)
    VALUES (p_tenant, p_date, p_kind, round(p_shares, 2), nullif(trim(p_note), ''), auth.uid())
    RETURNING id INTO v_id;
  -- Shares in issue can never go below zero at any date
  SELECT min(running) INTO v_after FROM (
    SELECT sum(CASE WHEN kind = 'buyback' THEN -shares ELSE shares END) OVER (ORDER BY movement_date) AS running
    FROM accounting.share_movements WHERE tenant_id = p_tenant) s;
  IF v_after < 0 THEN
    RAISE EXCEPTION 'That buy-back is more than the shares in issue at that date';
  END IF;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.delete_share_movement(p_tenant uuid, p_movement uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_after NUMERIC;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM accounting.share_movements WHERE id = p_movement AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  SELECT min(running) INTO v_after FROM (
    SELECT sum(CASE WHEN kind = 'buyback' THEN -shares ELSE shares END) OVER (ORDER BY movement_date) AS running
    FROM accounting.share_movements WHERE tenant_id = p_tenant) s;
  IF v_after < 0 THEN
    RAISE EXCEPTION 'Removing this would leave a later buy-back with more shares than were in issue';
  END IF;
END;
$function$;

CREATE FUNCTION accounting.add_dilutive_instrument(p_tenant uuid, p_name text, p_kind text, p_shares numeric,
  p_exercise_price numeric, p_market_price numeric, p_profit_addback numeric, p_issued_on date, p_ends_on date)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF nullif(trim(p_name), '') IS NULL THEN
    RAISE EXCEPTION 'Enter a name';
  END IF;
  IF p_kind NOT IN ('option', 'convertible') THEN
    RAISE EXCEPTION 'Choose options or convertibles';
  END IF;
  IF p_shares IS NULL OR p_shares <= 0 THEN
    RAISE EXCEPTION 'Enter the number of shares it converts into';
  END IF;
  IF p_kind = 'option' AND (p_exercise_price IS NULL OR p_exercise_price < 0 OR p_market_price IS NULL OR p_market_price <= 0) THEN
    RAISE EXCEPTION 'Enter the exercise price and the average market price for the period';
  END IF;
  IF coalesce(p_profit_addback, 0) < 0 THEN
    RAISE EXCEPTION 'The profit add-back cannot be negative';
  END IF;
  IF p_issued_on IS NULL OR (p_ends_on IS NOT NULL AND p_ends_on < p_issued_on) THEN
    RAISE EXCEPTION 'Choose an issue date, and an end date on or after it';
  END IF;
  INSERT INTO accounting.dilutive_instruments (tenant_id, name, kind, shares, exercise_price, market_price, profit_addback,
      issued_on, ends_on, created_by)
    VALUES (p_tenant, trim(p_name), p_kind, round(p_shares, 2),
      CASE WHEN p_kind = 'option' THEN p_exercise_price END, CASE WHEN p_kind = 'option' THEN p_market_price END,
      CASE WHEN p_kind = 'convertible' THEN round(coalesce(p_profit_addback, 0), 2) ELSE 0 END,
      p_issued_on, p_ends_on, auth.uid())
    RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.delete_dilutive_instrument(p_tenant uuid, p_instrument uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM accounting.dilutive_instruments WHERE id = p_instrument AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Not found';
  END IF;
END;
$function$;

-- Basic and diluted EPS for a period
CREATE FUNCTION accounting.eps(p_tenant uuid, p_from date, p_to date)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  days NUMERIC;
  the_group UUID;
  v_profit NUMERIC;
  v_source TEXT;
  v_weighted NUMERIC;
  v_closing NUMERIC;
  v_basic NUMERIC;
  v_num NUMERIC;
  v_den NUMERIC;
  v_try NUMERIC;
  steps JSONB := '[]'::jsonb;
  inst RECORD;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN
    RAISE EXCEPTION 'Choose a period whose start is on or before its end';
  END IF;
  days := p_to - p_from + 1;

  SELECT group_id INTO the_group FROM accounting.group_companies WHERE tenant_id = p_tenant;
  IF the_group IS NOT NULL AND accounting.group_parent(the_group) = p_tenant AND accounting.manages_group(the_group) THEN
    v_profit := (accounting.consolidated_nci(p_tenant, p_from, p_to)->>'parent_profit')::numeric;
    v_source := 'group';
  ELSE
    v_profit := (accounting.profit_and_loss(p_tenant, p_from, p_to)->>'net_income')::numeric;
    v_source := CASE WHEN the_group IS NOT NULL AND accounting.group_parent(the_group) = p_tenant THEN 'company_only' ELSE 'company' END;
  END IF;

  -- Each movement counts from its date to the period end; earlier ones and bonus issues count for the whole period
  SELECT coalesce(sum(CASE WHEN kind = 'buyback' THEN -shares ELSE shares END
      * CASE WHEN kind = 'bonus' OR movement_date < p_from THEN 1 ELSE (p_to - movement_date + 1) / days END), 0),
    coalesce(sum(CASE WHEN kind = 'buyback' THEN -shares ELSE shares END), 0)
    INTO v_weighted, v_closing
    FROM accounting.share_movements WHERE tenant_id = p_tenant AND movement_date <= p_to;

  v_basic := CASE WHEN v_weighted > 0 THEN round(v_profit / v_weighted, 4) END;

  -- Potential shares, weighted for the part of the period they were outstanding
  v_num := v_profit;
  v_den := v_weighted;
  FOR inst IN
    SELECT q.*, CASE WHEN q.inc_shares > 0 THEN q.addback / q.inc_shares END AS ranking FROM (
      SELECT i.id, i.name, i.kind, i.profit_addback AS addback,
        round(CASE WHEN i.kind = 'option' THEN greatest(i.shares * (1 - i.exercise_price / i.market_price), 0) ELSE i.shares END
          * (least(coalesce(i.ends_on, p_to), p_to) - greatest(i.issued_on, p_from) + 1) / days, 4) AS inc_shares
      FROM accounting.dilutive_instruments i
      WHERE i.tenant_id = p_tenant AND i.issued_on <= p_to AND coalesce(i.ends_on, p_to) >= p_from
    ) q ORDER BY ranking NULLS LAST, q.name
  LOOP
    IF inst.inc_shares <= 0 OR v_den <= 0 THEN
      steps := steps || jsonb_build_object('id', inst.id, 'name', inst.name, 'kind', inst.kind, 'shares', inst.inc_shares,
        'addback', inst.addback, 'included', false, 'reason', CASE WHEN v_den <= 0 THEN 'no shares in issue' ELSE 'out of the money' END);
      CONTINUE;
    END IF;
    v_try := (v_num + inst.addback) / (v_den + inst.inc_shares);
    IF v_try < v_num / v_den THEN
      v_num := v_num + inst.addback;
      v_den := v_den + inst.inc_shares;
      steps := steps || jsonb_build_object('id', inst.id, 'name', inst.name, 'kind', inst.kind, 'shares', inst.inc_shares,
        'addback', inst.addback, 'included', true, 'eps_after', round(v_try, 4));
    ELSE
      steps := steps || jsonb_build_object('id', inst.id, 'name', inst.name, 'kind', inst.kind, 'shares', inst.inc_shares,
        'addback', inst.addback, 'included', false, 'reason', 'anti-dilutive');
    END IF;
  END LOOP;

  RETURN json_build_object(
    'from', p_from, 'to', p_to, 'days', days,
    'profit', v_profit, 'profit_source', v_source,
    'weighted_shares', round(v_weighted, 4), 'closing_shares', v_closing,
    'basic_eps', v_basic,
    'diluted_profit', v_num, 'diluted_shares', round(v_den, 4),
    'diluted_eps', CASE WHEN v_den > 0 THEN least(round(v_num / v_den, 4), v_basic) END,
    'potential', steps
  );
END;
$function$;

CREATE FUNCTION accounting.group_reporting_overview(p_tenant uuid)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  the_group UUID;
  v_group JSON;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT group_id INTO the_group FROM accounting.group_companies WHERE tenant_id = p_tenant;
  IF the_group IS NOT NULL THEN
    IF accounting.manages_group(the_group) THEN
      SELECT json_build_object('id', g.id, 'name', g.name, 'currency', g.currency, 'access', true,
        'parent', accounting.group_parent(g.id),
        'companies', (SELECT json_agg(json_build_object('id', t.id, 'name', t.name,
            'is_parent', t.id = accounting.group_parent(g.id),
            'ownership_pct', round(accounting.group_share(g.id, t.id) * 100, 4)) ORDER BY t.name)
          FROM accounting.group_companies c JOIN public.tenants t ON t.id = c.tenant_id WHERE c.group_id = g.id))
        INTO v_group FROM accounting.company_groups g WHERE g.id = the_group;
    ELSE
      SELECT json_build_object('name', g.name, 'access', false) INTO v_group FROM accounting.company_groups g WHERE g.id = the_group;
    END IF;
  END IF;
  RETURN json_build_object(
    'group', v_group,
    'currency', accounting.base_currency(p_tenant),
    'movements', (SELECT coalesce(json_agg(json_build_object('id', id, 'date', movement_date, 'kind', kind, 'shares', shares, 'note', note)
        ORDER BY movement_date, created_at), '[]'::json) FROM accounting.share_movements WHERE tenant_id = p_tenant),
    'instruments', (SELECT coalesce(json_agg(json_build_object('id', id, 'name', name, 'kind', kind, 'shares', shares,
        'exercise_price', exercise_price, 'market_price', market_price, 'profit_addback', profit_addback,
        'issued_on', issued_on, 'ends_on', ends_on) ORDER BY issued_on, name), '[]'::json)
      FROM accounting.dilutive_instruments WHERE tenant_id = p_tenant)
  );
END;
$function$;

REVOKE EXECUTE ON FUNCTION accounting.group_parent(uuid), accounting.group_share(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.set_group_ownership(uuid, uuid, numeric, boolean),
  accounting.consolidated_nci(uuid, date, date),
  accounting.add_share_movement(uuid, date, text, numeric, text), accounting.delete_share_movement(uuid, uuid),
  accounting.add_dilutive_instrument(uuid, text, text, numeric, numeric, numeric, numeric, date, date),
  accounting.delete_dilutive_instrument(uuid, uuid),
  accounting.eps(uuid, date, date), accounting.group_reporting_overview(uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.set_group_ownership(uuid, uuid, numeric, boolean),
  accounting.consolidated_nci(uuid, date, date),
  accounting.add_share_movement(uuid, date, text, numeric, text), accounting.delete_share_movement(uuid, uuid),
  accounting.add_dilutive_instrument(uuid, text, text, numeric, numeric, numeric, numeric, date, date),
  accounting.delete_dilutive_instrument(uuid, uuid),
  accounting.eps(uuid, date, date), accounting.group_reporting_overview(uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
