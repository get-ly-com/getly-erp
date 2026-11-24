-- 902: Round 11 follow-ups (platform, crm, hr).
-- Most of 902 is front end and crm-service only:
--   * today.tsx: labels and icons for the approval kinds added in 888 (overtime, staff_loan, quote_discount, contract,
--     access_request, rota_claim, spend_request).
--   * NotificationBell: "Notification settings" link to /saas/setup/notifications (887).
--   * Lead and company forms send country, region, postcode, employees (and industry on leads), the routing columns
--     added in 856; crm-service leadFields/companyFields accept them (needs a crm-service Railway deploy).
--   * Pay run page shows hr.pay_runs.handoff (860): overtime and loan repayments brought in, and the items held back.
-- No schema change. The only database change is a QA test data fix:
--   QA tenant 36690c5e had 8 seeded sample purchase orders whose line_items was an empty object {} instead of an
--   array, so the PO page and anything reading the lines (ps_po_lines, receipts, bills) saw no lines. Each becomes one
--   line for the PO amount on 6000 General Expenses, in the same shape the PO form saves. Only that tenant, only rows
--   whose line_items is not an array. Northwind and every other tenant are left alone.
UPDATE accounting.purchase_orders p
SET line_items = jsonb_build_array(jsonb_build_object(
      'description', coalesce(nullif(btrim(regexp_replace(coalesce(p.notes, ''), '^Sample:\s*', '')), ''), 'Purchase'),
      'quantity', '1',
      'unit_price', p.amount::text,
      'account_id', a.id::text,
      'tax_rate_id', ''))
FROM accounting.accounts a
WHERE p.tenant_id = '36690c5e-9297-452e-af53-3d8031901a92'
  AND jsonb_typeof(p.line_items) IS DISTINCT FROM 'array'
  AND a.tenant_id = p.tenant_id AND a.code = '6000';
