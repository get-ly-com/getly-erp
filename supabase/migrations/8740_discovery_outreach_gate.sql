-- 8740: safety gate in front of Discovery -> sequence outreach.
-- prospect_to_sequence (151) already enrolls found people in a CRM sequence, and
-- crm.enroll_in_sequence already skips unsubscribed/bounced addresses. Before anyone
-- found by Discovery reaches a sequence we now also skip:
--   * emails the checker marked invalid
--   * personal mailboxes (gmail, outlook ...) - cold B2B outreach only to work addresses
--   * people at a company where anyone has unsubscribed (company-level opt-out)
-- Skipped people come back with a reason, merged with the enroll result.

CREATE OR REPLACE FUNCTION discovery.is_personal_mailbox(p_email TEXT)
RETURNS BOOLEAN LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT lower(split_part(coalesce(p_email, ''), '@', 2)) = ANY (ARRAY[
    'gmail.com','googlemail.com','outlook.com','hotmail.com','hotmail.co.uk','live.com','live.co.uk',
    'msn.com','yahoo.com','yahoo.co.uk','ymail.com','icloud.com','me.com','mac.com','aol.com',
    'proton.me','protonmail.com','gmx.com','gmx.de','mail.com','zoho.com','yandex.com','btinternet.com'])
$$;

CREATE OR REPLACE FUNCTION discovery.prospect_to_sequence(p_tenant UUID, p_prospect UUID, p_sequence UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  p discovery.prospects;
  c RECORD;
  ok UUID[] := '{}';
  skipped JSONB := '[]';
  why TEXT;
  crm_ids UUID[];
  r JSONB;
BEGIN
  PERFORM discovery.require_writer(p_tenant);
  SELECT * INTO p FROM discovery.prospects WHERE id = p_prospect AND tenant_id = p_tenant;
  IF p.id IS NULL THEN RAISE EXCEPTION 'Prospect not found'; END IF;

  FOR c IN SELECT x.id, x.name, x.email, x.verify_status, x.domain FROM discovery.contacts x
    WHERE x.tenant_id = p_tenant
      AND (x.prospect_id = p.id OR x.domain = coalesce(p.domain, discovery.clean_domain(p.website)))
    LIMIT 100
  LOOP
    why := NULL;
    IF coalesce(btrim(c.email), '') = '' THEN why := 'no email address';
    ELSIF c.verify_status = 'invalid' THEN why := 'email checked and not deliverable';
    ELSIF discovery.is_personal_mailbox(c.email) THEN why := 'personal mailbox, not a work address';
    ELSIF EXISTS (SELECT 1 FROM marketing.consents mc WHERE mc.tenant_id = p_tenant AND mc.channel = 'email'
        AND mc.status IN ('unsubscribed', 'bounced')
        AND lower(split_part(btrim(mc.address), '@', 2)) = lower(coalesce(c.domain, split_part(c.email, '@', 2)))) THEN
      why := 'someone at this company opted out';
    END IF;
    IF why IS NULL THEN ok := ok || c.id;
    ELSE skipped := skipped || jsonb_build_object('name', coalesce(c.name, c.email), 'reason', why);
    END IF;
  END LOOP;

  IF cardinality(ok) = 0 THEN
    IF jsonb_array_length(skipped) = 0 THEN
      RAISE EXCEPTION 'Find people at this company first, then add them to a sequence';
    END IF;
    RETURN json_build_object('added', 0, 'skipped', skipped);
  END IF;

  PERFORM discovery.contacts_to_crm(p_tenant, ok);
  SELECT array_agg(DISTINCT x.crm_contact_id) INTO crm_ids FROM discovery.contacts x
    WHERE x.id = ANY (ok) AND x.crm_contact_id IS NOT NULL;
  r := crm.enroll_in_sequence(p_tenant, p_sequence, coalesce(crm_ids, '{}'))::jsonb;
  RETURN json_build_object('added', coalesce((r->>'added')::int, 0),
    'skipped', skipped || coalesce(r->'skipped', '[]'::jsonb));
END;
$$;

REVOKE ALL ON FUNCTION discovery.prospect_to_sequence(UUID, UUID, UUID), discovery.is_personal_mailbox(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION discovery.prospect_to_sequence(UUID, UUID, UUID) TO authenticated;
