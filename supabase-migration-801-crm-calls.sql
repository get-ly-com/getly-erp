-- 801: CRM call log. Each logged call keeps its direction, outcome and length, and writes a
-- finished 'call' activity so it shows on the contact / company timeline. A follow-up date adds
-- an open 'task' activity (the existing Activities list). Additive only.

CREATE TABLE IF NOT EXISTS crm.calls (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contact_id UUID REFERENCES crm.contacts(id) ON DELETE SET NULL,
  company_id UUID REFERENCES crm.companies(id) ON DELETE SET NULL,
  direction TEXT NOT NULL DEFAULT 'outgoing' CHECK (direction IN ('outgoing', 'incoming')),
  outcome TEXT NOT NULL DEFAULT 'connected' CHECK (outcome IN ('connected', 'voicemail', 'no_answer', 'busy', 'wrong_number')),
  phone TEXT,
  called_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  duration_seconds INT NOT NULL DEFAULT 0 CHECK (duration_seconds >= 0 AND duration_seconds <= 86400),
  notes TEXT,
  follow_up_on DATE,
  activity_id UUID REFERENCES crm.activities(id) ON DELETE SET NULL,
  task_id UUID REFERENCES crm.activities(id) ON DELETE SET NULL,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (contact_id IS NOT NULL OR company_id IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS crm_calls_tenant ON crm.calls (tenant_id, called_at DESC);
CREATE INDEX IF NOT EXISTS crm_calls_contact ON crm.calls (contact_id);
CREATE INDEX IF NOT EXISTS crm_calls_company ON crm.calls (company_id);

ALTER TABLE crm.calls ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON crm.calls FROM anon, authenticated;

CREATE OR REPLACE FUNCTION crm.calls_require(p_tenant UUID, p_write BOOLEAN)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()
      AND (NOT p_write OR role <> 'viewer')) THEN
    RAISE EXCEPTION 'You don''t have access to calls in this company' USING ERRCODE = '42501';
  END IF;
END $$;

-- Calls (newest first) with filters, plus the contacts and companies to pick from
CREATE OR REPLACE FUNCTION crm.list_calls(p_tenant UUID, p_filters JSONB DEFAULT '{}'::jsonb)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_dir TEXT := nullif(p_filters ->> 'direction', ''); v_out TEXT := nullif(p_filters ->> 'outcome', '');
  v_from DATE := nullif(p_filters ->> 'from', '')::date; v_to DATE := nullif(p_filters ->> 'to', '')::date;
  v_contact UUID := nullif(p_filters ->> 'contact_id', '')::uuid; v_company UUID := nullif(p_filters ->> 'company_id', '')::uuid;
  v_q TEXT := nullif(btrim(p_filters ->> 'q'), '');
BEGIN
  PERFORM crm.calls_require(p_tenant, false);
  RETURN jsonb_build_object(
    'can_write', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role <> 'viewer'),
    'calls', coalesce((SELECT jsonb_agg(to_jsonb(k) || jsonb_build_object('contact', ct.name, 'company', co.name,
        'task_done', t.done_at IS NOT NULL) ORDER BY k.called_at DESC)
      FROM (SELECT * FROM crm.calls c WHERE c.tenant_id = p_tenant
        AND (v_dir IS NULL OR c.direction = v_dir) AND (v_out IS NULL OR c.outcome = v_out)
        AND (v_from IS NULL OR c.called_at >= v_from) AND (v_to IS NULL OR c.called_at < v_to + 1)
        AND (v_contact IS NULL OR c.contact_id = v_contact) AND (v_company IS NULL OR c.company_id = v_company)
        ORDER BY c.called_at DESC LIMIT 500) k
      LEFT JOIN crm.contacts ct ON ct.id = k.contact_id LEFT JOIN crm.companies co ON co.id = k.company_id
      LEFT JOIN crm.activities t ON t.id = k.task_id
      WHERE v_q IS NULL OR ct.name ILIKE '%' || v_q || '%' OR co.name ILIKE '%' || v_q || '%' OR k.notes ILIKE '%' || v_q || '%' OR k.phone ILIKE '%' || v_q || '%'), '[]'::jsonb),
    'contacts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', ct.id, 'name', ct.name, 'phone', ct.phone, 'company_id', ct.company_id) ORDER BY ct.name)
      FROM (SELECT * FROM crm.contacts WHERE tenant_id = p_tenant ORDER BY name LIMIT 2000) ct), '[]'::jsonb),
    'companies', coalesce((SELECT jsonb_agg(jsonb_build_object('id', co.id, 'name', co.name, 'phone', co.phone) ORDER BY co.name)
      FROM (SELECT * FROM crm.companies WHERE tenant_id = p_tenant ORDER BY name LIMIT 2000) co), '[]'::jsonb)
  );
