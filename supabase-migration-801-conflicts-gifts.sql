-- Governance: conflicts of interest and gifts register, at /saas/governance/conflicts.
-- * Declarations: a person declares a financial interest, a family or personal relationship, an outside job or
--   directorship, or something else, against a customer, a supplier or a named party. A manager decides: no action,
--   managed with steps (the steps are written down), or not allowed, and sets a review date.
-- * Each year everyone confirms they have nothing (else) to declare. The page shows how many have confirmed.
-- * Gifts and hospitality, given or received, with value and currency. Above the company threshold (in the base
--   currency, default 100), or whenever a public official is involved, a manager approves or declines it.
-- Staff record and see their own. Owners, admins and anyone the Access Brain gives governance.manage see all and decide.
-- Nobody decides on their own record unless they are the only manager.

-- ============================================================ tables
CREATE TABLE grc.coi_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  gift_threshold NUMERIC(14, 2) NOT NULL DEFAULT 100 CHECK (gift_threshold >= 0),
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- owner_id is the person the record is about when they have a login (the Access Brain own-row rule reads it)
CREATE TABLE grc.coi_declarations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  employee_id UUID REFERENCES hr.employees(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('financial', 'relationship', 'outside_role', 'other')),
  counterparty_type TEXT NOT NULL DEFAULT 'other' CHECK (counterparty_type IN ('customer', 'supplier', 'other')),
  customer_id UUID REFERENCES accounting.customers(id) ON DELETE SET NULL,
  vendor_id UUID REFERENCES accounting.vendors(id) ON DELETE SET NULL,
  counterparty_name TEXT NOT NULL CHECK (length(btrim(counterparty_name)) BETWEEN 1 AND 200),
  description TEXT NOT NULL CHECK (length(btrim(description)) BETWEEN 1 AND 4000),
  declared_on DATE NOT NULL DEFAULT current_date,
  decision TEXT NOT NULL DEFAULT 'pending' CHECK (decision IN ('pending', 'no_action', 'managed', 'not_allowed')),
  mitigation TEXT NOT NULL DEFAULT '' CHECK (length(mitigation) <= 4000),
  decided_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  decided_at TIMESTAMPTZ,
  review_on DATE,
  recorded_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (owner_id IS NOT NULL OR employee_id IS NOT NULL)
);
CREATE INDEX idx_grc_coi_decl_tenant ON grc.coi_declarations (tenant_id, declared_on DESC);
CREATE INDEX idx_grc_coi_decl_owner ON grc.coi_declarations (owner_id);
CREATE INDEX idx_grc_coi_decl_employee ON grc.coi_declarations (employee_id);
CREATE INDEX idx_grc_coi_decl_customer ON grc.coi_declarations (customer_id);
CREATE INDEX idx_grc_coi_decl_vendor ON grc.coi_declarations (vendor_id);

-- The yearly "nothing to declare" confirmation, one per person per year
CREATE TABLE grc.coi_confirmations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  year INT NOT NULL CHECK (year BETWEEN 2000 AND 2100),
  owner_id UUID REFERENCES auth.users(id) ON DELETE CASCADE,
  employee_id UUID REFERENCES hr.employees(id) ON DELETE CASCADE,
  method TEXT NOT NULL DEFAULT 'self' CHECK (method IN ('self', 'recorded')),
  recorded_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  confirmed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (owner_id IS NOT NULL OR employee_id IS NOT NULL)
);
CREATE UNIQUE INDEX idx_grc_coi_conf_user ON grc.coi_confirmations (tenant_id, year, owner_id) WHERE owner_id IS NOT NULL;
CREATE UNIQUE INDEX idx_grc_coi_conf_employee ON grc.coi_confirmations (tenant_id, year, employee_id) WHERE employee_id IS NOT NULL;
CREATE INDEX idx_grc_coi_conf_employee_fk ON grc.coi_confirmations (employee_id);

