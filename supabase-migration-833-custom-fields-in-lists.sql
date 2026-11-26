-- 833: Custom fields as list columns (/saas/setup/fields "Show in list").
-- An owner or admin ticks "Show in list" on a field; the customer, supplier, item and employee lists then show it as
-- a column. Each list loads every shown value in one call (core.record_field_list_values) for the rows on screen.
-- Additive only: one new column (default false, so nothing changes until someone ticks it) and two new functions;
-- core.record_fields_list is replaced only to also return show_in_list.

ALTER TABLE core.record_fields ADD COLUMN IF NOT EXISTS show_in_list BOOLEAN NOT NULL DEFAULT false;

CREATE OR REPLACE FUNCTION core.record_fields_list(p_tenant UUID, p_entity TEXT DEFAULT NULL, p_archived BOOLEAN DEFAULT false)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v TEXT;
BEGIN
  v := core.record_fields_role(p_tenant);
  RETURN jsonb_build_object('can_manage', v IN ('owner', 'admin'), 'fields', coalesce((SELECT jsonb_agg(jsonb_build_object(
      'id', f.id, 'entity', f.entity, 'label', f.label, 'kind', f.kind, 'choices', f.choices, 'required', f.required, 'help', f.help,
      'position', f.position, 'archived', f.archived, 'show_in_list', f.show_in_list,
      'used', (SELECT count(*) FROM core.record_field_values x WHERE x.field_id = f.id)) ORDER BY f.entity, f.position, f.created_at)
    FROM core.record_fields f WHERE f.tenant_id = p_tenant AND (p_entity IS NULL OR f.entity = p_entity) AND (p_archived OR NOT f.archived)), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION core.record_field_show_in_list(p_tenant UUID, p_field UUID, p_show BOOLEAN)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF core.record_fields_role(p_tenant) NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can change custom fields' USING ERRCODE = '42501'; END IF;
  UPDATE core.record_fields SET show_in_list = coalesce(p_show, false), updated_at = now() WHERE id = p_field AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

-- The list columns for one kind of record and their values for many records at once (up to 2,000 ids):
-- { fields: [{ id, label, kind }], values: { record_id: { field_id: value } } }
CREATE OR REPLACE FUNCTION core.record_field_list_values(p_tenant UUID, p_entity TEXT, p_records TEXT[])
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_fields JSONB;
BEGIN
  PERFORM core.record_fields_role(p_tenant);
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'label', f.label, 'kind', f.kind) ORDER BY f.position, f.created_at), '[]'::jsonb) INTO v_fields
  FROM core.record_fields f WHERE f.tenant_id = p_tenant AND f.entity = p_entity AND f.show_in_list AND NOT f.archived;
  IF jsonb_array_length(v_fields) = 0 OR p_records IS NULL OR cardinality(p_records) = 0 THEN
    RETURN jsonb_build_object('fields', v_fields, 'values', '{}'::jsonb);
  END IF;
  RETURN jsonb_build_object('fields', v_fields, 'values', coalesce((
    SELECT jsonb_object_agg(r.record_id, r.vals) FROM (
      SELECT v.record_id, jsonb_object_agg(v.field_id::text, v.value) vals
      FROM core.record_field_values v JOIN core.record_fields f ON f.id = v.field_id
      WHERE v.tenant_id = p_tenant AND v.entity = p_entity AND f.show_in_list AND NOT f.archived
        AND v.record_id = ANY (p_records[1:2000])
      GROUP BY v.record_id) r), '{}'::jsonb));
END $$;

REVOKE ALL ON FUNCTION core.record_field_show_in_list(UUID, UUID, BOOLEAN), core.record_field_list_values(UUID, TEXT, TEXT[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.record_field_show_in_list(UUID, UUID, BOOLEAN), core.record_field_list_values(UUID, TEXT, TEXT[]) TO authenticated;
