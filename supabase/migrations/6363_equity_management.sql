-- Equity management: stock option/RSU/share grants for employees, their vesting schedule, and
-- an aggregate overview with a rough fully-diluted overhang. Migration 6363.
--
-- ALREADY LIVE: comp.equity_grants, comp.settings (share_price/share_price_date),
-- comp.months_between, comp.vested_units, comp.save_grant, comp.cancel_grant and
-- comp.save_share_price already exist in production, applied directly -- there is no earlier
-- migration file for any of them (nor for the rest of the comp schema: grades, bands, benefit
-- plans, pay items, cycles and so on are all live with no migration history in this repo; that
-- wider drift is out of scope here and is flagged separately, not fixed by this file). This
-- migration is written for repo parity on the equity pieces only: every statement is idempotent
-- (CREATE ... IF NOT EXISTS / CREATE OR REPLACE), so applying it against the live database is a
-- no-op except for the one new piece, comp.equity_overview, which did not exist before.
-- Nothing in this file was run against the live project by this change.
--
-- Grants: comp.equity_grants.kind is 'options' | 'rsu' | 'shares' (no ISO/NSO split -- the live
-- schema treats all options alike; adding that distinction would need a new check constraint and
-- is left for a later migration). Vesting is cliff-then-linear, calculated monthly by
-- comp.vested_units (no vesting_frequency column exists live, so every grant vests month by
-- month; quarterly/annual stepping is supported in the hr-service vesting calc as a pure
-- function for future use, but nothing in the stored schema persists it yet).
--
-- Access: comp.save_grant and comp.cancel_grant already restrict writes to owners and admins
-- (comp.require_hr), matching the pattern used for pay equity (migration 6290) and the rest of
-- comp. Reading the raw comp.equity_grants rows (via the "access_view"/"own_rows" policies
-- already live) depends on the compensation.view permission and comp.own_or_payroll, which can
-- include accountant when a tenant has turned on hr.settings.accountants_run_payroll -- an
-- existing, tenant-configurable choice this migration does not change. comp.equity_overview is
-- new: it is deliberately open to every tenant member (owner, admin, accountant, viewer) because
-- it returns aggregate totals only -- no employee, no strike price, no individual grant.
--
-- Undo: drop function comp.equity_overview(uuid, numeric);
--       (everything else here already existed before this migration and is left in place)

CREATE SCHEMA IF NOT EXISTS comp;

-- 1. The grant itself.
CREATE TABLE IF NOT EXISTS comp.equity_grants (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES tenants (id) ON DELETE CASCADE,
  employee_id UUID NOT NULL REFERENCES hr.employees (id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('options', 'rsu', 'shares')),
  units NUMERIC NOT NULL CHECK (units > 0),
  strike_price NUMERIC NOT NULL DEFAULT 0 CHECK (strike_price >= 0),
  grant_date DATE NOT NULL,
  vesting_start DATE NOT NULL,
  cliff_months INTEGER NOT NULL DEFAULT 12 CHECK (cliff_months >= 0),
  vesting_months INTEGER NOT NULL DEFAULT 48 CHECK (vesting_months > 0 AND vesting_months >= cliff_months),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'cancelled')),
  cancelled_on DATE,
  note TEXT,
  created_by UUID REFERENCES auth.users (id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_equity_grants_tenant ON comp.equity_grants (tenant_id);
CREATE INDEX IF NOT EXISTS idx_equity_grants_employee ON comp.equity_grants (tenant_id, employee_id);

ALTER TABLE comp.equity_grants ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS access_view ON comp.equity_grants;
CREATE POLICY access_view ON comp.equity_grants FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('compensation.view'::text)));

DROP POLICY IF EXISTS own_rows ON comp.equity_grants;
CREATE POLICY own_rows ON comp.equity_grants FOR SELECT TO authenticated
  USING (comp.own_or_payroll(tenant_id, employee_id));

REVOKE ALL ON comp.equity_grants FROM public, anon;
GRANT SELECT ON comp.equity_grants TO authenticated;
-- No INSERT/UPDATE/DELETE grant to authenticated: every write goes through comp.save_grant /
-- comp.cancel_grant (SECURITY DEFINER, owner/admin only), same as the rest of comp.

