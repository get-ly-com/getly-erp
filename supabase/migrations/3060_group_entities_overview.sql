-- 3060: multi-entity group overview, transfer pricing notes and group approvals.
-- Builds on the existing company group (accounting.company_groups / group_companies / group_ownership / group_rates,
-- intercompany_entries / intercompany_invoices, consolidation_worksheet). Additive only.
--   group_entities_overview: one screen per group: each company's country, currency, country pack status,
--     e-invoicing rule, next tax return date, open intercompany balances, pairs with no transfer pricing note,
--     approval requests.
--   group_transfer_pricing + save/delete_transfer_pricing: the written basis for prices between group companies.
--   group_settings + group_requests + request/decide functions: intercompany entries above a group limit wait for
--     a second owner/admin; a trigger on intercompany_entries refuses unapproved entries above the limit
--     (it does nothing while no limit is set, which is the default).

-- Tables -------------------------------------------------------------------------------------------------------

CREATE TABLE accounting.group_transfer_pricing (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id uuid NOT NULL REFERENCES accounting.company_groups(id) ON DELETE CASCADE,
  from_tenant uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  to_tenant uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('goods', 'services', 'management_fee', 'royalty', 'loan', 'cost_sharing', 'other')),
  method text NOT NULL CHECK (method IN ('cup', 'resale_price', 'cost_plus', 'tnmm', 'profit_split', 'other')),
  markup_pct numeric CHECK (markup_pct IS NULL OR (markup_pct > -100 AND markup_pct <= 1000)),
  note text NOT NULL CHECK (length(btrim(note)) > 0),
  reviewed_on date,
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (from_tenant <> to_tenant),
  UNIQUE (group_id, from_tenant, to_tenant, kind)
);

CREATE TABLE accounting.group_settings (
  group_id uuid PRIMARY KEY REFERENCES accounting.company_groups(id) ON DELETE CASCADE,
  approval_limit numeric CHECK (approval_limit IS NULL OR approval_limit > 0),
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE accounting.group_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id uuid NOT NULL REFERENCES accounting.company_groups(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('loan', 'charge', 'repayment', 'invoice')),
  from_tenant uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  to_tenant uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  entry_date date NOT NULL,
  amount numeric NOT NULL CHECK (amount > 0),
  currency text NOT NULL,
  group_amount numeric NOT NULL,
  memo text NOT NULL,
  data jsonb NOT NULL,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
  requested_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  requested_at timestamptz NOT NULL DEFAULT now(),
  decided_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  decided_at timestamptz,
  decision_note text,
  posted_id uuid
);
CREATE INDEX group_requests_group_idx ON accounting.group_requests (group_id, status, requested_at DESC);
CREATE INDEX group_transfer_pricing_pair_idx ON accounting.group_transfer_pricing (group_id, from_tenant, to_tenant);

ALTER TABLE accounting.group_transfer_pricing ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.group_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.group_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.group_transfer_pricing, accounting.group_settings, accounting.group_requests FROM public, anon, authenticated;

-- Helpers ------------------------------------------------------------------------------------------------------

