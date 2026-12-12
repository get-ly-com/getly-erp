-- 4508: installing a trade (signup /start, onboarding) never set core.tenant_classification,
-- so commerce.ir_types showed none of the trade's screens. Install now classifies; backfill existing companies.
BEGIN;
CREATE OR REPLACE FUNCTION accounting.install_industry_template(p_tenant uuid, p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  tx core.industry_taxonomy; v_pack TEXT; v_tpl JSONB; v_res JSONB;
  a JSONB; i JSONB; v_code INT; v_base INT; v_acc INT := 0; v_items INT := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO tx FROM core.industry_taxonomy WHERE code = p_code AND level >= 2;
  IF tx.code IS NULL THEN RAISE EXCEPTION 'That industry was not found'; END IF;
  v_pack := coalesce(tx.pack, (SELECT pack FROM core.industry_taxonomy WHERE code = tx.parent));
  IF v_pack IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.industry_packs WHERE code = v_pack) THEN
    RAISE EXCEPTION 'No pack runs this industry yet';
  END IF;
  v_res := accounting.install_industry_pack(p_tenant, v_pack);
  SELECT tpl INTO v_tpl FROM core.industry_templates WHERE code = tx.code;

  IF v_tpl IS NOT NULL THEN
    FOR a IN SELECT * FROM jsonb_array_elements(coalesce(v_tpl->'accounts', '[]')) LOOP
      CONTINUE WHEN a->>'type' NOT IN ('asset', 'liability', 'revenue', 'expense');
      CONTINUE WHEN EXISTS (SELECT 1 FROM accounting.accounts x WHERE x.tenant_id = p_tenant AND lower(x.name) = lower(a->>'name'));
      v_base := CASE a->>'type' WHEN 'asset' THEN 1800 WHEN 'liability' THEN 2800 WHEN 'revenue' THEN 4800 ELSE 6800 END;
      SELECT min(c) INTO v_code FROM generate_series(v_base, v_base + 199) c
       WHERE NOT EXISTS (SELECT 1 FROM accounting.accounts x WHERE x.tenant_id = p_tenant AND x.code = c::text);
      CONTINUE WHEN v_code IS NULL;
      INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
      VALUES (p_tenant, v_code::text, left(a->>'name', 120), a->>'type', false, false) ON CONFLICT DO NOTHING;
      v_acc := v_acc + 1;
    END LOOP;

    FOR i IN SELECT * FROM jsonb_array_elements(coalesce(v_tpl->'items', '[]')) LOOP
      CONTINUE WHEN EXISTS (SELECT 1 FROM inventory.items x WHERE x.tenant_id = p_tenant AND lower(x.name) = lower(i->>0));
      INSERT INTO inventory.items (tenant_id, sku, name, price, unit)
      VALUES (p_tenant, 'T-' || upper(left(md5(tx.code || lower(i->>0)), 7)), left(i->>0, 160), 0, nullif(i->>1, ''))
      ON CONFLICT DO NOTHING;
      v_items := v_items + 1;
    END LOOP;
  END IF;

  UPDATE core.tenant_industry SET template = tx.code WHERE tenant_id = p_tenant;
  -- 4508: trade screens are read from core.tenant_classification; classify the company as this trade
  -- unless the owner already picked an industry there
  INSERT INTO core.tenant_classification (tenant_id, primary_code, updated_by, updated_at)
  VALUES (p_tenant, tx.code, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET primary_code = EXCLUDED.primary_code, updated_by = EXCLUDED.updated_by, updated_at = now()
   WHERE core.tenant_classification.primary_code IS NULL;
  RETURN v_res || jsonb_build_object('template', tx.name, 'template_accounts', v_acc, 'template_items', v_items,
    'practices', coalesce(jsonb_array_length(v_tpl->'practices'), 0));
END $function$;

-- backfill companies that installed a trade but have no primary industry
INSERT INTO core.tenant_classification (tenant_id, primary_code, updated_at)
SELECT ti.tenant_id, ti.template, now() FROM core.tenant_industry ti
WHERE ti.template IS NOT NULL AND EXISTS (SELECT 1 FROM core.industry_taxonomy x WHERE x.code = ti.template)
ON CONFLICT (tenant_id) DO UPDATE SET primary_code = EXCLUDED.primary_code, updated_at = now()
 WHERE core.tenant_classification.primary_code IS NULL;
COMMIT;
