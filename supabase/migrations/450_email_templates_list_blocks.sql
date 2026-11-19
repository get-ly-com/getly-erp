-- The Email builder page reads t.blocks (and edits them), but email_templates_list did not return
-- blocks, so the page crashed as soon as one template existed. Return the whole template.
-- Applied to production 2026-11-17.
DROP FUNCTION IF EXISTS marketing.email_templates_list(uuid, text);
CREATE FUNCTION marketing.email_templates_list(p_tenant uuid, p_search text DEFAULT ''::text)
 RETURNS TABLE(id uuid, name text, subject text, preview_text text, blocks jsonb, settings jsonb, updated_at timestamp with time zone)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'You are not a member of this company' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
    SELECT t.id, t.name, t.subject, t.preview_text, coalesce(t.blocks, '[]'::jsonb), coalesce(t.settings, '{}'::jsonb), t.updated_at
      FROM marketing.email_templates t
     WHERE t.tenant = p_tenant
       AND (t.name ILIKE '%' || coalesce(p_search, '') || '%' OR coalesce(t.subject, '') ILIKE '%' || coalesce(p_search, '') || '%')
     ORDER BY t.updated_at DESC;
END;
$function$;
REVOKE ALL ON FUNCTION marketing.email_templates_list(uuid, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION marketing.email_templates_list(uuid, text) TO authenticated;
