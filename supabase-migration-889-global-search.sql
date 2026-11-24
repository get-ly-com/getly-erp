-- 889: global search (Ctrl+K) covers employees, suppliers, bills, purchase orders, projects and documents
--
-- core.search_records(p_tenant, p_q) -> [{kind, id, title, hint, link}]
-- Each source applies the same rule as the table's row level security, so the palette never lists a record the
-- person can't open:
--   employees        member of the company and access.gate('hr.view') <> 'deny'          (hr.employees RLS)
--   suppliers        member and access.gate('accounting.view') <> 'deny'                 (accounting.vendors RLS)
--   bills, POs       member and access.gate('accounting.view') <> 'deny'                 (accounting.bills / purchase_orders RLS)
--   projects         member and access.gate('projects.view') <> 'deny'                   (projects.projects RLS)
--   documents        docs.can_see_document(...) and access.gate('docs.view') <> 'deny', not deleted (docs.documents RLS)
-- A source that fails is left out; the rest still come back.

CREATE OR REPLACE FUNCTION core.search_records(p_tenant uuid, p_q text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  q text := lower(btrim(coalesce(p_q, '')));
  out jsonb := '[]'::jsonb;
  part jsonb;
BEGIN
  PERFORM core.today_require_member(p_tenant);
  IF length(q) < 2 THEN RETURN out; END IF;
  q := left(q, 100);

  IF access.gate(p_tenant, 'hr.view') <> 'deny' THEN
    BEGIN
      SELECT coalesce(jsonb_agg(x), '[]'::jsonb) INTO part FROM (
        SELECT jsonb_build_object('kind', 'employee', 'id', e.id,
          'title', btrim(e.first_name || ' ' || coalesce(e.last_name, '')),
          'hint', 'Employee' || coalesce(' · ' || nullif(e.job_title, ''), '') || CASE WHEN e.end_date < current_date THEN ' · left' ELSE '' END,
          'link', '/saas/hr/employee/' || e.id) AS x
        FROM hr.employees e
        WHERE e.tenant_id = p_tenant
          AND (position(q IN lower(btrim(e.first_name || ' ' || coalesce(e.last_name, '')))) > 0
            OR position(q IN lower(coalesce(e.email, ''))) > 0
            OR position(q IN coalesce(e.employee_number::text, '')) > 0
            OR position(q IN lower(coalesce(e.job_title, ''))) > 0)
        ORDER BY (e.end_date IS NOT NULL AND e.end_date < current_date), position(q IN lower(e.first_name || ' ' || coalesce(e.last_name, ''))) = 0, e.first_name
        LIMIT 4) s;
      out := out || part;
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
  END IF;

  IF access.gate(p_tenant, 'accounting.view') <> 'deny' THEN
    BEGIN
      SELECT coalesce(jsonb_agg(x), '[]'::jsonb) INTO part FROM (
        SELECT jsonb_build_object('kind', 'supplier', 'id', v.id, 'title', v.name,
          'hint', 'Supplier' || coalesce(' · ' || nullif(v.email, ''), '') || CASE WHEN v.is_active IS FALSE THEN ' · inactive' ELSE '' END,
          'link', '/saas/accounting/vendors') AS x
        FROM accounting.vendors v
        WHERE v.tenant_id = p_tenant
          AND (position(q IN lower(v.name)) > 0 OR position(q IN lower(coalesce(v.email, ''))) > 0
            OR position(q IN lower(coalesce(v.tax_number, ''))) > 0 OR position(q IN lower(coalesce(v.phone, ''))) > 0)
        ORDER BY v.is_active IS FALSE, position(q IN lower(v.name)) = 0, v.name
        LIMIT 3) s;
      out := out || part;
    EXCEPTION WHEN OTHERS THEN NULL;
    END;

    BEGIN
      SELECT coalesce(jsonb_agg(x), '[]'::jsonb) INTO part FROM (
        SELECT jsonb_build_object('kind', 'bill', 'id', b.id,
          'title', coalesce(nullif(b.bill_number, ''), nullif(b.vendor_ref, ''), 'Bill') || coalesce(' · ' || v.name, ''),
          'hint', 'Bill · ' || b.status, 'amount', b.amount, 'currency', b.currency,
          'link', '/saas/accounting/bills') AS x
        FROM accounting.bills b LEFT JOIN accounting.vendors v ON v.id = b.vendor_id
        WHERE b.tenant_id = p_tenant
          AND (position(q IN lower(coalesce(b.bill_number, ''))) > 0 OR position(q IN lower(coalesce(b.vendor_ref, ''))) > 0
            OR position(q IN lower(coalesce(v.name, ''))) > 0)
        ORDER BY b.bill_date DESC NULLS LAST, b.created_at DESC
        LIMIT 3) s;
      out := out || part;
    EXCEPTION WHEN OTHERS THEN NULL;
    END;

    BEGIN
      SELECT coalesce(jsonb_agg(x), '[]'::jsonb) INTO part FROM (
        SELECT jsonb_build_object('kind', 'purchase_order', 'id', o.id,
          'title', coalesce(nullif(o.po_number, ''), 'Purchase order') || coalesce(' · ' || v.name, ''),
          'hint', 'Purchase order · ' || o.status, 'amount', o.amount, 'currency', o.currency,
          'link', '/saas/accounting/purchase-orders') AS x
        FROM accounting.purchase_orders o LEFT JOIN accounting.vendors v ON v.id = o.vendor_id
        WHERE o.tenant_id = p_tenant
          AND (position(q IN lower(coalesce(o.po_number, ''))) > 0 OR position(q IN lower(coalesce(v.name, ''))) > 0)
        ORDER BY o.order_date DESC NULLS LAST, o.created_at DESC
        LIMIT 3) s;
      out := out || part;
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
  END IF;

  IF access.gate(p_tenant, 'projects.view') <> 'deny' THEN
    BEGIN
      SELECT coalesce(jsonb_agg(x), '[]'::jsonb) INTO part FROM (
        SELECT jsonb_build_object('kind', 'project', 'id', p.id, 'title', p.name,
          'hint', 'Project' || coalesce(' · ' || nullif(p.number, ''), '') || coalesce(' · ' || replace(p.status, '_', ' '), ''),
          'link', '/saas/projects/' || p.id) AS x
        FROM projects.projects p
        WHERE p.tenant_id = p_tenant
          AND (position(q IN lower(p.name)) > 0 OR position(q IN lower(coalesce(p.number, ''))) > 0)
        ORDER BY p.done_at IS NOT NULL, position(q IN lower(p.name)) = 0, p.updated_at DESC NULLS LAST
        LIMIT 3) s;
      out := out || part;
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
  END IF;

  IF access.gate(p_tenant, 'docs.view') <> 'deny' THEN
    BEGIN
      SELECT coalesce(jsonb_agg(x), '[]'::jsonb) INTO part FROM (
        SELECT jsonb_build_object('kind', 'document', 'id', d.id, 'title', d.name,
          'hint', 'Document' || CASE WHEN d.version > 1 THEN ' · version ' || d.version ELSE '' END,
          'link', '/saas/docs?doc=' || d.id) AS x
        FROM docs.documents d
        WHERE d.tenant_id = p_tenant AND d.deleted_at IS NULL
          AND (position(q IN lower(d.name)) > 0 OR EXISTS (SELECT 1 FROM unnest(coalesce(d.tags, '{}'::text[])) tag WHERE lower(tag) = q))
          AND docs.can_see_document(d.tenant_id, d.workspace_id, d.roles, d.created_by)
        ORDER BY position(q IN lower(d.name)) = 0, d.updated_at DESC NULLS LAST
        LIMIT 3) s;
      out := out || part;
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
  END IF;

  RETURN out;
END $$;

REVOKE ALL ON FUNCTION core.search_records(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.search_records(uuid, text) TO authenticated;
