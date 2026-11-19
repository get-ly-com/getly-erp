-- Migration 159: speed. One database call opens the app shell.
--
-- Before this, every page load asked the gateway (Vercel -> Railway -> Supabase) for /api/me and
-- /api/accounting/currencies, the bell asked for /api/crm/notifications, the field rules asked
-- public.access_me, and the setup bar read seven whole lists (customers, invoices, items, employees,
-- services, chat settings, team) just to tick seven boxes. core.boot answers all of it in one call,
-- straight from the browser to the database.
--
-- Rules kept exactly:
--   * the company is only ever one of the caller's own memberships; an unknown or foreign p_tenant
--     falls back to the first membership, the same choice the gateway's /api/me makes
--   * access and field rules come from the same access.* functions public.access_me uses
--   * a setup step is only reported when the person's access includes viewing that module
--     (the old bar dropped steps the API refused with 403); it returns a yes/no, never the rows
--   * notifications are the caller's own, as crm.my_notifications returns them
-- Additive only.

CREATE OR REPLACE FUNCTION core.boot(p_tenant uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_tenant uuid;
  v_role text;
  v_tenants jsonb;
  v_allowed jsonb;
  v_fields jsonb;
  v_setup jsonb := '{}'::jsonb;
  v_keys text[];
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Please sign in again' USING ERRCODE = '42501';
  END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'role', m.role) ORDER BY m.created_at), '[]'::jsonb)
    INTO v_tenants
    FROM public.tenant_members m JOIN public.tenants t ON t.id = m.tenant_id
   WHERE m.user_id = v_user;

  -- The asked-for company if it is one of theirs, otherwise their first
  SELECT m.tenant_id, m.role INTO v_tenant, v_role
    FROM public.tenant_members m
   WHERE m.user_id = v_user
   ORDER BY (m.tenant_id = p_tenant) DESC NULLS LAST, m.created_at
   LIMIT 1;

  IF v_tenant IS NULL THEN
    RETURN jsonb_build_object(
      'user', jsonb_build_object('id', v_user, 'email', auth.jwt() ->> 'email'),
      'tenant', NULL, 'tenants', v_tenants);
  END IF;

  SELECT coalesce(jsonb_agg(e.perm_key), '[]'::jsonb), coalesce(array_agg(e.perm_key), '{}')
    INTO v_allowed, v_keys
    FROM access.effective(v_tenant, v_user) e WHERE e.allowed;

  SELECT coalesce(jsonb_agg(DISTINCT jsonb_build_object('module', fr.module, 'field', fr.field, 'mode', fr.mode)), '[]'::jsonb)
    INTO v_fields
    FROM access.member_roles mr JOIN access.field_rules fr ON fr.role_id = mr.role_id
   WHERE mr.tenant_id = v_tenant AND mr.user_id = v_user AND (mr.valid_until IS NULL OR mr.valid_until > now());

  IF 'accounting.view' = ANY (v_keys) THEN
    v_setup := v_setup
      || jsonb_build_object('customer', EXISTS (SELECT 1 FROM accounting.customers WHERE tenant_id = v_tenant))
      || jsonb_build_object('invoice', EXISTS (SELECT 1 FROM accounting.invoices WHERE tenant_id = v_tenant AND status IS NOT NULL AND status <> 'draft'));
  END IF;
  IF 'inventory.view' = ANY (v_keys) THEN
    v_setup := v_setup || jsonb_build_object('item', EXISTS (SELECT 1 FROM inventory.items WHERE tenant_id = v_tenant));
  END IF;
  IF 'hr.view' = ANY (v_keys) THEN
    v_setup := v_setup || jsonb_build_object('employee', EXISTS (SELECT 1 FROM hr.employees WHERE tenant_id = v_tenant));
  END IF;
  IF 'scheduler.view' = ANY (v_keys) THEN
    v_setup := v_setup || jsonb_build_object('booking', EXISTS (SELECT 1 FROM scheduler.services WHERE tenant_id = v_tenant));
  END IF;
  IF 'chat.view' = ANY (v_keys) THEN
    v_setup := v_setup || jsonb_build_object('chat', coalesce((SELECT s.enabled FROM chat.settings s WHERE s.tenant_id = v_tenant), false));
  END IF;
  IF 'team.view' = ANY (v_keys) THEN
    v_setup := v_setup || jsonb_build_object('invite',
      (SELECT count(*) FROM public.tenant_members WHERE tenant_id = v_tenant) > 1
      OR (v_role IN ('owner', 'admin') AND EXISTS (SELECT 1 FROM public.tenant_invites i
            WHERE i.tenant_id = v_tenant AND i.accepted_at IS NULL AND i.expires_at > now())));
  END IF;

  RETURN jsonb_build_object(
    'user', jsonb_build_object('id', v_user, 'email', auth.jwt() ->> 'email'),
    'tenant', jsonb_build_object('id', v_tenant, 'name', (SELECT name FROM public.tenants WHERE id = v_tenant), 'role', v_role),
    'tenants', v_tenants,
    'base_currency', accounting.base_currency(v_tenant),
    'access', jsonb_build_object('role', access.base_role(v_tenant, v_user), 'allowed', v_allowed, 'fields', v_fields),
    'setup', v_setup,
    'notifications', crm.my_notifications(v_tenant)::jsonb,
    'at', now()
  );
END;
$$;

REVOKE ALL ON FUNCTION core.boot(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.boot(uuid) TO authenticated;

-- Record timelines and audit screens look rows up by table and id inside a company
CREATE INDEX IF NOT EXISTS idx_audit_tenant_row ON accounting.audit_log (tenant_id, table_name, row_id);
-- Unread count on every shell load
CREATE INDEX IF NOT EXISTS idx_crm_notifications_unread ON crm.notifications (user_id, tenant_id) WHERE read_at IS NULL;

NOTIFY pgrst, 'reload schema';
