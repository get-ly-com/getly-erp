-- 8741: personalised sequences + one-step outreach from Discovery.
--
-- 1. crm.sequence_fill learns {{opener}} and {{signal}}. They come from the Discovery
--    prospect the contact was found through (discovery.contacts.crm_contact_id ->
--    prospect). Contacts not from Discovery get an empty string, so a template that
--    uses them still reads cleanly.
-- 2. discovery.auto_outreach(tenant, sequence, min_score) takes every prospect that
--    fits (score >= min), has a work email on file and is not yet in a sequence,
--    makes the person record from that email, and enrolls it through
--    prospect_to_sequence (so the 8740 safety checks still apply). Emails still wait
--    in the CRM outbox for a person to send.

CREATE OR REPLACE FUNCTION crm.sequence_fill(p_text text, p_contact uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE c RECORD; deal_title TEXT; v_opener TEXT; v_signal TEXT; out TEXT := coalesce(p_text, '');
BEGIN
  SELECT ct.name, co.name AS company INTO c FROM crm.contacts ct LEFT JOIN crm.companies co ON co.id = ct.company_id WHERE ct.id = p_contact;
  SELECT d.title INTO deal_title FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
    WHERE d.contact_id = p_contact AND s.kind = 'open' ORDER BY d.updated_at DESC LIMIT 1;
  IF out ~ '\{\{\s*(opener|signal)\s*\}\}' THEN
    SELECT p.opener, p.signal INTO v_opener, v_signal
      FROM discovery.contacts dc JOIN discovery.prospects p ON p.id = dc.prospect_id
     WHERE dc.crm_contact_id = p_contact ORDER BY p.score DESC NULLS LAST, p.created_at DESC LIMIT 1;
  END IF;
  out := regexp_replace(out, '\{\{\s*first_name\s*\}\}', coalesce(split_part(btrim(c.name), ' ', 1), ''), 'g');
  out := regexp_replace(out, '\{\{\s*name\s*\}\}', coalesce(c.name, ''), 'g');
  out := regexp_replace(out, '\{\{\s*company\s*\}\}', coalesce(c.company, ''), 'g');
  out := regexp_replace(out, '\{\{\s*deal\s*\}\}', coalesce(deal_title, ''), 'g');
  -- the AI opener often starts with its own "Hi," - drop it, the template has the greeting
  out := regexp_replace(out, '\{\{\s*opener\s*\}\}', coalesce(regexp_replace(btrim(v_opener), '^(hi|hello|hey)[^,]{0,30},\s*', '', 'i'), ''), 'g');
  out := regexp_replace(out, '\{\{\s*signal\s*\}\}', coalesce(btrim(v_signal), ''), 'g');
  RETURN out;
END $function$;

CREATE OR REPLACE FUNCTION discovery.auto_outreach(p_tenant UUID, p_sequence UUID, p_min_score INT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  p RECORD; r JSON; v_min INT; v_domain TEXT;
  added INT := 0; companies INT := 0; skipped JSONB := '[]';
BEGIN
  PERFORM discovery.require_writer(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM crm.sequences WHERE id = p_sequence AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Sequence not found'; END IF;
  SELECT coalesce(p_min_score, (SELECT min_score FROM discovery.profiles WHERE tenant_id = p_tenant), 60) INTO v_min;

  FOR p IN
    SELECT x.* FROM discovery.prospects x
     WHERE x.tenant_id = p_tenant AND x.status <> 'dismissed' AND coalesce(x.score, 0) >= v_min
       AND coalesce(btrim(x.contact_email), '') <> ''
       AND NOT EXISTS (
         SELECT 1 FROM discovery.contacts dc JOIN crm.sequence_enrollments en ON en.contact_id = dc.crm_contact_id
          WHERE dc.tenant_id = p_tenant AND dc.prospect_id = x.id AND en.sequence_id = p_sequence)
     ORDER BY x.score DESC NULLS LAST LIMIT 50
  LOOP
    v_domain := coalesce(p.domain, discovery.clean_domain(p.website), lower(split_part(p.contact_email, '@', 2)));
    IF NOT EXISTS (SELECT 1 FROM discovery.contacts dc WHERE dc.tenant_id = p_tenant AND lower(dc.email) = lower(btrim(p.contact_email))) THEN
      INSERT INTO discovery.contacts (tenant_id, prospect_id, domain, company, name, email, source, created_by)
      VALUES (p_tenant, p.id, v_domain, p.company, p.company, lower(btrim(p.contact_email)), 'website', auth.uid());
    END IF;
    BEGIN
      r := discovery.prospect_to_sequence(p_tenant, p.id, p_sequence);
      added := added + coalesce((r->>'added')::int, 0);
      IF coalesce((r->>'added')::int, 0) > 0 THEN
        companies := companies + 1;
        UPDATE discovery.prospects SET status = 'added', decided_by = coalesce(decided_by, auth.uid()), decided_at = coalesce(decided_at, now())
         WHERE id = p.id AND status <> 'added';
      END IF;
      skipped := skipped || coalesce((r->'skipped')::jsonb, '[]'::jsonb);
    EXCEPTION WHEN others THEN
      skipped := skipped || jsonb_build_object('name', p.company, 'reason', SQLERRM);
    END;
  END LOOP;

  RETURN json_build_object('companies', companies, 'added', added, 'min_score', v_min, 'skipped', skipped);
END;
$$;

REVOKE ALL ON FUNCTION discovery.auto_outreach(UUID, UUID, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION discovery.auto_outreach(UUID, UUID, INT) TO authenticated;
