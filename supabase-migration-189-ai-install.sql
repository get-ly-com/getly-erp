-- Run after supabase-migration-188.
-- AI install: after the Setup Assistant's research, set up the company's starter records in one go,
-- and list every change so the owner can undo any of it.
-- * accounting.ai_install(p_tenant, p_plan): base currency (only when unset), products and services
--   from the website's offerings (inventory.items, no stock, no price), competitors as CRM companies
--   tagged "competitor". Never overwrites or duplicates (matches by name).
-- * accounting.install_changes lists what it made; accounting.undo_install_change removes one record
--   (only if nothing uses it yet) or puts the old setting back.
-- Managers only (owner/admin), like other setup actions.

CREATE TABLE IF NOT EXISTS accounting.install_changes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('item', 'company', 'setting')),
  ref_id UUID,
  label TEXT NOT NULL CHECK (length(label) <= 300),
  old_value TEXT,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  undone_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS install_changes_tenant ON accounting.install_changes (tenant_id, created_at DESC);
ALTER TABLE accounting.install_changes ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON accounting.install_changes;
CREATE POLICY tenant_rows ON accounting.install_changes FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.install_changes TO authenticated;

CREATE OR REPLACE FUNCTION accounting.ai_install(p_tenant UUID, p_plan JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_currency TEXT := upper(left(btrim(coalesce(p_plan->>'currency', '')), 3));
  v_old TEXT;
  v_name TEXT;
  v_id UUID;
  v_n INT := 0;
  v_items INT := 0;
  v_companies INT := 0;
  v_currency_set BOOLEAN := false;
  v_tag UUID;
  c JSONB;
BEGIN
  PERFORM accounting.require_manager(p_tenant);

  -- Base currency, only if the company has none yet
  IF v_currency ~ '^[A-Z]{3}$' THEN
    SELECT base_currency INTO v_old FROM accounting.settings WHERE tenant_id = p_tenant;
    IF NOT FOUND THEN
      INSERT INTO accounting.settings (tenant_id, base_currency, updated_at) VALUES (p_tenant, v_currency, now());
      v_currency_set := true;
    ELSIF coalesce(v_old, '') = '' THEN
      UPDATE accounting.settings SET base_currency = v_currency, updated_at = now() WHERE tenant_id = p_tenant;
      v_currency_set := true;
    END IF;
    IF v_currency_set THEN
      INSERT INTO accounting.install_changes (tenant_id, kind, label, old_value, created_by)
      VALUES (p_tenant, 'setting', 'Base currency set to ' || v_currency, coalesce(v_old, ''), auth.uid());
    END IF;
  END IF;

  -- Products and services from the website
  FOR v_name IN SELECT DISTINCT left(btrim(x), 120) FROM jsonb_array_elements_text(coalesce(p_plan->'offerings', '[]'::jsonb)) AS x WHERE btrim(x) <> '' LIMIT 15 LOOP
    CONTINUE WHEN EXISTS (SELECT 1 FROM inventory.items WHERE tenant_id = p_tenant AND lower(name) = lower(v_name));
    v_n := v_n + 1;
    INSERT INTO inventory.items (tenant_id, sku, name, quantity, price)
    VALUES (p_tenant, 'AI-' || upper(substr(md5(v_name || p_tenant::text), 1, 6)), v_name, 0, NULL)
    ON CONFLICT DO NOTHING
    RETURNING id INTO v_id;
    IF v_id IS NOT NULL THEN
      INSERT INTO accounting.install_changes (tenant_id, kind, ref_id, label, created_by) VALUES (p_tenant, 'item', v_id, 'Product or service: ' || v_name, auth.uid());
      v_items := v_items + 1;
    END IF;
    v_id := NULL;
  END LOOP;

  -- Competitors to watch in CRM, under a "Competitor" tag
  IF jsonb_array_length(coalesce(p_plan->'competitors', '[]'::jsonb)) > 0 THEN
    SELECT id INTO v_tag FROM crm.tags WHERE tenant_id = p_tenant AND lower(name) = 'competitor' LIMIT 1;
    IF v_tag IS NULL THEN
      INSERT INTO crm.tags (tenant_id, name, color) VALUES (p_tenant, 'Competitor', 'red') RETURNING id INTO v_tag;
    END IF;
  END IF;
  FOR c IN SELECT x FROM jsonb_array_elements(coalesce(p_plan->'competitors', '[]'::jsonb)) AS x LIMIT 10 LOOP
    v_name := left(btrim(coalesce(c->>'name', '')), 120);
    CONTINUE WHEN v_name = '' OR EXISTS (SELECT 1 FROM crm.companies WHERE tenant_id = p_tenant AND lower(name) = lower(v_name));
    INSERT INTO crm.companies (tenant_id, name, website, industry, notes, tags)
    VALUES (p_tenant, v_name, left(coalesce(c->>'domain', ''), 253), left(coalesce(p_plan->>'industry', ''), 120),
      left(concat_ws(E'\n', 'Competitor found during setup.', nullif('Strength: ' || coalesce(c->>'strength', ''), 'Strength: '),
        nullif('Weakness: ' || coalesce(c->>'weakness', ''), 'Weakness: ')), 2000),
      ARRAY[v_tag])
    RETURNING id INTO v_id;
    INSERT INTO accounting.install_changes (tenant_id, kind, ref_id, label, created_by) VALUES (p_tenant, 'company', v_id, 'Competitor in CRM: ' || v_name, auth.uid());
    v_companies := v_companies + 1;
  END LOOP;

  RETURN json_build_object('items', v_items, 'competitors', v_companies, 'currency', CASE WHEN v_currency_set THEN v_currency END);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.install_changes_list(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((SELECT json_agg(json_build_object('id', id, 'kind', kind, 'ref_id', ref_id, 'label', label, 'created_at', created_at, 'undone_at', undone_at) ORDER BY created_at, label)
    FROM accounting.install_changes WHERE tenant_id = p_tenant), '[]'::json);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.undo_install_change(p_tenant UUID, p_id UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r accounting.install_changes;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO r FROM accounting.install_changes WHERE id = p_id AND tenant_id = p_tenant AND undone_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'That change was already undone'; END IF;
  BEGIN
    IF r.kind = 'item' THEN DELETE FROM inventory.items WHERE id = r.ref_id AND tenant_id = p_tenant;
    ELSIF r.kind = 'company' THEN DELETE FROM crm.companies WHERE id = r.ref_id AND tenant_id = p_tenant;
    ELSIF r.kind = 'setting' THEN UPDATE accounting.settings SET base_currency = nullif(r.old_value, ''), updated_at = now() WHERE tenant_id = p_tenant;
    END IF;
  EXCEPTION WHEN foreign_key_violation THEN
    RAISE EXCEPTION 'This is already in use (on an invoice, deal or similar), so it can''t be removed here';
  END;
  UPDATE accounting.install_changes SET undone_at = now() WHERE id = p_id;
  RETURN json_build_object('undone', true);
END;
$$;

REVOKE ALL ON FUNCTION accounting.ai_install(UUID, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.install_changes_list(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.undo_install_change(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.ai_install(UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.install_changes_list(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.undo_install_change(UUID, UUID) TO authenticated;