-- Company currency without the membership filter (only for use inside other checked functions)
CREATE FUNCTION accounting.group_company_currency(p_company uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT coalesce((SELECT s.base_currency FROM accounting.settings s WHERE s.tenant_id = p_company), 'USD');
$$;

-- Group-currency value of an amount, using the latest group closing rate on or before the date (else the earliest one).
-- NULL when the group has no rate for that currency.
CREATE FUNCTION accounting.group_amount_of(p_group uuid, p_currency text, p_amount numeric, p_date date)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT CASE WHEN p_currency = g.currency THEN round(p_amount, 2)
    ELSE round(p_amount * coalesce(
      (SELECT r.closing_rate FROM accounting.group_rates r WHERE r.group_id = p_group AND r.currency = p_currency AND r.rate_date <= p_date ORDER BY r.rate_date DESC LIMIT 1),
      (SELECT r.closing_rate FROM accounting.group_rates r WHERE r.group_id = p_group AND r.currency = p_currency ORDER BY r.rate_date LIMIT 1)), 2) END
  FROM accounting.company_groups g WHERE g.id = p_group;
$$;

-- Next tax return due on or after today, from the country pack's usual cycle (same rule as core.add_tax_dates)
CREATE FUNCTION accounting.group_next_tax_return(p_country text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  c core.country_packs;
  v_months int;
  v_end date;
  guard int := 0;
BEGIN
  SELECT * INTO c FROM core.country_packs WHERE code = p_country;
  IF c.code IS NULL OR c.tax_return_every IS NULL OR c.tax_return_due_days IS NULL THEN
    RETURN NULL;
  END IF;
  v_months := CASE c.tax_return_every WHEN 'month' THEN 1 WHEN 'two_months' THEN 2 WHEN 'quarter' THEN 3 ELSE 12 END;
  v_end := (date_trunc('year', CURRENT_DATE) + make_interval(months => ((extract(month FROM CURRENT_DATE)::int - 1) / v_months) * v_months))::date - 1;
  WHILE v_end + c.tax_return_due_days < CURRENT_DATE AND guard < 30 LOOP
    v_end := ((v_end + 1) + make_interval(months => v_months))::date - 1;
    guard := guard + 1;
  END LOOP;
  RETURN jsonb_build_object('tax', coalesce(c.tax_name, 'Tax'), 'every', c.tax_return_every, 'period_end', v_end,
    'due_on', v_end + c.tax_return_due_days, 'due_days', c.tax_return_due_days);
END;
$$;

-- Open intercompany balances per pair: register entries not tied to an invoice (loans, charges less repayments)
-- plus intercompany invoices not yet paid. owed_from is in the seller's currency, owed_to in the buyer's.
CREATE FUNCTION accounting.group_open_intercompany(p_group uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH src AS (
    SELECT i.from_tenant, i.to_tenant,
      sum(CASE WHEN i.kind = 'repayment' THEN -i.from_amount ELSE i.from_amount END) AS owed_from,
      sum(CASE WHEN i.kind = 'repayment' THEN -i.to_amount ELSE i.to_amount END) AS owed_to
    FROM accounting.intercompany_entries i
    WHERE i.group_id = p_group AND i.voided_at IS NULL
      AND NOT EXISTS (SELECT 1 FROM accounting.intercompany_invoices x WHERE x.ic_entry_id = i.id)
    GROUP BY 1, 2
    UNION ALL
    SELECT x.from_tenant, x.to_tenant,
      sum(greatest(inv.amount - inv.amount_paid, 0)),
      sum(round(b.base_amount * greatest(b.amount - b.amount_paid, 0) / nullif(b.amount, 0), 2))
    FROM accounting.intercompany_invoices x
    JOIN accounting.invoices inv ON inv.id = x.invoice_id
    JOIN accounting.bills b ON b.id = x.bill_id
    WHERE x.group_id = p_group AND inv.status IN ('sent', 'partial', 'paid')
    GROUP BY 1, 2
  ), pairs AS (
    SELECT from_tenant, to_tenant, sum(owed_from) AS owed_from, sum(coalesce(owed_to, 0)) AS owed_to
    FROM src GROUP BY 1, 2
    HAVING sum(owed_from) <> 0 OR sum(coalesce(owed_to, 0)) <> 0
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'from', p.from_tenant, 'to', p.to_tenant, 'from_name', f.name, 'to_name', t.name,
      'owed_from', p.owed_from, 'from_currency', accounting.group_company_currency(p.from_tenant),
      'owed_to', p.owed_to, 'to_currency', accounting.group_company_currency(p.to_tenant),
      'group_from', accounting.group_amount_of(p_group, accounting.group_company_currency(p.from_tenant), p.owed_from, CURRENT_DATE),
      'group_to', accounting.group_amount_of(p_group, accounting.group_company_currency(p.to_tenant), p.owed_to, CURRENT_DATE))
    ORDER BY f.name, t.name), '[]'::jsonb)
  FROM pairs p JOIN public.tenants f ON f.id = p.from_tenant JOIN public.tenants t ON t.id = p.to_tenant;
$$;

REVOKE ALL ON FUNCTION accounting.group_company_currency(uuid) FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.group_amount_of(uuid, text, numeric, date) FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.group_next_tax_return(text) FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.group_open_intercompany(uuid) FROM public, anon, authenticated;

-- Group overview -----------------------------------------------------------------------------------------------

CREATE FUNCTION accounting.group_entities_overview(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  the_group uuid := accounting.require_group(p_tenant);
  g accounting.company_groups;
  parent uuid := accounting.group_parent(the_group);
  entities jsonb;
BEGIN
  SELECT * INTO g FROM accounting.company_groups WHERE id = the_group;

  WITH m AS (
    SELECT c.tenant_id, t.name, accounting.group_company_currency(c.tenant_id) AS currency,
      coalesce(
        (SELECT tc.country FROM core.tenant_countries tc WHERE tc.tenant_id = c.tenant_id AND tc.is_home LIMIT 1),
        (SELECT tp.code FROM accounting.tenant_packs tp WHERE tp.tenant_id = c.tenant_id AND tp.kind = 'country' ORDER BY tp.installed_at DESC LIMIT 1)
      ) AS country
    FROM accounting.group_companies c JOIN public.tenants t ON t.id = c.tenant_id
    WHERE c.group_id = the_group
  )
  SELECT jsonb_agg(jsonb_build_object(
      'id', m.tenant_id, 'name', m.name, 'is_parent', m.tenant_id = parent,
      'ownership_pct', round(accounting.group_share(the_group, m.tenant_id) * 100, 4),
      'your_role', (SELECT tm.role FROM public.tenant_members tm WHERE tm.tenant_id = m.tenant_id AND tm.user_id = auth.uid()),
      'currency', m.currency,
      'has_rate', m.currency = g.currency OR EXISTS (SELECT 1 FROM accounting.group_rates r WHERE r.group_id = the_group AND r.currency = m.currency),
      'country', m.country, 'country_name', cc.name,
      'pack_installed', EXISTS (SELECT 1 FROM accounting.tenant_packs tp WHERE tp.tenant_id = m.tenant_id AND tp.kind = 'country' AND tp.code = m.country),
      'pack_status', ap.status, 'pack_version', ap.version, 'pack_checked_on', cc.checked_on,
      'tax_name', cc.tax_name, 'tax_standard', cc.tax_standard,
      'corporate_rate', (SELECT ts.corporate_rate FROM accounting.tax_settings ts WHERE ts.tenant_id = m.tenant_id),
      'einvoicing', CASE WHEN ap.pack IS NULL THEN NULL ELSE jsonb_build_object(
        'mandate', ap.pack #>> '{einvoicing,mandate}', 'system', ap.pack #>> '{einvoicing,system}', 'from', ap.pack #>> '{einvoicing,from}') END,
      'next_tax_return', accounting.group_next_tax_return(m.country),
      'tax_dates', (SELECT coalesce(jsonb_agg(jsonb_build_object('title', k.title, 'due_on', k.due_on) ORDER BY k.due_on), '[]'::jsonb)
        FROM (SELECT title, due_on FROM grc.key_dates k WHERE k.tenant_id = m.tenant_id AND k.kind = 'tax' AND k.done_on IS NULL
              ORDER BY k.due_on LIMIT 3) k))
    ORDER BY m.tenant_id <> parent, m.name)
    INTO entities
    FROM m
    LEFT JOIN core.country_packs cc ON cc.code = m.country
    LEFT JOIN accounting.country_packs ap ON ap.country = m.country;

  RETURN json_build_object(
    'group', json_build_object('id', g.id, 'name', g.name, 'currency', g.currency, 'parent', parent),
    'this_company', p_tenant, 'is_parent', p_tenant = parent,
    'entities', entities,
    'open_intercompany', accounting.group_open_intercompany(the_group),
    'policies', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'from', p.from_tenant, 'to', p.to_tenant, 'from_name', f.name, 'to_name', t.name,
          'kind', p.kind, 'method', p.method, 'markup_pct', p.markup_pct, 'note', p.note, 'reviewed_on', p.reviewed_on, 'updated_at', p.updated_at)
        ORDER BY f.name, t.name, p.kind), '[]'::jsonb)
      FROM accounting.group_transfer_pricing p JOIN public.tenants f ON f.id = p.from_tenant JOIN public.tenants t ON t.id = p.to_tenant
      WHERE p.group_id = the_group),
    'pairs_without_policy', (SELECT coalesce(jsonb_agg(jsonb_build_object('from', q.from_tenant, 'to', q.to_tenant, 'from_name', f.name, 'to_name', t.name)
        ORDER BY f.name, t.name), '[]'::jsonb)
      FROM (SELECT DISTINCT i.from_tenant, i.to_tenant FROM accounting.intercompany_entries i
            WHERE i.group_id = the_group AND i.voided_at IS NULL
              AND NOT EXISTS (SELECT 1 FROM accounting.group_transfer_pricing p WHERE p.group_id = the_group AND p.from_tenant = i.from_tenant AND p.to_tenant = i.to_tenant)) q
      JOIN public.tenants f ON f.id = q.from_tenant JOIN public.tenants t ON t.id = q.to_tenant),
    'approval_limit', (SELECT s.approval_limit FROM accounting.group_settings s WHERE s.group_id = the_group),
    'requests', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'kind', q.kind, 'from_name', f.name, 'to_name', t.name,
          'entry_date', q.entry_date, 'amount', q.amount, 'currency', q.currency, 'group_amount', q.group_amount, 'memo', q.memo,
          'status', q.status, 'requested_at', q.requested_at, 'mine', q.requested_by = auth.uid(),
          'requested_by', (SELECT u.email FROM auth.users u WHERE u.id = q.requested_by),
          'decided_by', (SELECT u.email FROM auth.users u WHERE u.id = q.decided_by),
          'decided_at', q.decided_at, 'decision_note', q.decision_note)
        ORDER BY q.status <> 'pending', q.requested_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM accounting.group_requests WHERE group_id = the_group ORDER BY status <> 'pending', requested_at DESC LIMIT 50) q
      JOIN public.tenants f ON f.id = q.from_tenant JOIN public.tenants t ON t.id = q.to_tenant)
  );