-- 2. Company-wide settings this module reads: the current share price, used to value grants and
--    to work out a rough fully-diluted overhang. comp.settings may already carry other columns
--    for other comp features; only share_price/share_price_date belong to equity.
CREATE TABLE IF NOT EXISTS comp.settings (
  tenant_id UUID PRIMARY KEY REFERENCES tenants (id) ON DELETE CASCADE,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE comp.settings ADD COLUMN IF NOT EXISTS share_price NUMERIC;
ALTER TABLE comp.settings ADD COLUMN IF NOT EXISTS share_price_date DATE;

ALTER TABLE comp.settings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS access_view ON comp.settings;
CREATE POLICY access_view ON comp.settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('compensation.view'::text)));

DROP POLICY IF EXISTS payroll_rows ON comp.settings;
CREATE POLICY payroll_rows ON comp.settings FOR SELECT TO authenticated
  USING (comp.is_payroll(tenant_id));

REVOKE ALL ON comp.settings FROM public, anon;
GRANT SELECT ON comp.settings TO authenticated;

-- 3. Vesting math: whole months elapsed, then cliff-then-linear, floored to whole units.
CREATE OR REPLACE FUNCTION comp.months_between(p_from DATE, p_to DATE)
 RETURNS INTEGER
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  SELECT CASE WHEN p_to < p_from THEN 0 ELSE
    ((extract(year FROM p_to) - extract(year FROM p_from)) * 12 + extract(month FROM p_to) - extract(month FROM p_from)
      - CASE WHEN extract(day FROM p_to) < extract(day FROM p_from) THEN 1 ELSE 0 END)::int END;
$function$;

CREATE OR REPLACE FUNCTION comp.vested_units(p_units NUMERIC, p_start DATE, p_cliff INTEGER, p_months INTEGER, p_as_of DATE)
 RETURNS NUMERIC
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  SELECT CASE
    WHEN comp.months_between(p_start, p_as_of) < p_cliff OR p_as_of < p_start THEN 0
    WHEN comp.months_between(p_start, p_as_of) >= p_months THEN p_units
    ELSE floor(p_units * comp.months_between(p_start, p_as_of) / p_months) END;
$function$;

