-- Email builder and Custom reports could never save (found by the 2026-11-17 interaction crawl).
-- email_template_save / custom_report_save ran as the caller, who has no access to the tables,
-- and were executable by anyone (public, anon) with no membership check. They now run as owner,
-- require an editor of the company (marketing.require_editor) and are for signed-in users only.
-- Applied to production 2026-11-17.

CREATE OR REPLACE FUNCTION marketing.email_template_save(p_tenant uuid, p_id uuid, p_name text, p_subject text, p_preview_text text, p_blocks jsonb, p_settings jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_id uuid;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  IF length(btrim(coalesce(p_name, ''))) = 0 THEN RAISE EXCEPTION 'Enter a name'; END IF;
  IF p_id IS NULL THEN
    v_id := gen_random_uuid();
    INSERT INTO marketing.email_templates (tenant, id, name, subject, preview_text, blocks, settings)
    VALUES (p_tenant, v_id, btrim(p_name), p_subject, p_preview_text, coalesce(p_blocks, '[]'::jsonb), coalesce(p_settings, '{}'::jsonb));
  ELSE
    UPDATE marketing.email_templates
       SET name = btrim(p_name), subject = p_subject, preview_text = p_preview_text,
           blocks = coalesce(p_blocks, '[]'::jsonb), settings = coalesce(p_settings, '{}'::jsonb), updated_at = now()
     WHERE id = p_id AND tenant = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Template not found'; END IF;
    v_id := p_id;
  END IF;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION marketing.custom_report_save(p_tenant uuid, p_id uuid, p_name text, p_dimensions jsonb, p_metrics jsonb, p_filters jsonb, p_viz_type text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_id uuid;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  IF length(btrim(coalesce(p_name, ''))) = 0 THEN RAISE EXCEPTION 'Enter a name'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO marketing.custom_reports (tenant, name, dimensions, metrics, filters, visualization_type)
    VALUES (p_tenant, btrim(p_name), p_dimensions, p_metrics, p_filters, p_viz_type)
    RETURNING id INTO v_id;
  ELSE
    UPDATE marketing.custom_reports
       SET name = btrim(p_name), dimensions = p_dimensions, metrics = p_metrics,
           filters = p_filters, visualization_type = p_viz_type, updated_at = now()
     WHERE id = p_id AND tenant = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Report not found'; END IF;
    v_id := p_id;
  END IF;
  RETURN v_id;
END;
$function$;

REVOKE ALL ON FUNCTION marketing.email_template_save(uuid, uuid, text, text, text, jsonb, jsonb) FROM public, anon;
REVOKE ALL ON FUNCTION marketing.custom_report_save(uuid, uuid, text, jsonb, jsonb, jsonb, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION marketing.email_template_save(uuid, uuid, text, text, text, jsonb, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION marketing.custom_report_save(uuid, uuid, text, jsonb, jsonb, jsonb, text) TO authenticated;