END;
$$;

-- Transfer pricing notes ---------------------------------------------------------------------------------------

CREATE FUNCTION accounting.save_transfer_pricing(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  the_group uuid := accounting.require_group(p_tenant);
  v_from uuid;
  v_to uuid;
  v_kind text := lower(btrim(coalesce(p_data->>'kind', '')));
  v_method text := lower(btrim(coalesce(p_data->>'method', '')));
  v_note text := btrim(coalesce(p_data->>'note', ''));
  v_markup numeric;
  v_reviewed date;
  v_id uuid;
BEGIN
  BEGIN
    v_from := nullif(p_data->>'from_tenant', '')::uuid;
    v_to := nullif(p_data->>'to_tenant', '')::uuid;
    v_markup := nullif(btrim(coalesce(p_data->>'markup_pct', '')), '')::numeric;
    v_reviewed := nullif(btrim(coalesce(p_data->>'reviewed_on', '')), '')::date;
  EXCEPTION WHEN invalid_text_representation OR invalid_datetime_format OR datetime_field_overflow THEN
    RAISE EXCEPTION 'Check the companies, markup and review date';
  END;
  IF v_from IS NULL OR v_to IS NULL OR v_from = v_to THEN
    RAISE EXCEPTION 'Choose two different companies';
  END IF;
  IF (SELECT count(*) FROM accounting.group_companies WHERE group_id = the_group AND tenant_id IN (v_from, v_to)) <> 2 THEN
    RAISE EXCEPTION 'Both companies must be in the group';
  END IF;
  IF v_kind NOT IN ('goods', 'services', 'management_fee', 'royalty', 'loan', 'cost_sharing', 'other') THEN
    RAISE EXCEPTION 'Choose what is being priced';
  END IF;
  IF v_method NOT IN ('cup', 'resale_price', 'cost_plus', 'tnmm', 'profit_split', 'other') THEN
    RAISE EXCEPTION 'Choose a pricing method';
  END IF;
  IF v_markup IS NOT NULL AND (v_markup <= -100 OR v_markup > 1000) THEN
    RAISE EXCEPTION 'Enter a markup between -100%% and 1000%%';
  END IF;
  IF length(v_note) = 0 THEN
    RAISE EXCEPTION 'Write how the price is set';
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO accounting.group_transfer_pricing (group_id, from_tenant, to_tenant, kind, method, markup_pct, note, reviewed_on, created_by, updated_by)
      VALUES (the_group, v_from, v_to, v_kind, v_method, v_markup, left(v_note, 4000), v_reviewed, auth.uid(), auth.uid())
      ON CONFLICT (group_id, from_tenant, to_tenant, kind) DO UPDATE
        SET method = excluded.method, markup_pct = excluded.markup_pct, note = excluded.note, reviewed_on = excluded.reviewed_on,
            updated_by = auth.uid(), updated_at = now()
      RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.group_transfer_pricing
      SET from_tenant = v_from, to_tenant = v_to, kind = v_kind, method = v_method, markup_pct = v_markup, note = left(v_note, 4000),
          reviewed_on = v_reviewed, updated_by = auth.uid(), updated_at = now()
      WHERE id = p_id AND group_id = the_group
      RETURNING id INTO v_id;
    IF v_id IS NULL THEN
      RAISE EXCEPTION 'Not found';
    END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION accounting.delete_transfer_pricing(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  the_group uuid := accounting.require_group(p_tenant);
BEGIN
  DELETE FROM accounting.group_transfer_pricing WHERE id = p_id AND group_id = the_group;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Not found';
  END IF;
END;
$$;

-- Group approvals ----------------------------------------------------------------------------------------------

CREATE FUNCTION accounting.save_group_approval_limit(p_tenant uuid, p_limit numeric)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  the_group uuid := accounting.require_group(p_tenant);
BEGIN
  IF EXISTS (SELECT 1 FROM accounting.group_companies c WHERE c.group_id = the_group AND NOT EXISTS (
      SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = c.tenant_id AND m.user_id = auth.uid() AND m.role = 'owner')) THEN
    RAISE EXCEPTION 'Only an owner of every company in the group can change the approval limit';
  END IF;
  IF p_limit IS NOT NULL AND p_limit < 0 THEN
    RAISE EXCEPTION 'Enter a limit above zero, or leave it empty for no limit';
  END IF;
  INSERT INTO accounting.group_settings (group_id, approval_limit, updated_by)
    VALUES (the_group, nullif(round(p_limit, 2), 0), auth.uid())
    ON CONFLICT (group_id) DO UPDATE SET approval_limit = excluded.approval_limit, updated_by = auth.uid(), updated_at = now();
END;
$$;

-- Posts the entry, or the intercompany invoice, a request describes (as the signed-in user)
CREATE FUNCTION accounting.group_request_post(p_req accounting.group_requests)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  d jsonb := p_req.data;
BEGIN
  IF p_req.kind = 'invoice' THEN
    RETURN accounting.create_intercompany_invoice(p_req.from_tenant, p_req.to_tenant, p_req.entry_date,
      nullif(d->>'due_date', '')::date, d->'lines', nullif(d->>'rate', '')::numeric, p_req.memo);
  END IF;
  RETURN accounting.create_intercompany(p_req.from_tenant, p_req.kind, p_req.from_tenant, p_req.to_tenant, p_req.entry_date,
    p_req.amount, nullif(d->>'rate', '')::numeric, nullif(d->>'from_account', '')::uuid, nullif(d->>'to_account', '')::uuid, p_req.memo);
END;
$$;
REVOKE ALL ON FUNCTION accounting.group_request_post(accounting.group_requests) FROM public, anon, authenticated;

CREATE FUNCTION accounting.request_group_intercompany(p_tenant uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  the_group uuid := accounting.require_group(p_tenant);
  req accounting.group_requests;
  v_limit numeric;
  v_amount numeric;
  v_cur text;
  v_group_amount numeric;
  v_posted uuid;
BEGIN
  req.id := gen_random_uuid();
  req.group_id := the_group;
  req.kind := lower(btrim(coalesce(p_data->>'kind', '')));
  req.memo := btrim(coalesce(p_data->>'memo', ''));
  req.data := p_data;
  BEGIN
    req.from_tenant := nullif(p_data->>'from_tenant', '')::uuid;
    req.to_tenant := nullif(p_data->>'to_tenant', '')::uuid;
    req.entry_date := coalesce(nullif(p_data->>'entry_date', '')::date, CURRENT_DATE);
    IF req.kind = 'invoice' THEN
      SELECT sum(round((l->>'quantity')::numeric * (l->>'unit_price')::numeric, 2)) INTO v_amount
        FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_data->'lines') = 'array' THEN p_data->'lines' ELSE '[]'::jsonb END) l;
    ELSE
      v_amount := round(nullif(p_data->>'amount', '')::numeric, 2);
    END IF;
  EXCEPTION WHEN invalid_text_representation OR invalid_datetime_format OR datetime_field_overflow THEN
    RAISE EXCEPTION 'Check the companies, date and amount';
  END;
  IF req.kind NOT IN ('loan', 'charge', 'repayment', 'invoice') THEN
    RAISE EXCEPTION 'Choose a type';
  END IF;
  IF req.from_tenant IS NULL OR req.to_tenant IS NULL OR req.from_tenant = req.to_tenant THEN
    RAISE EXCEPTION 'Choose two different companies';
  END IF;
  IF (SELECT count(*) FROM accounting.group_companies WHERE group_id = the_group AND tenant_id IN (req.from_tenant, req.to_tenant)) <> 2 THEN
    RAISE EXCEPTION 'Both companies must be in the group';
  END IF;
  IF coalesce(v_amount, 0) <= 0 THEN
    RAISE EXCEPTION 'Enter an amount';
  END IF;
  IF length(req.memo) = 0 THEN
    RAISE EXCEPTION 'Enter a description';
  END IF;

  v_cur := accounting.group_company_currency(req.from_tenant);
  v_group_amount := accounting.group_amount_of(the_group, v_cur, v_amount, req.entry_date);
  SELECT approval_limit INTO v_limit FROM accounting.group_settings WHERE group_id = the_group;
  IF v_limit IS NOT NULL AND v_group_amount IS NULL THEN
    RAISE EXCEPTION 'Add a % group rate first, so the amount can be checked against the approval limit', v_cur;
  END IF;

  IF v_limit IS NULL OR v_group_amount <= v_limit THEN
    req.amount := v_amount;
    v_posted := accounting.group_request_post(req);
    RETURN json_build_object('status', 'posted', 'posted', v_posted, 'group_amount', v_group_amount, 'limit', v_limit);
  END IF;

  INSERT INTO accounting.group_requests (id, group_id, kind, from_tenant, to_tenant, entry_date, amount, currency, group_amount, memo, data, requested_by)
    VALUES (req.id, the_group, req.kind, req.from_tenant, req.to_tenant, req.entry_date, v_amount, v_cur, v_group_amount, left(req.memo, 500), p_data, auth.uid());
  RETURN json_build_object('status', 'pending', 'id', req.id, 'group_amount', v_group_amount, 'limit', v_limit);
END;
$$;

CREATE FUNCTION accounting.decide_group_request(p_tenant uuid, p_request uuid, p_approve boolean, p_note text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  the_group uuid := accounting.require_group(p_tenant);
  req accounting.group_requests;
  v_posted uuid;
BEGIN
  SELECT * INTO req FROM accounting.group_requests WHERE id = p_request AND group_id = the_group FOR UPDATE;
  IF req.id IS NULL THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF req.status <> 'pending' THEN
    RAISE EXCEPTION 'This request has already been decided';
  END IF;

  IF NOT coalesce(p_approve, false) THEN
    UPDATE accounting.group_requests SET status = 'rejected', decided_by = auth.uid(), decided_at = now(),
      decision_note = nullif(left(btrim(coalesce(p_note, '')), 500), '') WHERE id = req.id;
    RETURN json_build_object('status', 'rejected');
  END IF;

  IF req.requested_by = auth.uid() THEN
    RAISE EXCEPTION 'Someone else who is an owner or admin of every company in the group must approve a request you made. With no second person, lower or remove the limit instead.';
  END IF;

  UPDATE accounting.group_requests SET status = 'approved', decided_by = auth.uid(), decided_at = now(),
    decision_note = nullif(left(btrim(coalesce(p_note, '')), 500), '') WHERE id = req.id;
  PERFORM set_config('accounting.group_request', req.id::text, true);
  v_posted := accounting.group_request_post(req);
  PERFORM set_config('accounting.group_request', '', true);
  UPDATE accounting.group_requests SET posted_id = v_posted WHERE id = req.id;
  RETURN json_build_object('status', 'approved', 'posted', v_posted);
END;
$$;

-- Above the group limit, an intercompany entry needs an approved request (applies to the Company group page,
-- intercompany invoices and anything else that writes intercompany_entries). No limit set: nothing changes.
CREATE FUNCTION accounting.guard_group_approval_limit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_limit numeric;
  v_cur text;
  v_amount numeric;
  v_req uuid;
BEGIN
  SELECT approval_limit INTO v_limit FROM accounting.group_settings WHERE group_id = NEW.group_id;
  IF v_limit IS NULL THEN
    RETURN NEW;
  END IF;
  v_cur := accounting.group_company_currency(NEW.from_tenant);
  v_amount := accounting.group_amount_of(NEW.group_id, v_cur, NEW.from_amount, NEW.entry_date);
  IF v_amount IS NULL THEN
    RAISE EXCEPTION 'Add a % group rate first, so this entry can be checked against the group approval limit', v_cur;
  END IF;
  IF v_amount <= v_limit THEN
    RETURN NEW;
  END IF;
  v_req := nullif(current_setting('accounting.group_request', true), '')::uuid;
  IF v_req IS NOT NULL AND EXISTS (
      SELECT 1 FROM accounting.group_requests q
      WHERE q.id = v_req AND q.group_id = NEW.group_id AND q.status = 'approved' AND q.posted_id IS NULL
        AND q.from_tenant = NEW.from_tenant AND q.to_tenant = NEW.to_tenant AND q.amount = NEW.from_amount) THEN
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'This is above the group approval limit. Send it for approval on the Group overview page.';
END;
$$;
REVOKE ALL ON FUNCTION accounting.guard_group_approval_limit() FROM public, anon, authenticated;

CREATE TRIGGER guard_group_approval_limit BEFORE INSERT ON accounting.intercompany_entries
  FOR EACH ROW EXECUTE FUNCTION accounting.guard_group_approval_limit();

-- Grants -------------------------------------------------------------------------------------------------------

REVOKE ALL ON FUNCTION accounting.group_entities_overview(uuid) FROM public, anon;
REVOKE ALL ON FUNCTION accounting.save_transfer_pricing(uuid, uuid, jsonb) FROM public, anon;
REVOKE ALL ON FUNCTION accounting.delete_transfer_pricing(uuid, uuid) FROM public, anon;
REVOKE ALL ON FUNCTION accounting.save_group_approval_limit(uuid, numeric) FROM public, anon;
REVOKE ALL ON FUNCTION accounting.request_group_intercompany(uuid, jsonb) FROM public, anon;
REVOKE ALL ON FUNCTION accounting.decide_group_request(uuid, uuid, boolean, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION accounting.group_entities_overview(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.save_transfer_pricing(uuid, uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.delete_transfer_pricing(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.save_group_approval_limit(uuid, numeric) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.request_group_intercompany(uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.decide_group_request(uuid, uuid, boolean, text) TO authenticated;
