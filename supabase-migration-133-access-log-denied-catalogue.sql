-- Run after supabase-migration-132. The blocked-attempt logger only accepts real permission keys, so a member
-- cannot fill the access log with invented ones (still at most one entry per person, key and minute).
CREATE OR REPLACE FUNCTION public.access_log_denied(p_tenant uuid, p_key text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF access.base_role(p_tenant, auth.uid()) IS NULL THEN RETURN; END IF;
  IF p_key IS NULL OR NOT EXISTS (SELECT 1 FROM access.permissions WHERE key = p_key) THEN RETURN; END IF;
  IF EXISTS (SELECT 1 FROM access.events WHERE tenant_id = p_tenant AND user_id = auth.uid() AND kind = 'denied'
             AND perm_key = p_key AND created_at > now() - interval '1 minute') THEN RETURN; END IF;
  PERFORM access.log(p_tenant, 'denied', p_key, NULL, '{"source":"app"}'::jsonb);
END;
$$;
