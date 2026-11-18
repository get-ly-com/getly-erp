-- 433: Pickers for the industry records page: record types, customers and items in one call.
CREATE OR REPLACE FUNCTION commerce.ir_start(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := commerce.ind3_reader(p_tenant);
BEGIN
  RETURN jsonb_build_object(
    'types', commerce.ir_types(p_tenant),
    'can_edit', r <> 'viewer',
    'customers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'phone', phone) ORDER BY name)
      FROM (SELECT id, name, phone FROM accounting.customers WHERE tenant_id = p_tenant AND is_active ORDER BY name LIMIT 3000) c), '[]'),
    'items', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'sku', sku) ORDER BY name)
      FROM (SELECT id, name, sku FROM inventory.items WHERE tenant_id = p_tenant ORDER BY name LIMIT 3000) i), '[]'));
END $$;
REVOKE ALL ON FUNCTION commerce.ir_start(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.ir_start(uuid) TO authenticated;
NOTIFY pgrst, 'reload schema';
