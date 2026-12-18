-- 7103: staff list for handing a bill to another team member (POS step 3). Read-only, additive.
-- Apply LIVE only with the user's yes.

CREATE OR REPLACE FUNCTION commerce.tab_staff(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object('user_id', m.user_id, 'email', u.email) ORDER BY u.email)
    FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id
    WHERE m.tenant_id = p_tenant), '[]'::jsonb);
END;
$$;

REVOKE ALL ON FUNCTION commerce.tab_staff(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.tab_staff(UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
