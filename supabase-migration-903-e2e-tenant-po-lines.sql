-- 903: data fix for test tenant E2E Test Trading LLC (5a9567a1). 12 purchase orders created 2026-11-14 had line_items
-- stored as {} instead of an array, which broke Goods in and Replenishment for that tenant. Same fix as 902 (QA
-- tenant): each becomes one line for the PO amount on 6000 General Expenses. Only that tenant, only non-array rows.
UPDATE accounting.purchase_orders p
SET line_items = jsonb_build_array(jsonb_build_object(
      'description', coalesce(nullif(btrim(regexp_replace(coalesce(p.notes, ''), '^Sample:\s*', '')), ''), 'Purchase'),
      'quantity', '1',
      'unit_price', p.amount::text,
      'account_id', a.id::text,
      'tax_rate_id', ''))
FROM accounting.accounts a
WHERE p.tenant_id = '5a9567a1-36c6-44f5-9e75-29e27dd67f14'
  AND jsonb_typeof(p.line_items) IS DISTINCT FROM 'array'
  AND a.tenant_id = p.tenant_id AND a.code = '6000';
