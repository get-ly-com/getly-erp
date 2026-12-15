-- 5302 Snap & Post (wave 1, pain: "data entry eats my evenings")
-- The bill inbox (107) already reads photos and PDFs. What was missing: a "ready to post" lane so the owner does
-- not open every bill. A capture is ready when it has been read, the vendor is confirmed or a strong match,
-- there is no duplicate warning, there are no review notes, there is a total, and the reader matched an
-- expense account. The page then posts each through the normal POST /bills route
-- (approvals and PO match still run) and links it with bill_capture_link_bill.

CREATE OR REPLACE FUNCTION accounting.bill_capture_ready(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'items', (SELECT coalesce(jsonb_agg(jsonb_build_object(
        'id', c.id, 'file_name', c.file_name, 'vendor_id', c.vendor_id, 'vendor_name', v.name,
        'bill_number', c.fields->>'bill_number', 'bill_date', c.fields->>'bill_date', 'due_date', c.fields->>'due_date',
        'currency', c.fields->>'currency', 'total', accounting.bill_capture_num(c.fields->'total'),
        'account_id', c.account_id, 'po_id', c.po_id, 'fields', c.fields)
        ORDER BY c.created_at), '[]')
      FROM accounting.bill_captures c
      JOIN accounting.vendors v ON v.id = c.vendor_id
      WHERE c.tenant_id = p_tenant
        AND c.status IN ('extracted', 'needs_review')
        AND coalesce(c.kind, 'bill') = 'bill'
        AND coalesce(c.vendor_score, 0) >= 0.9
        AND c.duplicate_reason IS NULL
        AND cardinality(coalesce(c.review_notes, '{}')) = 0
        AND coalesce(accounting.bill_capture_num(c.fields->'total'), 0) > 0
        AND c.account_id IS NOT NULL));
END $$;

REVOKE ALL ON FUNCTION accounting.bill_capture_ready(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.bill_capture_ready(uuid) TO authenticated;
