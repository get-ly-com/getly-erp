-- 327: Public sector (pack public_sector): multi-year capital budgets, carry-forward of unspent money, and budget
-- transfers between lines with approval chains. Run after 193b.
-- 1. Capital projects: a total budget phased over several fiscal years on one fund and account. Adopting a year puts
--    that year's phase into the appropriations (new line, or an amendment to the existing one) and marks the line to
--    carry forward.
-- 2. Carry-forward: at year end, every line marked "carry forward" moves its unspent, uncommitted money into the same
--    fund and account next year (amendment down on the old line, up on the new one). Each year carries forward once.
-- 3. Transfers (virements): moving budget from one line to another in the same year. The approval chain is a list of
--    steps you set, each with a minimum amount and who approves (owners, owners and admins, or a named person). A transfer
--    goes through every step its amount reaches, in order; no one approves their own request or two steps of the same
--    transfer. When the last step approves, the money moves. With no steps set, one owner or admin approves.

ALTER TABLE accounting.ps_appropriations ADD COLUMN IF NOT EXISTS carry_forward boolean NOT NULL DEFAULT false;
ALTER TABLE accounting.ps_appropriations ADD COLUMN IF NOT EXISTS project_id uuid;

CREATE TABLE accounting.ps_capital_projects (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 160),
  fund_id uuid NOT NULL REFERENCES accounting.funds(id),
  account_id uuid NOT NULL REFERENCES accounting.accounts(id),
  start_fy int NOT NULL,
  end_fy int NOT NULL,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'closed')),
  notes text CHECK (length(notes) <= 1000),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name),
  CHECK (end_fy >= start_fy AND end_fy - start_fy <= 30)
);

CREATE TABLE accounting.ps_project_phases (
  project_id uuid NOT NULL REFERENCES accounting.ps_capital_projects(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  fiscal_year int NOT NULL,
  amount numeric NOT NULL CHECK (amount >= 0),
  adopted_at timestamptz,
  PRIMARY KEY (project_id, fiscal_year)
);

CREATE TABLE accounting.ps_carry_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  from_fy int NOT NULL,
  lines jsonb NOT NULL,
  total numeric NOT NULL,
  made_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, from_fy)
);

CREATE TABLE accounting.ps_transfer_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  step int NOT NULL CHECK (step BETWEEN 1 AND 10),
  label text NOT NULL CHECK (length(btrim(label)) BETWEEN 1 AND 80),
  min_amount numeric NOT NULL DEFAULT 0 CHECK (min_amount >= 0),
  approver text NOT NULL CHECK (approver IN ('owner', 'manager', 'user')),
  approver_user uuid,
  UNIQUE (tenant_id, step),
  CHECK (approver <> 'user' OR approver_user IS NOT NULL)
);

CREATE TABLE accounting.ps_transfers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number int NOT NULL,
  from_id uuid NOT NULL REFERENCES accounting.ps_appropriations(id),
  to_id uuid NOT NULL REFERENCES accounting.ps_appropriations(id),
  amount numeric NOT NULL CHECK (amount > 0),
  reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
  steps jsonb NOT NULL,           -- the chain this transfer must pass, frozen when it is requested
  current_step int NOT NULL DEFAULT 0,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'withdrawn')),
  requested_by uuid NOT NULL,
  decided_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number),
  CHECK (from_id <> to_id)
);