CREATE TABLE grc.gift_register (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  direction TEXT NOT NULL CHECK (direction IN ('given', 'received')),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  employee_id UUID REFERENCES hr.employees(id) ON DELETE CASCADE,
  counterparty_type TEXT NOT NULL DEFAULT 'other' CHECK (counterparty_type IN ('customer', 'supplier', 'other')),
  customer_id UUID REFERENCES accounting.customers(id) ON DELETE SET NULL,
  vendor_id UUID REFERENCES accounting.vendors(id) ON DELETE SET NULL,
  counterparty_name TEXT NOT NULL CHECK (length(btrim(counterparty_name)) BETWEEN 1 AND 200),
  description TEXT NOT NULL CHECK (length(btrim(description)) BETWEEN 1 AND 2000),
  value NUMERIC(14, 2) NOT NULL CHECK (value >= 0),
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  base_value NUMERIC(14, 2),
  occurred_on DATE NOT NULL DEFAULT current_date,
  public_official BOOLEAN NOT NULL DEFAULT false,
  needs_approval BOOLEAN NOT NULL DEFAULT false,
  status TEXT NOT NULL DEFAULT 'not_needed' CHECK (status IN ('not_needed', 'pending', 'approved', 'declined')),
  decision_note TEXT NOT NULL DEFAULT '' CHECK (length(decision_note) <= 2000),
  decided_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  decided_at TIMESTAMPTZ,
  recorded_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (owner_id IS NOT NULL OR employee_id IS NOT NULL)
);
CREATE INDEX idx_grc_gifts_tenant ON grc.gift_register (tenant_id, occurred_on DESC);
CREATE INDEX idx_grc_gifts_owner ON grc.gift_register (owner_id);
CREATE INDEX idx_grc_gifts_employee ON grc.gift_register (employee_id);
CREATE INDEX idx_grc_gifts_customer ON grc.gift_register (customer_id);
CREATE INDEX idx_grc_gifts_vendor ON grc.gift_register (vendor_id);

-- ============================================================ helpers
-- Owners and admins, or anyone the Access Brain gives governance.manage
CREATE FUNCTION grc.coi_manager(p_tenant UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid())
    AND access.gate(p_tenant, 'governance.manage') <> 'deny'
    AND (grc.is_manager(p_tenant) OR access.gate(p_tenant, 'governance.manage') = 'allow');
$$;

-- Is this record about me (by login, or by my HR record)
CREATE FUNCTION grc.coi_is_me(p_tenant UUID, p_owner UUID, p_employee UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT (p_owner IS NOT NULL AND p_owner = auth.uid())
    OR (p_employee IS NOT NULL AND EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = p_employee AND e.tenant_id = p_tenant AND e.user_id = auth.uid()));
$$;

-- Row rule: members see their own rows, managers see every row
CREATE FUNCTION grc.coi_visible(p_tenant UUID, p_owner UUID, p_employee UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid())
    AND (grc.coi_is_me(p_tenant, p_owner, p_employee) OR grc.coi_manager(p_tenant));
$$;

-- Works out who a record is about. Staff can only record for themselves; managers can pick anyone on the staff list.
CREATE FUNCTION grc.coi_person(p_tenant UUID, p_employee UUID, p_user UUID, OUT employee_id UUID, OUT owner_id UUID)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF (p_employee IS NULL AND p_user IS NULL) OR NOT grc.coi_manager(p_tenant) THEN
    IF (p_employee IS NOT NULL OR p_user IS NOT NULL) AND NOT grc.coi_is_me(p_tenant, p_user, p_employee) THEN
      RAISE EXCEPTION 'You can record your own declarations and gifts. A manager can record them for others.';
    END IF;
    owner_id := auth.uid();
    SELECT e.id INTO employee_id FROM hr.employees e
    WHERE e.tenant_id = p_tenant AND e.user_id = auth.uid() AND (e.end_date IS NULL OR e.end_date >= current_date)
    ORDER BY e.created_at LIMIT 1;
    RETURN;
  END IF;
  IF p_employee IS NOT NULL THEN
    SELECT e.id, e.user_id INTO employee_id, owner_id FROM hr.employees e WHERE e.id = p_employee AND e.tenant_id = p_tenant;
    IF employee_id IS NULL THEN RAISE EXCEPTION 'Choose someone on your staff list'; END IF;
    IF owner_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = owner_id) THEN
      owner_id := NULL;
    END IF;
  ELSE
    IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = p_user) THEN
      RAISE EXCEPTION 'Choose someone on your staff list';
    END IF;
    owner_id := p_user;
    SELECT e.id INTO employee_id FROM hr.employees e
    WHERE e.tenant_id = p_tenant AND e.user_id = p_user AND (e.end_date IS NULL OR e.end_date >= current_date)
    ORDER BY e.created_at LIMIT 1;
  END IF;