-- 4. Writes: owners and admins only, same gate as every other comp RPC.
CREATE OR REPLACE FUNCTION comp.save_grant(p_tenant UUID, p_employee UUID, p_kind TEXT, p_units NUMERIC, p_strike NUMERIC,
    p_grant_date DATE, p_vesting_start DATE, p_cliff INTEGER, p_months INTEGER, p_note TEXT)
 RETURNS UUID
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
BEGIN
  PERFORM comp.require_hr(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Employee not found';
  END IF;
  IF p_kind IS NULL OR p_kind NOT IN ('options','rsu','shares') THEN
    RAISE EXCEPTION 'Choose options, rsu or shares';
  END IF;
  IF p_kind = 'options' AND p_strike IS NULL THEN
    RAISE EXCEPTION 'Options need a strike price';
  END IF;
  INSERT INTO comp.equity_grants (tenant_id, employee_id, kind, units, strike_price, grant_date, vesting_start,
      cliff_months, vesting_months, status, note, created_by)
    VALUES (p_tenant, p_employee, p_kind, p_units, CASE WHEN p_kind = 'options' THEN p_strike ELSE 0 END, p_grant_date,
      coalesce(p_vesting_start, p_grant_date), coalesce(p_cliff, 12), coalesce(p_months, 48), 'active',
      nullif(trim(p_note), ''), auth.uid())
    RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION comp.cancel_grant(p_tenant UUID, p_grant UUID, p_date DATE)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM comp.require_hr(p_tenant);
  UPDATE comp.equity_grants SET status = 'cancelled', cancelled_on = coalesce(p_date, current_date)
    WHERE id = p_grant AND tenant_id = p_tenant AND status = 'active';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Active grant not found';
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION comp.save_share_price(p_tenant UUID, p_price NUMERIC, p_date DATE)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM comp.require_hr(p_tenant);
  INSERT INTO comp.settings (tenant_id, share_price, share_price_date, updated_at)
    VALUES (p_tenant, p_price, coalesce(p_date, current_date), now())
    ON CONFLICT (tenant_id) DO UPDATE SET share_price = excluded.share_price,
      share_price_date = excluded.share_price_date, updated_at = now();
END;
$function$;

REVOKE ALL ON FUNCTION comp.save_grant(UUID, UUID, TEXT, NUMERIC, NUMERIC, DATE, DATE, INTEGER, INTEGER, TEXT) FROM public, anon;
GRANT EXECUTE ON FUNCTION comp.save_grant(UUID, UUID, TEXT, NUMERIC, NUMERIC, DATE, DATE, INTEGER, INTEGER, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION comp.cancel_grant(UUID, UUID, DATE) FROM public, anon;
GRANT EXECUTE ON FUNCTION comp.cancel_grant(UUID, UUID, DATE) TO authenticated;
REVOKE ALL ON FUNCTION comp.save_share_price(UUID, NUMERIC, DATE) FROM public, anon;
GRANT EXECUTE ON FUNCTION comp.save_share_price(UUID, NUMERIC, DATE) TO authenticated;

-- 5. New: an aggregate-only overview any tenant member can read (owner, admin, accountant,
--    viewer alike) -- total outstanding/vested/unvested units and value, and a rough
--    fully-diluted overhang when the caller knows how many shares the company has. No
--    shares-outstanding concept exists anywhere in this schema, so it is an optional input here
--    rather than a new cap-table table.
CREATE OR REPLACE FUNCTION comp.equity_overview(p_tenant UUID, p_shares_outstanding NUMERIC DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_price NUMERIC;
  v_as_of DATE := current_date;
  v_outstanding NUMERIC;
  v_vested NUMERIC;
  v_vested_value NUMERIC;
  v_unvested_value NUMERIC;
  v_by_kind jsonb;
BEGIN
  PERFORM access.check(p_tenant, false, hr.is_member(p_tenant), 'You are not a member of this company');
  IF p_shares_outstanding IS NOT NULL AND (p_shares_outstanding <= 0 OR p_shares_outstanding >= 1e15) THEN
    RAISE EXCEPTION 'Enter a valid number of shares outstanding';
  END IF;

  SELECT share_price INTO v_price FROM comp.settings WHERE tenant_id = p_tenant;

  WITH g AS (
    SELECT q.kind, q.units, q.strike_price,
      comp.vested_units(q.units, q.vesting_start, q.cliff_months, q.vesting_months,
        CASE WHEN q.status = 'cancelled' THEN least(q.cancelled_on, v_as_of) ELSE v_as_of END) AS vested
    FROM comp.equity_grants q
    WHERE q.tenant_id = p_tenant AND q.status = 'active'
  )
  SELECT coalesce(sum(g.units), 0), coalesce(sum(g.vested), 0),
    coalesce(sum(CASE WHEN g.kind = 'options' THEN greatest(coalesce(v_price, 0) - coalesce(g.strike_price, 0), 0) * g.vested
      ELSE coalesce(v_price, 0) * g.vested END), 0),
    coalesce(sum(CASE WHEN g.kind = 'options' THEN greatest(coalesce(v_price, 0) - coalesce(g.strike_price, 0), 0) * (g.units - g.vested)
      ELSE coalesce(v_price, 0) * (g.units - g.vested) END), 0)
  INTO v_outstanding, v_vested, v_vested_value, v_unvested_value
  FROM g;

  SELECT coalesce(jsonb_agg(jsonb_build_object('kind', t.kind, 'units', t.units, 'grants', t.grants) ORDER BY t.kind), '[]')
  INTO v_by_kind
  FROM (
    SELECT kind, sum(units) AS units, count(*) AS grants
    FROM comp.equity_grants WHERE tenant_id = p_tenant AND status = 'active' GROUP BY kind
  ) t;

  RETURN jsonb_build_object(
    'currency', accounting.base_currency(p_tenant),
    'as_of', v_as_of,
    'share_price', v_price,
    'share_price_date', (SELECT share_price_date FROM comp.settings WHERE tenant_id = p_tenant),
    'outstanding_units', v_outstanding,
    'vested_units', v_vested,
    'unvested_units', v_outstanding - v_vested,
    'by_kind', v_by_kind,
    'vested_value', CASE WHEN v_price IS NULL THEN NULL ELSE round(v_vested_value, 2) END,
    'unvested_value', CASE WHEN v_price IS NULL THEN NULL ELSE round(v_unvested_value, 2) END,
    'shares_outstanding', p_shares_outstanding,
    'overhang_pct', CASE WHEN p_shares_outstanding IS NULL OR v_outstanding = 0 THEN NULL
      ELSE round(v_outstanding / (p_shares_outstanding + v_outstanding) * 100, 2) END
  );
END;
$function$;

REVOKE ALL ON FUNCTION comp.equity_overview(UUID, NUMERIC) FROM public, anon;
GRANT EXECUTE ON FUNCTION comp.equity_overview(UUID, NUMERIC) TO authenticated;

NOTIFY pgrst, 'reload schema';
