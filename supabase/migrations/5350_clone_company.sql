-- 5350 Clone My Business (wave 6, pain: "growing to a second branch or country breaks everything")
-- Nothing copied one company's setup into another. This makes a new company (through public.create_tenant, so the
-- company limit and the new-company setup still apply) and copies the SETUP only, never transactions or people:
--   chart of accounts (codes the new company doesn't have yet), cost centres, payment terms, tax rates (same country only),
--   job roles with their permissions, field rules and staff home screens, product categories and the product list with
--   prices (no stock, no cost, no supplier), bookable services, email templates, field price book, departments.
-- Then, for a different country, it installs that country's tax pack and payroll rules and sets the base currency.
--   core.clone_company(p_source, p_name, p_country, p_currency, p_parts)  -> summary of what was copied
--   core.clone_preview(p_source)                                          -> what would be copied
-- The caller must be the owner of the source company. Optional parts: accounts, cost_centers, payment_terms, tax_rates,
-- roles, items, services, email_templates, price_book, departments (default all).

CREATE OR REPLACE FUNCTION core.clone_preview(p_source uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_source AND m.user_id = auth.uid() AND m.role = 'owner') THEN
    RAISE EXCEPTION 'Only the owner can copy this company';
  END IF;
  RETURN jsonb_build_object(
    'name', (SELECT name FROM public.tenants WHERE id = p_source),
    'currency', accounting.base_currency(p_source),
    'accounts', (SELECT count(*) FROM accounting.accounts WHERE tenant_id = p_source AND coalesce(is_active, true)),
    'cost_centers', (SELECT count(*) FROM accounting.cost_centers WHERE tenant_id = p_source AND coalesce(is_active, true)),
    'payment_terms', (SELECT count(*) FROM accounting.payment_terms WHERE tenant_id = p_source AND coalesce(is_active, true)),
    'tax_rates', (SELECT count(*) FROM accounting.tax_rates WHERE tenant_id = p_source AND coalesce(is_active, true)),
    'roles', (SELECT count(*) FROM access.roles WHERE tenant_id = p_source),
    'items', (SELECT count(*) FROM inventory.items WHERE tenant_id = p_source),
    'services', (SELECT count(*) FROM scheduler.services WHERE tenant_id = p_source AND coalesce(is_active, true)),
    'email_templates', (SELECT count(*) FROM crm.email_templates WHERE tenant_id = p_source),
    'price_book', (SELECT count(*) FROM field.pb_services WHERE tenant_id = p_source AND coalesce(active, true)),
    'departments', (SELECT count(*) FROM hr.departments WHERE tenant_id = p_source),
    'company_limit', sysadmin.company_limit(auth.uid()),
    'companies_owned', (SELECT count(*) FROM public.tenant_members WHERE user_id = auth.uid() AND role = 'owner'));
END $$;

CREATE OR REPLACE FUNCTION core.clone_company(p_source uuid, p_name text, p_country text DEFAULT NULL,
                                              p_currency text DEFAULT NULL, p_parts text[] DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  parts text[] := coalesce(p_parts, ARRAY['accounts','cost_centers','payment_terms','tax_rates','roles','items','services','email_templates','price_book','departments']);
  t public.tenants;
  dst uuid;
  n jsonb := '{}';
  c int;
  v_country text := upper(nullif(btrim(coalesce(p_country, '')), ''));
  v_currency text := upper(nullif(btrim(coalesce(p_currency, '')), ''));
  v_notes text[] := ARRAY[]::text[];
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_source AND m.user_id = auth.uid() AND m.role = 'owner') THEN
    RAISE EXCEPTION 'Only the owner can copy this company';
  END IF;
  IF length(btrim(coalesce(p_name, ''))) < 2 THEN RAISE EXCEPTION 'Give the new company a name'; END IF;
  IF v_country IS NOT NULL AND v_country !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Use a two-letter country code, like AE or GB'; END IF;
  IF v_currency IS NOT NULL AND v_currency !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Use a three-letter currency code, like AED or GBP'; END IF;

  t := public.create_tenant(p_name);          -- company limit, owner membership and new-company setup
  dst := t.id;

  -- Old id -> new id, so roles, categories and items keep their links
  CREATE TEMP TABLE IF NOT EXISTS clone_map (kind text, old_id uuid, new_id uuid, PRIMARY KEY (kind, old_id)) ON COMMIT DROP;
  DELETE FROM clone_map;

  IF 'accounts' = ANY (parts) THEN
    INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_active, is_cash)
    SELECT dst, a.code, a.name, a.type, false, a.is_active, a.is_cash
    FROM accounting.accounts a
    WHERE a.tenant_id = p_source AND NOT EXISTS (SELECT 1 FROM accounting.accounts x WHERE x.tenant_id = dst AND x.code = a.code);
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('accounts', c);
  END IF;

  IF 'cost_centers' = ANY (parts) THEN
    INSERT INTO accounting.cost_centers (tenant_id, code, name, is_active)
    SELECT dst, code, name, is_active FROM accounting.cost_centers s
    WHERE s.tenant_id = p_source AND NOT EXISTS (SELECT 1 FROM accounting.cost_centers x WHERE x.tenant_id = dst AND x.code = s.code);
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('cost_centers', c);
  END IF;

  IF 'payment_terms' = ANY (parts) THEN
    INSERT INTO accounting.payment_terms (tenant_id, term_code, description, net_days, discount_percent, discount_days, is_active, notes)
    SELECT dst, term_code, description, net_days, discount_percent, discount_days, is_active, notes FROM accounting.payment_terms s
    WHERE s.tenant_id = p_source AND NOT EXISTS (SELECT 1 FROM accounting.payment_terms x WHERE x.tenant_id = dst AND x.term_code = s.term_code);
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('payment_terms', c);
  END IF;

  -- Tax rates belong to a country: only copied when the new company stays in the same country
  IF 'tax_rates' = ANY (parts) THEN
    IF v_country IS NULL THEN
      INSERT INTO accounting.tax_rates (tenant_id, name, rate, is_active)
      SELECT dst, name, rate, is_active FROM accounting.tax_rates s
      WHERE s.tenant_id = p_source AND NOT EXISTS (SELECT 1 FROM accounting.tax_rates x WHERE x.tenant_id = dst AND x.name = s.name);
      GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('tax_rates', c);
    ELSE
      v_notes := array_append(v_notes, ('Tax rates come from the new country''s pack, not the old company.')::text);
    END IF;
  END IF;

  IF 'roles' = ANY (parts) THEN
    INSERT INTO clone_map SELECT 'role', id, gen_random_uuid() FROM access.roles WHERE tenant_id = p_source;
    INSERT INTO access.roles (id, tenant_id, name, description, tier, inherits_from, industry, mfa_required, created_by)
    SELECT m.new_id, dst, r.name, r.description, r.tier, NULL, r.industry, r.mfa_required, auth.uid()
    FROM access.roles r JOIN clone_map m ON m.kind = 'role' AND m.old_id = r.id
    WHERE NOT EXISTS (SELECT 1 FROM access.roles x WHERE x.tenant_id = dst AND x.name = r.name);
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('roles', c);
    DELETE FROM clone_map m WHERE m.kind = 'role' AND NOT EXISTS (SELECT 1 FROM access.roles x WHERE x.id = m.new_id);
    UPDATE access.roles r SET inherits_from = mp.new_id
      FROM access.roles src, clone_map m, clone_map mp
      WHERE m.kind = 'role' AND r.id = m.new_id AND src.id = m.old_id
        AND mp.kind = 'role' AND mp.old_id = src.inherits_from;
    INSERT INTO access.role_permissions (role_id, perm_key, effect, scope, conditions)
    SELECT m.new_id, p.perm_key, p.effect, p.scope, p.conditions
    FROM access.role_permissions p JOIN clone_map m ON m.kind = 'role' AND m.old_id = p.role_id
    ON CONFLICT DO NOTHING;
    INSERT INTO access.field_rules (role_id, module, field, mode)
    SELECT m.new_id, f.module, f.field, f.mode
    FROM access.field_rules f JOIN clone_map m ON m.kind = 'role' AND m.old_id = f.role_id
    ON CONFLICT DO NOTHING;
    INSERT INTO access.role_home (role_id, tenant_id, tiles, updated_by)
    SELECT m.new_id, dst, h.tiles, auth.uid()
    FROM access.role_home h JOIN clone_map m ON m.kind = 'role' AND m.old_id = h.role_id
    ON CONFLICT DO NOTHING;
  END IF;

  IF 'items' = ANY (parts) THEN
    INSERT INTO clone_map SELECT 'category', id, gen_random_uuid() FROM inventory.categories WHERE tenant_id = p_source;
    INSERT INTO inventory.categories (id, tenant_id, name)
    SELECT m.new_id, dst, s.name FROM inventory.categories s JOIN clone_map m ON m.kind = 'category' AND m.old_id = s.id;
    INSERT INTO clone_map SELECT 'item', id, gen_random_uuid() FROM inventory.items WHERE tenant_id = p_source;
    -- The product list and selling prices only: stock, cost, supplier and customs codes stay with the old company
    INSERT INTO inventory.items (id, tenant_id, sku, name, quantity, price, reorder_level, reorder_to, category_id, unit, barcode, tracks_lots, weight_kg)
    SELECT m.new_id, dst, s.sku, s.name, 0, s.price, s.reorder_level, s.reorder_to, mc.new_id, s.unit, s.barcode, s.tracks_lots, s.weight_kg
    FROM inventory.items s
    JOIN clone_map m ON m.kind = 'item' AND m.old_id = s.id
    LEFT JOIN clone_map mc ON mc.kind = 'category' AND mc.old_id = s.category_id;
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('items', c);
    IF v_currency IS NOT NULL AND v_currency IS DISTINCT FROM accounting.base_currency(p_source) THEN
      v_notes := array_append(v_notes, (('Prices were copied as numbers from ' || accounting.base_currency(p_source) || '. Check them in ' || v_currency || '.'))::text);
    END IF;
  END IF;

  IF 'services' = ANY (parts) THEN
    INSERT INTO scheduler.services (tenant_id, name, description, duration_minutes, buffer_minutes, price, location_type, location_detail,
                                    is_active, capacity, questions, recall_months, late_cancel_hours, late_cancel_fee, no_show_fee, deposit_pct, credits_per_booking)
    SELECT dst, name, description, duration_minutes, buffer_minutes, price, location_type, location_detail,
           is_active, capacity, questions, recall_months, late_cancel_hours, late_cancel_fee, no_show_fee, deposit_pct, credits_per_booking
    FROM scheduler.services WHERE tenant_id = p_source;          -- staff are not copied, so no staff_ids
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('services', c);
  END IF;

  IF 'email_templates' = ANY (parts) THEN
    INSERT INTO crm.email_templates (tenant_id, name, subject, body, created_by)
    SELECT dst, name, subject, body, auth.uid() FROM crm.email_templates WHERE tenant_id = p_source;
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('email_templates', c);
  END IF;

  IF 'price_book' = ANY (parts) THEN
    INSERT INTO field.pb_services (tenant_id, code, name, customer_description, category, family, tier, price, labour_hours, active, created_by)
    SELECT dst, code, name, customer_description, category, family, tier, price, labour_hours, active, auth.uid()
    FROM field.pb_services WHERE tenant_id = p_source;
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('price_book', c);
    IF 'items' = ANY (parts) THEN
      INSERT INTO field.pb_materials (tenant_id, item_id, markup_pct, active)
      SELECT dst, m.new_id, s.markup_pct, s.active FROM field.pb_materials s JOIN clone_map m ON m.kind = 'item' AND m.old_id = s.item_id
      WHERE s.tenant_id = p_source;
    END IF;
  END IF;

  IF 'departments' = ANY (parts) THEN
    INSERT INTO hr.departments (tenant_id, name)
    SELECT dst, s.name FROM hr.departments s
    WHERE s.tenant_id = p_source AND NOT EXISTS (SELECT 1 FROM hr.departments x WHERE x.tenant_id = dst AND x.name = s.name);
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('departments', c);
  END IF;

  -- The new country's tax, payroll and money
  IF v_country IS NOT NULL THEN
    BEGIN PERFORM accounting.install_country_pack(dst, v_country); n := n || jsonb_build_object('country_pack', v_country);
    EXCEPTION WHEN others THEN v_notes := array_append(v_notes, ('Tax pack: ' || SQLERRM)::text); END;
    BEGIN PERFORM hr.add_rule_pack(dst, v_country); n := n || jsonb_build_object('payroll_rules', v_country);
    EXCEPTION WHEN others THEN v_notes := array_append(v_notes, ('Payroll rules: ' || SQLERRM)::text); END;
  END IF;
  IF v_currency IS NOT NULL THEN
    BEGIN PERFORM accounting.set_base_currency(dst, v_currency); n := n || jsonb_build_object('currency', v_currency);
    EXCEPTION WHEN others THEN v_notes := array_append(v_notes, ('Currency: ' || SQLERRM)::text); END;
  ELSE
    BEGIN PERFORM accounting.set_base_currency(dst, accounting.base_currency(p_source));
    EXCEPTION WHEN others THEN NULL; END;
  END IF;

  RETURN jsonb_build_object('tenant_id', dst, 'name', t.name, 'copied', n, 'notes', to_jsonb(v_notes));
END $$;

REVOKE ALL ON FUNCTION core.clone_preview(uuid), core.clone_company(uuid, text, text, text, text[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.clone_preview(uuid), core.clone_company(uuid, text, text, text, text[]) TO authenticated;