CREATE TABLE accounting.ps_transfer_approvals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  transfer_id uuid NOT NULL REFERENCES accounting.ps_transfers(id) ON DELETE CASCADE,
  step int NOT NULL,
  approver uuid NOT NULL,
  decision text NOT NULL CHECK (decision IN ('approved', 'rejected')),
  note text CHECK (length(note) <= 500),
  decided_at timestamptz NOT NULL DEFAULT now()
);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['ps_capital_projects', 'ps_project_phases', 'ps_carry_runs', 'ps_transfer_rules', 'ps_transfers', 'ps_transfer_approvals'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('CREATE POLICY members_read ON accounting.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()))', t);
  END LOOP;
END $$;

-- Capital projects -------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.ps_project_save(p_tenant uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; v_s int := nullif(p_data->>'start_fy', '')::int; v_e int := nullif(p_data->>'end_fy', '')::int; ph jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF btrim(coalesce(p_data->>'name', '')) = '' THEN RAISE EXCEPTION 'Name the project'; END IF;
  IF v_s IS NULL OR v_e IS NULL OR v_e < v_s OR v_e - v_s > 30 THEN RAISE EXCEPTION 'Choose the first and last fiscal year (up to 30 years)'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.funds WHERE id = nullif(p_data->>'fund_id', '')::uuid AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick a fund'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = nullif(p_data->>'account_id', '')::uuid AND tenant_id = p_tenant AND type IN ('expense', 'asset')) THEN RAISE EXCEPTION 'Pick a cost or asset account'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(coalesce(p_data->'phases', '[]')) x WHERE (x->>'fiscal_year')::int NOT BETWEEN v_s AND v_e OR coalesce((x->>'amount')::numeric, -1) < 0) THEN
    RAISE EXCEPTION 'Each phase needs a year inside the project and an amount of zero or more';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO accounting.ps_capital_projects (tenant_id, name, fund_id, account_id, start_fy, end_fy, notes)
      VALUES (p_tenant, btrim(left(p_data->>'name', 160)), (p_data->>'fund_id')::uuid, (p_data->>'account_id')::uuid, v_s, v_e, nullif(btrim(left(p_data->>'notes', 1000)), ''))
      RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.ps_capital_projects SET name = btrim(left(p_data->>'name', 160)), start_fy = v_s, end_fy = v_e, notes = nullif(btrim(left(p_data->>'notes', 1000)), ''),
      status = coalesce(nullif(p_data->>'status', ''), status) WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Project not found'; END IF;
  END IF;
  FOR ph IN SELECT * FROM jsonb_array_elements(coalesce(p_data->'phases', '[]')) LOOP
    INSERT INTO accounting.ps_project_phases (project_id, tenant_id, fiscal_year, amount) VALUES (v_id, p_tenant, (ph->>'fiscal_year')::int, round((ph->>'amount')::numeric, 2))
      ON CONFLICT (project_id, fiscal_year) DO UPDATE SET amount = CASE WHEN accounting.ps_project_phases.adopted_at IS NULL THEN EXCLUDED.amount ELSE accounting.ps_project_phases.amount END;
  END LOOP;
  DELETE FROM accounting.ps_project_phases WHERE project_id = v_id AND adopted_at IS NULL AND fiscal_year NOT BETWEEN v_s AND v_e;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_project_adopt_year(p_tenant uuid, p_project uuid, p_fy int)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE pr accounting.ps_capital_projects; ph accounting.ps_project_phases; v_app uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO pr FROM accounting.ps_capital_projects WHERE id = p_project AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Project not found'; END IF;
  SELECT * INTO ph FROM accounting.ps_project_phases WHERE project_id = p_project AND fiscal_year = p_fy FOR UPDATE;
  IF NOT FOUND OR ph.amount <= 0 THEN RAISE EXCEPTION 'This project has no money phased in %', p_fy; END IF;
  IF ph.adopted_at IS NOT NULL THEN RAISE EXCEPTION 'That year is already in the budget'; END IF;
  SELECT id INTO v_app FROM accounting.ps_appropriations WHERE tenant_id = p_tenant AND fiscal_year = p_fy AND fund_id = pr.fund_id AND account_id = pr.account_id;
  IF v_app IS NULL THEN
    v_app := accounting.ps_appropriation_save(p_tenant, jsonb_build_object('fiscal_year', p_fy, 'fund_id', pr.fund_id, 'account_id', pr.account_id, 'label', pr.name, 'original', ph.amount));
  ELSE
    PERFORM accounting.ps_appropriation_amend(p_tenant, v_app, ph.amount, 'Capital project ' || pr.name || ', ' || p_fy || ' phase');
  END IF;
  UPDATE accounting.ps_appropriations SET carry_forward = true, project_id = pr.id WHERE id = v_app;
  UPDATE accounting.ps_project_phases SET adopted_at = now() WHERE project_id = p_project AND fiscal_year = p_fy;
  RETURN v_app;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_set_carry_forward(p_tenant uuid, p_appropriation uuid, p_on boolean)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE accounting.ps_appropriations SET carry_forward = coalesce(p_on, false) WHERE id = p_appropriation AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Budget line not found'; END IF;
END;
$$;

-- Carry-forward: p_apply false shows what would move
CREATE OR REPLACE FUNCTION accounting.ps_carry_forward(p_tenant uuid, p_from_fy int, p_apply boolean)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r record; lines jsonb := '[]'; v_total numeric := 0; v_new uuid;
BEGIN
  IF p_apply THEN PERFORM accounting.require_manager(p_tenant); ELSE PERFORM accounting.fund_require_read(p_tenant); END IF;
  IF p_apply AND EXISTS (SELECT 1 FROM accounting.ps_carry_runs WHERE tenant_id = p_tenant AND from_fy = p_from_fy) THEN
    RAISE EXCEPTION 'Fiscal year % has already been carried forward', p_from_fy;
  END IF;
  IF p_apply AND current_date < (accounting.ps_fy_start(p_tenant, p_from_fy) + interval '1 year')::date - 31 THEN
    RAISE EXCEPTION 'Carry forward in the last month of the year or after it ends';
  END IF;
  FOR r IN
    SELECT a.*, f.name AS fund, ac.code || ' ' || ac.name AS account, accounting.ps_available(p_tenant, a.fiscal_year, a.fund_id, a.account_id) AS left_
    FROM accounting.ps_appropriations a JOIN accounting.funds f ON f.id = a.fund_id JOIN accounting.accounts ac ON ac.id = a.account_id
    WHERE a.tenant_id = p_tenant AND a.fiscal_year = p_from_fy AND a.carry_forward
    ORDER BY f.name, ac.code
  LOOP
    IF coalesce(r.left_, 0) <= 0 THEN CONTINUE; END IF;
    lines := lines || jsonb_build_object('appropriation_id', r.id, 'fund', r.fund, 'account', r.account, 'amount', r.left_);
    v_total := v_total + r.left_;
    IF p_apply THEN
      PERFORM accounting.ps_appropriation_amend(p_tenant, r.id, -r.left_, 'Carried forward to ' || (p_from_fy + 1));
      SELECT id INTO v_new FROM accounting.ps_appropriations WHERE tenant_id = p_tenant AND fiscal_year = p_from_fy + 1 AND fund_id = r.fund_id AND account_id = r.account_id;
      IF v_new IS NULL THEN
        v_new := accounting.ps_appropriation_save(p_tenant, jsonb_build_object('fiscal_year', p_from_fy + 1, 'fund_id', r.fund_id, 'account_id', r.account_id, 'label', r.label, 'original', 0));
      END IF;
      PERFORM accounting.ps_appropriation_amend(p_tenant, v_new, r.left_, 'Carried forward from ' || p_from_fy);
      UPDATE accounting.ps_appropriations SET carry_forward = true, project_id = coalesce(project_id, r.project_id) WHERE id = v_new;
    END IF;
  END LOOP;
  IF p_apply THEN
    INSERT INTO accounting.ps_carry_runs (tenant_id, from_fy, lines, total) VALUES (p_tenant, p_from_fy, lines, v_total);
  END IF;
  RETURN jsonb_build_object('from_fy', p_from_fy, 'lines', lines, 'total', v_total, 'applied', p_apply);
END;
$$;

-- Transfers --------------------------------------------------------------------------------------
-- p_rules: [{step, label, min_amount, approver: owner|manager|user, approver_user}]
CREATE OR REPLACE FUNCTION accounting.ps_transfer_rules_save(p_tenant uuid, p_rules jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(coalesce(p_rules, '[]')) r WHERE coalesce(r->>'approver', '') NOT IN ('owner', 'manager', 'user')
      OR btrim(coalesce(r->>'label', '')) = '' OR coalesce((r->>'min_amount')::numeric, -1) < 0
      OR (r->>'approver' = 'user' AND NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id::text = r->>'approver_user'))) THEN
    RAISE EXCEPTION 'Each step needs a name, a minimum amount and who approves it (a named approver must be a member of this company)';
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.ps_transfers WHERE tenant_id = p_tenant AND status = 'pending') THEN
    RAISE EXCEPTION 'Finish the transfers waiting for approval before changing the chain';
  END IF;
  DELETE FROM accounting.ps_transfer_rules WHERE tenant_id = p_tenant;
  INSERT INTO accounting.ps_transfer_rules (tenant_id, step, label, min_amount, approver, approver_user)
    SELECT p_tenant, row_number() OVER (ORDER BY coalesce((r->>'step')::int, 99), ord), btrim(left(r->>'label', 80)), (r->>'min_amount')::numeric, r->>'approver',
      CASE WHEN r->>'approver' = 'user' THEN (r->>'approver_user')::uuid END
    FROM jsonb_array_elements(coalesce(p_rules, '[]')) WITH ORDINALITY AS x(r, ord);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_transfer_request(p_tenant uuid, p_from uuid, p_to uuid, p_amount numeric, p_reason text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE a accounting.ps_appropriations; b accounting.ps_appropriations; v_left numeric; v_steps jsonb; v_num int; v_id uuid; v_amt numeric := round(p_amount, 2);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF coalesce(v_amt, 0) <= 0 THEN RAISE EXCEPTION 'Enter the amount to move'; END IF;
  IF btrim(coalesce(p_reason, '')) = '' THEN RAISE EXCEPTION 'Give a reason for the transfer'; END IF;
  SELECT * INTO a FROM accounting.ps_appropriations WHERE id = p_from AND tenant_id = p_tenant;
  SELECT * INTO b FROM accounting.ps_appropriations WHERE id = p_to AND tenant_id = p_tenant;
  IF a.id IS NULL OR b.id IS NULL THEN RAISE EXCEPTION 'Pick the budget line to move from and the one to move to'; END IF;
  IF a.id = b.id THEN RAISE EXCEPTION 'Pick two different budget lines'; END IF;
  IF a.fiscal_year <> b.fiscal_year THEN RAISE EXCEPTION 'Transfers stay inside one fiscal year (use carry-forward between years)'; END IF;
  v_left := accounting.ps_available(p_tenant, a.fiscal_year, a.fund_id, a.account_id)
    - coalesce((SELECT sum(amount) FROM accounting.ps_transfers WHERE from_id = a.id AND status = 'pending'), 0);
  IF v_amt > v_left THEN RAISE EXCEPTION 'Only % is free on that line (after spending, orders and transfers waiting)', to_char(greatest(v_left, 0), 'FM999G999G999G990D00'); END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object('step', step, 'label', label, 'approver', approver, 'approver_user', approver_user) ORDER BY step), '[]') INTO v_steps
    FROM accounting.ps_transfer_rules WHERE tenant_id = p_tenant AND min_amount <= v_amt;
  IF jsonb_array_length(v_steps) = 0 THEN v_steps := '[{"step":1,"label":"Approval","approver":"manager"}]'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 32701));
  SELECT coalesce(max(number), 0) + 1 INTO v_num FROM accounting.ps_transfers WHERE tenant_id = p_tenant;
  INSERT INTO accounting.ps_transfers (tenant_id, number, from_id, to_id, amount, reason, steps, current_step, requested_by)
    VALUES (p_tenant, v_num, a.id, b.id, v_amt, btrim(left(p_reason, 500)), v_steps, 1, auth.uid()) RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id, 'number', v_num, 'steps', jsonb_array_length(v_steps));
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_transfer_can_approve(p_tenant uuid, p_step jsonb)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT CASE p_step->>'approver'
    WHEN 'owner' THEN EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role = 'owner')
    WHEN 'manager' THEN EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin'))
    WHEN 'user' THEN (p_step->>'approver_user')::uuid = auth.uid()
    ELSE false END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_transfer_decide(p_tenant uuid, p_id uuid, p_approve boolean, p_note text)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE t accounting.ps_transfers; v_step jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO t FROM accounting.ps_transfers WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR t.status <> 'pending' THEN RAISE EXCEPTION 'This transfer is not waiting for approval'; END IF;
  IF t.requested_by = auth.uid() THEN
    IF NOT coalesce(p_approve, false) THEN
      UPDATE accounting.ps_transfers SET status = 'withdrawn', decided_at = now() WHERE id = t.id; RETURN 'withdrawn';
    END IF;
    RAISE EXCEPTION 'You can’t approve your own transfer';
  END IF;
  v_step := t.steps->(t.current_step - 1);
  IF NOT accounting.ps_transfer_can_approve(p_tenant, v_step) THEN RAISE EXCEPTION 'This step (%) needs a different approver', v_step->>'label'; END IF;
  IF EXISTS (SELECT 1 FROM accounting.ps_transfer_approvals WHERE transfer_id = t.id AND approver = auth.uid()) THEN
    RAISE EXCEPTION 'You already approved an earlier step of this transfer';
  END IF;
  IF NOT coalesce(p_approve, false) AND btrim(coalesce(p_note, '')) = '' THEN RAISE EXCEPTION 'Give a reason for turning it down'; END IF;
  INSERT INTO accounting.ps_transfer_approvals (tenant_id, transfer_id, step, approver, decision, note)
    VALUES (p_tenant, t.id, t.current_step, auth.uid(), CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END, nullif(btrim(left(p_note, 500)), ''));
  IF NOT p_approve THEN
    UPDATE accounting.ps_transfers SET status = 'rejected', decided_at = now() WHERE id = t.id; RETURN 'rejected';
  END IF;
  IF t.current_step < jsonb_array_length(t.steps) THEN
    UPDATE accounting.ps_transfers SET current_step = current_step + 1 WHERE id = t.id; RETURN 'next step';
  END IF;
  -- Last step: move the money. Amendments are made by the definer on behalf of the approval chain.
  UPDATE accounting.ps_appropriations SET amended = amended - t.amount WHERE id = t.from_id;
  IF EXISTS (SELECT 1 FROM accounting.ps_appropriations a WHERE a.id = t.from_id
             AND a.original + a.amended < accounting.ps_committed(p_tenant, a.fiscal_year, a.fund_id, a.account_id) + accounting.ps_spent(p_tenant, a.fiscal_year, a.fund_id, a.account_id)) THEN
    RAISE EXCEPTION 'The line it comes from no longer has that much free';
  END IF;
  UPDATE accounting.ps_appropriations SET amended = amended + t.amount WHERE id = t.to_id;
  INSERT INTO accounting.ps_amendments (tenant_id, appropriation_id, change, reason, made_by) VALUES
    (p_tenant, t.from_id, -t.amount, 'Transfer ' || t.number || ' out: ' || t.reason, auth.uid()),
    (p_tenant, t.to_id, t.amount, 'Transfer ' || t.number || ' in: ' || t.reason, auth.uid());
  UPDATE accounting.ps_transfers SET status = 'approved', decided_at = now() WHERE id = t.id;
  RETURN 'approved';
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_budget_planning(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_fy int := accounting.ps_fy(p_tenant, current_date);
BEGIN
  PERFORM accounting.fund_require_read(p_tenant);
  RETURN jsonb_build_object(
    'fiscal_year', v_fy, 'can_edit', accounting.ps_can_edit(p_tenant), 'me', auth.uid(),
    'funds', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name) FROM accounting.funds WHERE tenant_id = p_tenant AND is_active), '[]'),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name) ORDER BY code) FROM accounting.accounts WHERE tenant_id = p_tenant AND is_active AND type IN ('expense', 'asset') AND NOT coalesce(is_cash, false)), '[]'),
    'members', coalesce((SELECT jsonb_agg(jsonb_build_object('user_id', m.user_id, 'role', m.role, 'email', u.email) ORDER BY u.email) FROM public.tenant_members m LEFT JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant), '[]'),
    'projects', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'fund_id', p.fund_id, 'fund', f.name, 'account_id', p.account_id, 'account', a.code || ' ' || a.name,
        'start_fy', p.start_fy, 'end_fy', p.end_fy, 'status', p.status, 'notes', p.notes,
        'phases', coalesce((SELECT jsonb_agg(jsonb_build_object('fiscal_year', h.fiscal_year, 'amount', h.amount, 'adopted', h.adopted_at IS NOT NULL) ORDER BY h.fiscal_year) FROM accounting.ps_project_phases h WHERE h.project_id = p.id), '[]'),
        'total', (SELECT coalesce(sum(amount), 0) FROM accounting.ps_project_phases h WHERE h.project_id = p.id),
        'spent', (SELECT coalesce(sum(accounting.ps_spent(p_tenant, h.fiscal_year, p.fund_id, p.account_id)), 0) FROM accounting.ps_project_phases h WHERE h.project_id = p.id AND h.adopted_at IS NOT NULL)) ORDER BY p.name)
      FROM accounting.ps_capital_projects p JOIN accounting.funds f ON f.id = p.fund_id JOIN accounting.accounts a ON a.id = p.account_id WHERE p.tenant_id = p_tenant), '[]'),
    'lines', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'fiscal_year', a.fiscal_year, 'fund', f.name, 'account', ac.code || ' ' || ac.name, 'label', a.label,
        'budget', a.original + a.amended, 'available', accounting.ps_available(p_tenant, a.fiscal_year, a.fund_id, a.account_id), 'carry_forward', a.carry_forward) ORDER BY a.fiscal_year DESC, f.name, ac.code)
      FROM accounting.ps_appropriations a JOIN accounting.funds f ON f.id = a.fund_id JOIN accounting.accounts ac ON ac.id = a.account_id
      WHERE a.tenant_id = p_tenant AND a.fiscal_year BETWEEN v_fy - 1 AND v_fy + 1), '[]'),
    'carry_runs', coalesce((SELECT jsonb_agg(jsonb_build_object('from_fy', from_fy, 'total', total, 'created_at', created_at) ORDER BY from_fy DESC) FROM accounting.ps_carry_runs WHERE tenant_id = p_tenant), '[]'),
    'rules', coalesce((SELECT jsonb_agg(jsonb_build_object('step', step, 'label', label, 'min_amount', min_amount, 'approver', approver, 'approver_user', approver_user) ORDER BY step) FROM accounting.ps_transfer_rules WHERE tenant_id = p_tenant), '[]'),
    'transfers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'number', t.number, 'amount', t.amount, 'reason', t.reason, 'status', t.status, 'steps', t.steps,
        'current_step', t.current_step, 'requested_by', t.requested_by, 'created_at', t.created_at,
        'from', fa.name || ' / ' || aa.code || ' ' || aa.name, 'to', fb.name || ' / ' || ab.code || ' ' || ab.name, 'fiscal_year', a.fiscal_year,
        'can_decide', t.status = 'pending' AND t.requested_by <> auth.uid() AND accounting.ps_transfer_can_approve(p_tenant, t.steps->(t.current_step - 1))
          AND NOT EXISTS (SELECT 1 FROM accounting.ps_transfer_approvals x WHERE x.transfer_id = t.id AND x.approver = auth.uid()),
        'approvals', coalesce((SELECT jsonb_agg(jsonb_build_object('step', x.step, 'decision', x.decision, 'note', x.note, 'decided_at', x.decided_at) ORDER BY x.decided_at) FROM accounting.ps_transfer_approvals x WHERE x.transfer_id = t.id), '[]'))
        ORDER BY t.number DESC)
      FROM accounting.ps_transfers t JOIN accounting.ps_appropriations a ON a.id = t.from_id JOIN accounting.funds fa ON fa.id = a.fund_id JOIN accounting.accounts aa ON aa.id = a.account_id
      JOIN accounting.ps_appropriations b ON b.id = t.to_id JOIN accounting.funds fb ON fb.id = b.fund_id JOIN accounting.accounts ab ON ab.id = b.account_id
      WHERE t.tenant_id = p_tenant), '[]'));
END;
$$;

REVOKE ALL ON FUNCTION accounting.ps_transfer_can_approve(uuid, jsonb) FROM PUBLIC, anon, authenticated;
DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY['ps_project_save(uuid,jsonb)', 'ps_project_adopt_year(uuid,uuid,integer)', 'ps_set_carry_forward(uuid,uuid,boolean)',
    'ps_carry_forward(uuid,integer,boolean)', 'ps_transfer_rules_save(uuid,jsonb)', 'ps_transfer_request(uuid,uuid,uuid,numeric,text)',
    'ps_transfer_decide(uuid,uuid,boolean,text)', 'ps_budget_planning(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
