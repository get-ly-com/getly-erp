-- 820: New functions from 2026-11-20 inherited PUBLIC execute. Keep only the intended public ones
-- (commerce.shop_brand for the shop page, chat.email_receive which needs the inbox token).
REVOKE EXECUTE ON FUNCTION commerce.storefront_brand(uuid), commerce.save_storefront_brand(uuid, jsonb),
  hr.apply_benefit_deductions(), hr.write_benefit_line_items(), chat.email_subject_key(text), accounting.export_registry()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.storefront_brand(uuid), commerce.save_storefront_brand(uuid, jsonb) TO authenticated;