END;
$$;

-- Display name for a record's person
CREATE FUNCTION grc.coi_name(p_owner UUID, p_employee UUID)
RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce((SELECT btrim(e.first_name || ' ' || coalesce(e.last_name, '')) FROM hr.employees e WHERE e.id = p_employee),
    grc.person_name(p_owner), 'Unknown');
$$;

-- Checks the counterparty and returns the name to keep on the record
CREATE FUNCTION grc.coi_counterparty(p_tenant UUID, p_data JSONB, OUT kind TEXT, OUT customer_id UUID, OUT vendor_id UUID, OUT name TEXT)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID := grc.uuid_or_null(p_data->>'counterparty_id');
BEGIN
  kind := coalesce(nullif(p_data->>'counterparty_type', ''), 'other');
  IF kind NOT IN ('customer', 'supplier', 'other') THEN RAISE EXCEPTION 'Choose a customer, a supplier or someone else'; END IF;
  IF kind = 'customer' THEN
    SELECT c.id, c.name INTO customer_id, name FROM accounting.customers c WHERE c.id = v_id AND c.tenant_id = p_tenant;
    IF customer_id IS NULL THEN RAISE EXCEPTION 'Choose the customer'; END IF;
  ELSIF kind = 'supplier' THEN
    SELECT v.id, v.name INTO vendor_id, name FROM accounting.vendors v WHERE v.id = v_id AND v.tenant_id = p_tenant;
    IF vendor_id IS NULL THEN RAISE EXCEPTION 'Choose the supplier'; END IF;
  ELSE
    name := btrim(coalesce(p_data->>'counterparty_name', ''));
    IF length(name) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Say who the other party is'; END IF;
  END IF;
  name := left(btrim(name), 200);
END;
$$;

-- Someone else decides on your own record, unless you are the only manager
CREATE FUNCTION grc.coi_not_self(p_tenant UUID, p_owner UUID, p_employee UUID)
RETURNS VOID
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF grc.coi_is_me(p_tenant, p_owner, p_employee)
     AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id <> auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Another manager needs to decide on your own record';
  END IF;
END;
$$;

CREATE FUNCTION grc.coi_threshold(p_tenant UUID)
RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce((SELECT gift_threshold FROM grc.coi_settings WHERE tenant_id = p_tenant), 100);
$$;

