-- 803: Custom fields for customers, suppliers, items and employees (/saas/setup/fields).
-- An owner or admin defines a field (label, type: text / number / date / yes-no / choice, required, choices) for
-- one kind of record. The field shows on that record's create and edit form (components/RecordCustomFields.tsx)
-- and each value is kept in core.record_field_values (entity, record_id, field_id, value), scoped to the company.
-- CRM leads, contacts, companies and deals keep their existing custom fields (crm.custom_fields, values in the
-- record's "custom" column); the same setup screen manages those too, so there is one place for custom fields.
-- Fields are archived, not deleted, so no value is ever lost. Additive only.
-- Note: the number 803 is shared with supabase-migration-803-sanctions-kyc-screening.sql (different objects).

CREATE TABLE IF NOT EXISTS core.record_fields (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  entity TEXT NOT NULL CHECK (entity IN ('customer', 'vendor', 'item', 'employee')),
  label TEXT NOT NULL CHECK (length(label) BETWEEN 1 AND 80),
  kind TEXT NOT NULL CHECK (kind IN ('text', 'number', 'date', 'yes_no', 'choice')),
  choices JSONB NOT NULL DEFAULT '[]'::jsonb,
  required BOOLEAN NOT NULL DEFAULT false,
  help TEXT,
  position INT NOT NULL DEFAULT 0,
  archived BOOLEAN NOT NULL DEFAULT false,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS record_fields_tenant ON core.record_fields (tenant_id, entity, position);
CREATE UNIQUE INDEX IF NOT EXISTS record_fields_label ON core.record_fields (tenant_id, entity, lower(label)) WHERE NOT archived;

CREATE TABLE IF NOT EXISTS core.record_field_values (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  entity TEXT NOT NULL,
  record_id TEXT NOT NULL,
  field_id UUID NOT NULL REFERENCES core.record_fields(id) ON DELETE CASCADE,
  value TEXT NOT NULL,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, entity, record_id, field_id)
);
CREATE INDEX IF NOT EXISTS record_field_values_field ON core.record_field_values (field_id);

ALTER TABLE core.record_fields ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.record_field_values ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON core.record_fields, core.record_field_values FROM anon, authenticated;

CREATE OR REPLACE FUNCTION core.record_fields_role(p_tenant UUID)
RETURNS TEXT LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v TEXT;
BEGIN
  SELECT role INTO v FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v IS NULL THEN RAISE EXCEPTION 'Not found' USING ERRCODE = '42501'; END IF;
  RETURN v;
END $$;

-- Fields for one kind of record (or all when p_entity is null). Archived ones only when asked.
CREATE OR REPLACE FUNCTION core.record_fields_list(p_tenant UUID, p_entity TEXT DEFAULT NULL, p_archived BOOLEAN DEFAULT false)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v TEXT;
BEGIN
  v := core.record_fields_role(p_tenant);
  RETURN jsonb_build_object('can_manage', v IN ('owner', 'admin'), 'fields', coalesce((SELECT jsonb_agg(jsonb_build_object(
      'id', f.id, 'entity', f.entity, 'label', f.label, 'kind', f.kind, 'choices', f.choices, 'required', f.required, 'help', f.help,
      'position', f.position, 'archived', f.archived,
      'used', (SELECT count(*) FROM core.record_field_values x WHERE x.field_id = f.id)) ORDER BY f.entity, f.position, f.created_at)
    FROM core.record_fields f WHERE f.tenant_id = p_tenant AND (p_entity IS NULL OR f.entity = p_entity) AND (p_archived OR NOT f.archived)), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION core.record_field_save(p_tenant UUID, p_field JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_field ->> 'id', '')::uuid; v_entity TEXT := p_field ->> 'entity'; v_kind TEXT := p_field ->> 'kind';
  v_label TEXT := nullif(left(btrim(p_field ->> 'label'), 80), ''); v_choices JSONB := '[]'::jsonb; f core.record_fields;
BEGIN
  IF core.record_fields_role(p_tenant) NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can change custom fields' USING ERRCODE = '42501'; END IF;
  IF v_label IS NULL THEN RAISE EXCEPTION 'Give the field a name'; END IF;
  IF v_id IS NOT NULL THEN
    SELECT * INTO f FROM core.record_fields WHERE id = v_id AND tenant_id = p_tenant;
    IF f.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
    v_entity := f.entity;  -- a field stays on the records it was made for
    v_kind := coalesce(v_kind, f.kind);
    IF v_kind <> f.kind AND EXISTS (SELECT 1 FROM core.record_field_values WHERE field_id = f.id) THEN
      RAISE EXCEPTION 'This field already has values, so its type can''t change. Add a new field instead.';
    END IF;
  END IF;
  IF v_entity IS NULL OR v_entity NOT IN ('customer', 'vendor', 'item', 'employee') THEN RAISE EXCEPTION 'Choose which records the field is for'; END IF;
  IF v_kind IS NULL OR v_kind NOT IN ('text', 'number', 'date', 'yes_no', 'choice') THEN RAISE EXCEPTION 'Choose the type of field'; END IF;
  IF v_kind = 'choice' THEN
    SELECT coalesce(jsonb_agg(DISTINCT c), '[]'::jsonb) INTO v_choices
    FROM (SELECT left(btrim(x), 80) c FROM jsonb_array_elements_text(coalesce(p_field -> 'choices', '[]'::jsonb)) x) z WHERE c <> '';
    IF jsonb_array_length(v_choices) = 0 THEN RAISE EXCEPTION 'Add at least one choice'; END IF;
    IF jsonb_array_length(v_choices) > 100 THEN RAISE EXCEPTION 'Use 100 choices or fewer'; END IF;
  END IF;
  IF EXISTS (SELECT 1 FROM core.record_fields WHERE tenant_id = p_tenant AND entity = v_entity AND lower(label) = lower(v_label) AND NOT archived AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'There is already a field with that name';
  END IF;
  IF v_id IS NULL THEN
    IF (SELECT count(*) FROM core.record_fields WHERE tenant_id = p_tenant AND entity = v_entity) >= 50 THEN RAISE EXCEPTION 'Use 50 fields or fewer for each kind of record'; END IF;
    INSERT INTO core.record_fields (tenant_id, entity, label, kind, created_by, position)
    VALUES (p_tenant, v_entity, v_label, v_kind, auth.uid(), coalesce((SELECT max(position) + 1 FROM core.record_fields WHERE tenant_id = p_tenant AND entity = v_entity), 0))
    RETURNING id INTO v_id;
  END IF;
  UPDATE core.record_fields SET label = v_label, kind = v_kind, choices = v_choices,
    required = coalesce(nullif(p_field ->> 'required', '')::boolean, false),
    help = nullif(left(btrim(p_field ->> 'help'), 200), ''),
    position = coalesce(nullif(p_field ->> 'position', '')::int, position), updated_at = now()
  WHERE id = v_id;
  RETURN v_id;
END $$;

-- Hide a field from forms (its values are kept) or bring it back
CREATE OR REPLACE FUNCTION core.record_field_archive(p_tenant UUID, p_field UUID, p_archived BOOLEAN DEFAULT true)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF core.record_fields_role(p_tenant) NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can change custom fields' USING ERRCODE = '42501'; END IF;
  UPDATE core.record_fields SET archived = p_archived, updated_at = now() WHERE id = p_field AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

-- The values on one record, as { field_id: value }
CREATE OR REPLACE FUNCTION core.record_field_values_get(p_tenant UUID, p_entity TEXT, p_record TEXT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM core.record_fields_role(p_tenant);
  RETURN coalesce((SELECT jsonb_object_agg(v.field_id::text, v.value) FROM core.record_field_values v
    WHERE v.tenant_id = p_tenant AND v.entity = p_entity AND v.record_id = p_record), '{}'::jsonb);
END $$;

-- Saves the values on one record. Blank removes a value. Checks type, choices and required fields.
CREATE OR REPLACE FUNCTION core.record_field_values_save(p_tenant UUID, p_entity TEXT, p_record TEXT, p_values JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE f RECORD; v TEXT;
BEGIN
  IF core.record_fields_role(p_tenant) = 'viewer' THEN RAISE EXCEPTION 'Your role can view records but not change them' USING ERRCODE = '42501'; END IF;
  IF p_record IS NULL OR btrim(p_record) = '' OR length(p_record) > 100 THEN RAISE EXCEPTION 'Save the record first'; END IF;
  FOR f IN SELECT * FROM core.record_fields WHERE tenant_id = p_tenant AND entity = p_entity AND NOT archived LOOP
    IF NOT (coalesce(p_values, '{}'::jsonb) ? f.id::text) THEN
      IF f.required AND NOT EXISTS (SELECT 1 FROM core.record_field_values WHERE tenant_id = p_tenant AND entity = p_entity AND record_id = p_record AND field_id = f.id) THEN
        RAISE EXCEPTION 'Fill in %', f.label;
      END IF;
      CONTINUE;
    END IF;
    v := nullif(btrim(coalesce(p_values ->> f.id::text, '')), '');
    IF f.kind = 'yes_no' AND v IS NOT NULL THEN
      v := CASE WHEN lower(v) IN ('true', 'yes', '1') THEN 'true' WHEN lower(v) IN ('false', 'no', '0') THEN 'false' ELSE NULL END;
      IF v IS NULL THEN RAISE EXCEPTION '% must be yes or no', f.label; END IF;
    END IF;
    IF v IS NULL THEN
      IF f.required THEN RAISE EXCEPTION 'Fill in %', f.label; END IF;
      DELETE FROM core.record_field_values WHERE tenant_id = p_tenant AND entity = p_entity AND record_id = p_record AND field_id = f.id;
      CONTINUE;
    END IF;
    IF f.kind = 'number' AND v !~ '^-?[0-9]+(\.[0-9]+)?$' THEN RAISE EXCEPTION '% must be a number', f.label; END IF;
    IF f.kind = 'date' AND v !~ '^\d{4}-\d{2}-\d{2}$' THEN RAISE EXCEPTION '% must be a date', f.label; END IF;
    IF f.kind = 'choice' AND NOT (f.choices ? v) THEN RAISE EXCEPTION 'Pick one of the choices for %', f.label; END IF;
    INSERT INTO core.record_field_values (tenant_id, entity, record_id, field_id, value, updated_by)
    VALUES (p_tenant, p_entity, p_record, f.id, left(v, 2000), auth.uid())
    ON CONFLICT (tenant_id, entity, record_id, field_id) DO UPDATE SET value = excluded.value, updated_by = excluded.updated_by, updated_at = now();
  END LOOP;
END $$;

REVOKE ALL ON FUNCTION core.record_fields_role(UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION core.record_fields_list(UUID, TEXT, BOOLEAN), core.record_field_save(UUID, JSONB), core.record_field_archive(UUID, UUID, BOOLEAN),
  core.record_field_values_get(UUID, TEXT, TEXT), core.record_field_values_save(UUID, TEXT, TEXT, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.record_fields_list(UUID, TEXT, BOOLEAN), core.record_field_save(UUID, JSONB), core.record_field_archive(UUID, UUID, BOOLEAN),
  core.record_field_values_get(UUID, TEXT, TEXT), core.record_field_values_save(UUID, TEXT, TEXT, JSONB) TO authenticated;