END $$;

CREATE OR REPLACE FUNCTION crm.log_call(p_tenant UUID, p_call JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_contact UUID := nullif(p_call ->> 'contact_id', '')::uuid; v_company UUID := nullif(p_call ->> 'company_id', '')::uuid;
  v_dir TEXT := coalesce(nullif(p_call ->> 'direction', ''), 'outgoing'); v_out TEXT := coalesce(nullif(p_call ->> 'outcome', ''), 'connected');
  v_secs INT := coalesce(nullif(p_call ->> 'duration_seconds', '')::int, 0);
  v_at TIMESTAMPTZ := coalesce(nullif(p_call ->> 'called_at', '')::timestamptz, now());
  v_follow DATE := nullif(p_call ->> 'follow_up_on', '')::date;
  v_notes TEXT := left(nullif(btrim(p_call ->> 'notes'), ''), 5000); v_phone TEXT := left(nullif(btrim(p_call ->> 'phone'), ''), 40);
  v_name TEXT; v_subject TEXT; v_act UUID; v_task UUID; v_id UUID;
BEGIN
  PERFORM crm.calls_require(p_tenant, true);
  IF v_contact IS NULL AND v_company IS NULL THEN RAISE EXCEPTION 'Choose who the call was with'; END IF;
  IF v_contact IS NOT NULL AND NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = v_contact AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Contact not found'; END IF;
  IF v_company IS NOT NULL AND NOT EXISTS (SELECT 1 FROM crm.companies WHERE id = v_company AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Company not found'; END IF;
  IF v_dir NOT IN ('outgoing', 'incoming') THEN RAISE EXCEPTION 'Choose incoming or outgoing'; END IF;
  IF v_out NOT IN ('connected', 'voicemail', 'no_answer', 'busy', 'wrong_number') THEN RAISE EXCEPTION 'Choose how the call went'; END IF;
  IF v_secs < 0 OR v_secs > 86400 THEN RAISE EXCEPTION 'Enter a call length under 24 hours'; END IF;
  IF v_at > now() + interval '1 day' THEN RAISE EXCEPTION 'The call time is in the future'; END IF;
  IF v_contact IS NOT NULL AND v_company IS NULL THEN SELECT company_id INTO v_company FROM crm.contacts WHERE id = v_contact; END IF;
  SELECT coalesce((SELECT name FROM crm.contacts WHERE id = v_contact), (SELECT name FROM crm.companies WHERE id = v_company)) INTO v_name;

  v_subject := (CASE v_dir WHEN 'incoming' THEN 'Call from ' ELSE 'Call to ' END) || v_name || ' – '
    || (CASE v_out WHEN 'connected' THEN 'talked' WHEN 'voicemail' THEN 'left a voicemail' WHEN 'no_answer' THEN 'no answer'
        WHEN 'busy' THEN 'line busy' ELSE 'wrong number' END)
    || (CASE WHEN v_secs > 0 THEN ' (' || greatest(1, round(v_secs / 60.0))::int || ' min)' ELSE '' END);
  INSERT INTO crm.activities (tenant_id, kind, subject, body, done_at, contact_id, company_id, owner_id, created_by)
    VALUES (p_tenant, 'call', v_subject, v_notes, v_at::timestamp, v_contact, v_company, auth.uid(), auth.uid()) RETURNING id INTO v_act;
  IF v_follow IS NOT NULL THEN
    INSERT INTO crm.activities (tenant_id, kind, subject, body, due_on, contact_id, company_id, owner_id, created_by)
      VALUES (p_tenant, 'task', 'Follow up with ' || v_name, v_notes, v_follow, v_contact, v_company, auth.uid(), auth.uid()) RETURNING id INTO v_task;
  END IF;
  INSERT INTO crm.calls (tenant_id, contact_id, company_id, direction, outcome, phone, called_at, duration_seconds, notes, follow_up_on, activity_id, task_id, created_by)
    VALUES (p_tenant, v_contact, v_company, v_dir, v_out, v_phone, v_at, v_secs, v_notes, v_follow, v_act, v_task, auth.uid()) RETURNING id INTO v_id;
  RETURN v_id;
END $$;

REVOKE ALL ON FUNCTION crm.calls_require(UUID, BOOLEAN), crm.list_calls(UUID, JSONB), crm.log_call(UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION crm.list_calls(UUID, JSONB), crm.log_call(UUID, JSONB) TO authenticated;