-- ============================================================ row level security
DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['coi_declarations', 'coi_confirmations', 'gift_register'] LOOP
    EXECUTE format('ALTER TABLE grc.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('CREATE POLICY own_or_manager ON grc.%I FOR SELECT TO authenticated USING (grc.coi_visible(tenant_id, owner_id, employee_id))', t);
    EXECUTE format('GRANT SELECT ON grc.%I TO authenticated', t);
    EXECUTE format('CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON grc.%I FOR EACH ROW EXECUTE FUNCTION accounting.audit_row()', t);
  END LOOP;
END;
$$;
ALTER TABLE grc.coi_settings ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON grc.coi_settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON grc.coi_settings TO authenticated;
CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON grc.coi_settings FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- ============================================================ the page
CREATE FUNCTION grc.conflicts_register(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_all BOOLEAN;
  v_year INT := extract(year FROM current_date)::int;
  v_me_emp UUID;
  result JSON;
BEGIN
  PERFORM grc.must_read(p_tenant);
  v_all := grc.coi_manager(p_tenant);
  SELECT e.id INTO v_me_emp FROM hr.employees e
  WHERE e.tenant_id = p_tenant AND e.user_id = auth.uid() AND (e.end_date IS NULL OR e.end_date >= current_date) ORDER BY e.created_at LIMIT 1;

  WITH staff AS (
    SELECT s.employee_id, s.user_id, s.name, s.email FROM grc.staff(p_tenant) s
    WHERE v_all OR (s.user_id = auth.uid()) OR (s.employee_id IS NOT NULL AND s.employee_id = v_me_emp)
  ), conf AS (
    SELECT s.*, c.confirmed_at, c.method,
      EXISTS (SELECT 1 FROM grc.coi_declarations d WHERE d.tenant_id = p_tenant AND extract(year FROM d.declared_on) = v_year
        AND ((s.employee_id IS NOT NULL AND d.employee_id = s.employee_id) OR (s.user_id IS NOT NULL AND d.owner_id = s.user_id))) AS declared
    FROM staff s
    LEFT JOIN LATERAL (SELECT x.confirmed_at, x.method FROM grc.coi_confirmations x
      WHERE x.tenant_id = p_tenant AND x.year = v_year
        AND ((s.employee_id IS NOT NULL AND x.employee_id = s.employee_id) OR (s.user_id IS NOT NULL AND x.owner_id = s.user_id))
      ORDER BY x.confirmed_at LIMIT 1) c ON true
  )
  SELECT json_build_object(
    'can_manage', v_all,
    'year', v_year,
    'threshold', grc.coi_threshold(p_tenant),
    'base_currency', accounting.base_currency(p_tenant),
    'declarations', (SELECT coalesce(json_agg(json_build_object('id', d.id, 'owner_id', d.owner_id, 'employee_id', d.employee_id,
        'person', grc.coi_name(d.owner_id, d.employee_id), 'mine', grc.coi_is_me(p_tenant, d.owner_id, d.employee_id),
        'kind', d.kind, 'counterparty_type', d.counterparty_type, 'counterparty_id', coalesce(d.customer_id, d.vendor_id),
        'counterparty_name', d.counterparty_name, 'description', d.description, 'declared_on', d.declared_on,
        'decision', d.decision, 'mitigation', d.mitigation, 'decided_by', grc.person_name(d.decided_by), 'decided_at', d.decided_at,
        'review_on', d.review_on, 'recorded_by', grc.person_name(d.recorded_by), 'updated_at', d.updated_at)
        ORDER BY d.decision <> 'pending', d.declared_on DESC, d.created_at DESC), '[]'::json)
      FROM grc.coi_declarations d WHERE d.tenant_id = p_tenant AND (v_all OR grc.coi_is_me(p_tenant, d.owner_id, d.employee_id))),
    'gifts', (SELECT coalesce(json_agg(json_build_object('id', x.id, 'direction', x.direction, 'owner_id', x.owner_id, 'employee_id', x.employee_id,
        'person', grc.coi_name(x.owner_id, x.employee_id), 'mine', grc.coi_is_me(p_tenant, x.owner_id, x.employee_id),
        'counterparty_type', x.counterparty_type, 'counterparty_id', coalesce(x.customer_id, x.vendor_id), 'counterparty_name', x.counterparty_name,
        'description', x.description, 'value', x.value, 'currency', x.currency, 'base_value', x.base_value, 'occurred_on', x.occurred_on,
        'public_official', x.public_official, 'needs_approval', x.needs_approval, 'status', x.status, 'decision_note', x.decision_note,
        'decided_by', grc.person_name(x.decided_by), 'decided_at', x.decided_at, 'recorded_by', grc.person_name(x.recorded_by), 'updated_at', x.updated_at)
        ORDER BY x.status <> 'pending', x.occurred_on DESC, x.created_at DESC), '[]'::json)
      FROM grc.gift_register x WHERE x.tenant_id = p_tenant AND (v_all OR grc.coi_is_me(p_tenant, x.owner_id, x.employee_id))),
    'staff', (SELECT coalesce(json_agg(json_build_object('employee_id', c.employee_id, 'user_id', c.user_id, 'name', c.name, 'email', c.email,
        'is_me', c.user_id = auth.uid() OR (c.employee_id IS NOT NULL AND c.employee_id = v_me_emp),
        'confirmed_at', c.confirmed_at, 'method', c.method, 'declared', c.declared) ORDER BY c.name), '[]'::json) FROM conf c),
    'people', grc.people(p_tenant)
  ) INTO result;
  RETURN result;
END;
$$;

-- ============================================================ declarations
CREATE FUNCTION grc.save_coi_declaration(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'other');
  v_desc TEXT := btrim(coalesce(p_data->>'description', ''));
  v_on DATE := coalesce(grc.date_or_null(p_data->>'declared_on'), current_date);
  v_mgr BOOLEAN;
  v_who RECORD;
  v_cp RECORD;
  v_row grc.coi_declarations;
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v_mgr := grc.coi_manager(p_tenant);
  IF v_kind NOT IN ('financial', 'relationship', 'outside_role', 'other') THEN RAISE EXCEPTION 'Choose what kind of interest it is'; END IF;
  IF length(v_desc) NOT BETWEEN 1 AND 4000 THEN RAISE EXCEPTION 'Describe the interest in a few words'; END IF;
  IF v_on > current_date THEN RAISE EXCEPTION 'The declared date can’t be in the future'; END IF;
  SELECT * INTO v_cp FROM grc.coi_counterparty(p_tenant, p_data);

  IF p_id IS NULL THEN
    SELECT * INTO v_who FROM grc.coi_person(p_tenant, grc.uuid_or_null(p_data->>'employee_id'), grc.uuid_or_null(p_data->>'user_id'));
    INSERT INTO grc.coi_declarations (tenant_id, owner_id, employee_id, kind, counterparty_type, customer_id, vendor_id, counterparty_name,
      description, declared_on, recorded_by)
    VALUES (p_tenant, v_who.owner_id, v_who.employee_id, v_kind, v_cp.kind, v_cp.customer_id, v_cp.vendor_id, v_cp.name,
      v_desc, v_on, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    SELECT * INTO v_row FROM grc.coi_declarations WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF v_row.id IS NULL OR NOT (v_mgr OR grc.coi_is_me(p_tenant, v_row.owner_id, v_row.employee_id)) THEN RAISE EXCEPTION 'Not found'; END IF;
    IF NOT v_mgr AND v_row.decision <> 'pending' THEN
      RAISE EXCEPTION 'A manager has decided on this. Make a new declaration if something has changed.';
    END IF;
    UPDATE grc.coi_declarations SET kind = v_kind, counterparty_type = v_cp.kind, customer_id = v_cp.customer_id, vendor_id = v_cp.vendor_id,
      counterparty_name = v_cp.name, description = v_desc, declared_on = v_on, updated_at = now()
    WHERE id = p_id RETURNING id INTO v_id;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION grc.review_coi_declaration(p_tenant UUID, p_id UUID, p_decision TEXT, p_mitigation TEXT, p_review_on TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_row grc.coi_declarations;
  v_note TEXT := btrim(coalesce(p_mitigation, ''));
  v_review DATE := grc.date_or_null(p_review_on);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO v_row FROM grc.coi_declarations WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF v_row.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_decision NOT IN ('pending', 'no_action', 'managed', 'not_allowed') THEN RAISE EXCEPTION 'Choose a decision'; END IF;
  IF p_decision <> 'pending' THEN PERFORM grc.coi_not_self(p_tenant, v_row.owner_id, v_row.employee_id); END IF;
  IF p_decision = 'managed' AND v_note = '' THEN RAISE EXCEPTION 'Write down the steps that manage the conflict'; END IF;
  IF length(v_note) > 4000 THEN RAISE EXCEPTION 'Keep the steps under 4,000 characters'; END IF;
  IF p_decision = 'managed' AND v_review IS NULL THEN v_review := (current_date + interval '1 year')::date; END IF;
  UPDATE grc.coi_declarations SET decision = p_decision, mitigation = v_note, review_on = v_review,
    decided_by = CASE WHEN p_decision = 'pending' THEN NULL ELSE auth.uid() END,
    decided_at = CASE WHEN p_decision = 'pending' THEN NULL ELSE now() END, updated_at = now()
  WHERE id = p_id;
END;
$$;

-- Nothing (else) to declare this year. Staff confirm for themselves; a manager can record it for someone.
CREATE FUNCTION grc.confirm_coi_year(p_tenant UUID, p_employee UUID, p_user UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_year INT := extract(year FROM current_date)::int;
  v_who RECORD;
  v_self BOOLEAN;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO v_who FROM grc.coi_person(p_tenant, p_employee, p_user);
  v_self := grc.coi_is_me(p_tenant, v_who.owner_id, v_who.employee_id);
  IF EXISTS (SELECT 1 FROM grc.coi_confirmations c WHERE c.tenant_id = p_tenant AND c.year = v_year
      AND ((v_who.employee_id IS NOT NULL AND c.employee_id = v_who.employee_id) OR (v_who.owner_id IS NOT NULL AND c.owner_id = v_who.owner_id))) THEN
    RAISE EXCEPTION 'Already confirmed for %', v_year;
  END IF;
  INSERT INTO grc.coi_confirmations (tenant_id, year, owner_id, employee_id, method, recorded_by)
  VALUES (p_tenant, v_year, v_who.owner_id, v_who.employee_id, CASE WHEN v_self THEN 'self' ELSE 'recorded' END, auth.uid());
END;
$$;

-- ============================================================ gifts and hospitality
CREATE FUNCTION grc.save_gift(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_dir TEXT := coalesce(nullif(p_data->>'direction', ''), 'received');
  v_desc TEXT := btrim(coalesce(p_data->>'description', ''));
  v_on DATE := coalesce(grc.date_or_null(p_data->>'occurred_on'), current_date);
  v_home TEXT := accounting.base_currency(p_tenant);
  v_cur TEXT := upper(btrim(coalesce(nullif(p_data->>'currency', ''), accounting.base_currency(p_tenant))));
  v_official BOOLEAN := coalesce((p_data->>'public_official')::boolean, false);
  v_value NUMERIC;
  v_base NUMERIC;
  v_rate NUMERIC;
  v_needs BOOLEAN;
  v_mgr BOOLEAN;
  v_who RECORD;
  v_cp RECORD;
  v_row grc.gift_register;
  v_id UUID;
  v_status TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v_mgr := grc.coi_manager(p_tenant);
  IF v_dir NOT IN ('given', 'received') THEN RAISE EXCEPTION 'Say whether it was given or received'; END IF;
  IF length(v_desc) NOT BETWEEN 1 AND 2000 THEN RAISE EXCEPTION 'Describe the gift or hospitality'; END IF;
  IF v_on > current_date THEN RAISE EXCEPTION 'The date can’t be in the future'; END IF;
  IF v_cur !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Enter a three-letter currency code'; END IF;
  BEGIN
    v_value := round((p_data->>'value')::numeric, 2);
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'Enter the value as a number';
  END;
  IF v_value IS NULL OR v_value < 0 OR v_value > 999999999999 THEN RAISE EXCEPTION 'Enter the value as a number'; END IF;
  SELECT * INTO v_cp FROM grc.coi_counterparty(p_tenant, p_data);

  -- Value in the base currency, from the latest rate on or before the date
  IF v_cur = v_home THEN
    v_base := v_value;
  ELSE
    SELECT r.rate INTO v_rate FROM accounting.exchange_rates r
    WHERE r.tenant_id = p_tenant AND r.currency = v_cur AND r.rate_date <= v_on ORDER BY r.rate_date DESC LIMIT 1;
    v_base := CASE WHEN v_rate IS NULL THEN NULL ELSE round(v_value * v_rate, 2) END;
  END IF;
  -- Above the threshold, a public official, or a currency we can't convert: a manager approves it
  v_needs := v_official OR v_base IS NULL OR v_base > grc.coi_threshold(p_tenant);
  v_status := CASE WHEN v_needs THEN 'pending' ELSE 'not_needed' END;

  IF p_id IS NULL THEN
    SELECT * INTO v_who FROM grc.coi_person(p_tenant, grc.uuid_or_null(p_data->>'employee_id'), grc.uuid_or_null(p_data->>'user_id'));
    INSERT INTO grc.gift_register (tenant_id, direction, owner_id, employee_id, counterparty_type, customer_id, vendor_id, counterparty_name,
      description, value, currency, base_value, occurred_on, public_official, needs_approval, status, recorded_by)
    VALUES (p_tenant, v_dir, v_who.owner_id, v_who.employee_id, v_cp.kind, v_cp.customer_id, v_cp.vendor_id, v_cp.name,
      v_desc, v_value, v_cur, v_base, v_on, v_official, v_needs, v_status, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    SELECT * INTO v_row FROM grc.gift_register WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF v_row.id IS NULL OR NOT (v_mgr OR grc.coi_is_me(p_tenant, v_row.owner_id, v_row.employee_id)) THEN RAISE EXCEPTION 'Not found'; END IF;
    IF NOT v_mgr AND v_row.status IN ('approved', 'declined') THEN
      RAISE EXCEPTION 'A manager has decided on this, so it can’t be changed. Ask a manager if something is wrong.';
    END IF;
    -- A decision stands only while the facts it was made on stay the same
    IF v_row.status IN ('approved', 'declined') AND v_needs AND v_row.value = v_value AND v_row.currency = v_cur
       AND v_row.public_official = v_official AND v_row.direction = v_dir THEN
      v_status := v_row.status;
    END IF;
    UPDATE grc.gift_register SET direction = v_dir, counterparty_type = v_cp.kind, customer_id = v_cp.customer_id, vendor_id = v_cp.vendor_id,
      counterparty_name = v_cp.name, description = v_desc, value = v_value, currency = v_cur, base_value = v_base, occurred_on = v_on,
      public_official = v_official, needs_approval = v_needs, status = v_status,
      decided_by = CASE WHEN v_status IN ('approved', 'declined') THEN decided_by END,
      decided_at = CASE WHEN v_status IN ('approved', 'declined') THEN decided_at END,
      decision_note = CASE WHEN v_status IN ('approved', 'declined') THEN decision_note ELSE '' END,
      updated_at = now()
    WHERE id = p_id RETURNING id INTO v_id;
  END IF;
  RETURN json_build_object('id', v_id, 'status', v_status, 'base_value', v_base, 'needs_approval', v_needs);
END;
$$;

CREATE FUNCTION grc.decide_gift(p_tenant UUID, p_id UUID, p_decision TEXT, p_note TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_row grc.gift_register;
  v_note TEXT := btrim(coalesce(p_note, ''));
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO v_row FROM grc.gift_register WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF v_row.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT v_row.needs_approval THEN RAISE EXCEPTION 'This one is under the threshold, so it doesn’t need approval'; END IF;
  IF p_decision NOT IN ('approved', 'declined', 'pending') THEN RAISE EXCEPTION 'Approve or decline it'; END IF;
  IF p_decision <> 'pending' THEN PERFORM grc.coi_not_self(p_tenant, v_row.owner_id, v_row.employee_id); END IF;
  IF p_decision = 'declined' AND v_note = '' THEN RAISE EXCEPTION 'Say why it is declined and what happens next, for example return it'; END IF;
  IF length(v_note) > 2000 THEN RAISE EXCEPTION 'Keep the note under 2,000 characters'; END IF;
  UPDATE grc.gift_register SET status = p_decision, decision_note = v_note,
    decided_by = CASE WHEN p_decision = 'pending' THEN NULL ELSE auth.uid() END,
    decided_at = CASE WHEN p_decision = 'pending' THEN NULL ELSE now() END, updated_at = now()
  WHERE id = p_id;
END;
$$;

CREATE FUNCTION grc.save_coi_settings(p_tenant UUID, p_threshold NUMERIC)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_t NUMERIC := round(p_threshold, 2);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_t IS NULL OR v_t < 0 OR v_t > 999999999999 THEN RAISE EXCEPTION 'Enter the threshold as a number, 0 or more'; END IF;
  INSERT INTO grc.coi_settings (tenant_id, gift_threshold, updated_by, updated_at) VALUES (p_tenant, v_t, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET gift_threshold = EXCLUDED.gift_threshold, updated_by = EXCLUDED.updated_by, updated_at = now();
  -- Records still waiting move with the new threshold; decided ones keep their decision
  UPDATE grc.gift_register g SET needs_approval = n.needs, status = CASE WHEN n.needs THEN 'pending' ELSE 'not_needed' END, updated_at = now()
  FROM (SELECT x.id, (x.public_official OR x.base_value IS NULL OR x.base_value > v_t) AS needs FROM grc.gift_register x
        WHERE x.tenant_id = p_tenant AND x.status IN ('pending', 'not_needed')) n
  WHERE g.id = n.id AND g.needs_approval IS DISTINCT FROM n.needs;
END;
$$;

-- ============================================================ delete
-- Staff delete their own records while nothing is decided; managers delete any
CREATE FUNCTION grc.delete_coi_record(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_mgr BOOLEAN;
  v_owner UUID;
  v_emp UUID;
  v_open BOOLEAN;
  n INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v_mgr := grc.coi_manager(p_tenant);
  IF p_kind = 'declaration' THEN
    SELECT owner_id, employee_id, decision = 'pending' INTO v_owner, v_emp, v_open FROM grc.coi_declarations WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'gift' THEN
    SELECT owner_id, employee_id, status IN ('pending', 'not_needed') INTO v_owner, v_emp, v_open FROM grc.gift_register WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'confirmation' THEN
    SELECT owner_id, employee_id, true INTO v_owner, v_emp, v_open FROM grc.coi_confirmations WHERE id = p_id AND tenant_id = p_tenant;
  ELSE
    RAISE EXCEPTION 'Not found';
  END IF;
  IF v_open IS NULL OR NOT (v_mgr OR grc.coi_is_me(p_tenant, v_owner, v_emp)) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT v_mgr AND NOT v_open THEN RAISE EXCEPTION 'A manager has decided on this, so only a manager can delete it'; END IF;
  IF p_kind = 'declaration' THEN DELETE FROM grc.coi_declarations WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'gift' THEN DELETE FROM grc.gift_register WHERE id = p_id AND tenant_id = p_tenant;
  ELSE DELETE FROM grc.coi_confirmations WHERE id = p_id AND tenant_id = p_tenant;
  END IF;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

-- Undo this year's confirmation by its person (for "I confirmed by mistake")
CREATE FUNCTION grc.undo_coi_confirmation(p_tenant UUID, p_employee UUID, p_user UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_who RECORD;
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO v_who FROM grc.coi_person(p_tenant, p_employee, p_user);
  SELECT c.id INTO v_id FROM grc.coi_confirmations c WHERE c.tenant_id = p_tenant AND c.year = extract(year FROM current_date)::int
    AND ((v_who.employee_id IS NOT NULL AND c.employee_id = v_who.employee_id) OR (v_who.owner_id IS NOT NULL AND c.owner_id = v_who.owner_id))
  LIMIT 1;
  IF v_id IS NULL THEN RAISE EXCEPTION 'Not confirmed yet this year'; END IF;
  PERFORM grc.delete_coi_record(p_tenant, 'confirmation', v_id);
END;
$$;

-- ============================================================ grants
REVOKE ALL ON FUNCTION grc.coi_manager(UUID), grc.coi_is_me(UUID, UUID, UUID), grc.coi_visible(UUID, UUID, UUID),
  grc.coi_person(UUID, UUID, UUID), grc.coi_name(UUID, UUID), grc.coi_counterparty(UUID, JSONB), grc.coi_not_self(UUID, UUID, UUID),
  grc.coi_threshold(UUID), grc.conflicts_register(UUID), grc.save_coi_declaration(UUID, UUID, JSONB),
  grc.review_coi_declaration(UUID, UUID, TEXT, TEXT, TEXT), grc.confirm_coi_year(UUID, UUID, UUID), grc.save_gift(UUID, UUID, JSONB),
  grc.decide_gift(UUID, UUID, TEXT, TEXT), grc.save_coi_settings(UUID, NUMERIC), grc.delete_coi_record(UUID, TEXT, UUID),
  grc.undo_coi_confirmation(UUID, UUID, UUID) FROM PUBLIC, anon;
-- coi_visible and the two it calls are used by the row rule, so signed-in users need them
GRANT EXECUTE ON FUNCTION grc.coi_visible(UUID, UUID, UUID), grc.coi_is_me(UUID, UUID, UUID), grc.coi_manager(UUID),
  grc.conflicts_register(UUID), grc.save_coi_declaration(UUID, UUID, JSONB), grc.review_coi_declaration(UUID, UUID, TEXT, TEXT, TEXT),
  grc.confirm_coi_year(UUID, UUID, UUID), grc.save_gift(UUID, UUID, JSONB), grc.decide_gift(UUID, UUID, TEXT, TEXT),
  grc.save_coi_settings(UUID, NUMERIC), grc.delete_coi_record(UUID, TEXT, UUID), grc.undo_coi_confirmation(UUID, UUID, UUID) TO authenticated;

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
