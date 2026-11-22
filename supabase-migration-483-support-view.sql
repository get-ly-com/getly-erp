-- 483: Read-only support view for platform admins.
-- A platform admin (with two-factor) can look inside one company to help them, without their password:
--   * gives a reason and a length (5 to 60 minutes)
--   * becomes a Viewer in that company for that time, with every non-view permission denied
--     (create, edit, approve, delete, export, manage), so access-checked writes are refused
--   * is recorded in the platform audit log AND in the company's own access log, so they can see it
--   * ends on "End" or automatically when time runs out (checked every minute)
-- Not for companies the admin already belongs to. One open session per admin.

CREATE TABLE IF NOT EXISTS sysadmin.support_sessions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  admin_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  reason text NOT NULL,
  started_at timestamptz NOT NULL DEFAULT now(),
  ends_at timestamptz NOT NULL,
  ended_at timestamptz
);
ALTER TABLE sysadmin.support_sessions ENABLE ROW LEVEL SECURITY;
CREATE INDEX IF NOT EXISTS support_sessions_open ON sysadmin.support_sessions (admin_id) WHERE ended_at IS NULL;

-- remove the temporary membership and denials; used by End and by the timer
CREATE OR REPLACE FUNCTION sysadmin.support_close(p_id uuid, p_how text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  s sysadmin.support_sessions;
BEGIN
  UPDATE sysadmin.support_sessions SET ended_at = now() WHERE id = p_id AND ended_at IS NULL RETURNING * INTO s;
  IF s.id IS NULL THEN RETURN; END IF;
  DELETE FROM access.overrides WHERE tenant_id = s.tenant_id AND user_id = s.admin_id AND reason = 'support:' || s.id;
  DELETE FROM public.tenant_members WHERE tenant_id = s.tenant_id AND user_id = s.admin_id AND role = 'viewer';
  INSERT INTO sysadmin.audit (admin_id, action, target_tenant, detail) VALUES (s.admin_id, 'support_view_ended', s.tenant_id, jsonb_build_object('how', p_how));
END;
$function$;

CREATE OR REPLACE FUNCTION public.platform_support_start(p_tenant uuid, p_reason text, p_minutes integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  me uuid := sysadmin.require_admin();
  v_reason text := btrim(coalesce(p_reason, ''));
  s sysadmin.support_sessions;
BEGIN
  IF length(v_reason) < 5 THEN RAISE EXCEPTION 'Say why you need to look (at least a few words)'; END IF;
  IF p_minutes IS NULL OR p_minutes NOT BETWEEN 5 AND 60 THEN RAISE EXCEPTION 'Choose 5 to 60 minutes'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.tenants WHERE id = p_tenant) THEN RAISE EXCEPTION 'Company not found'; END IF;
  IF EXISTS (SELECT 1 FROM sysadmin.support_sessions WHERE admin_id = me AND ended_at IS NULL AND ends_at > now()) THEN
    RAISE EXCEPTION 'End your open support view first';
  END IF;
  IF EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = me) THEN
    RAISE EXCEPTION 'You are already a member of this company';
  END IF;

  INSERT INTO sysadmin.support_sessions (admin_id, tenant_id, reason, ends_at)
    VALUES (me, p_tenant, left(v_reason, 500), now() + make_interval(mins => p_minutes)) RETURNING * INTO s;
  INSERT INTO public.tenant_members (tenant_id, user_id, role) VALUES (p_tenant, me, 'viewer');
  -- everything except looking is denied for the length of the session
  INSERT INTO access.overrides (tenant_id, user_id, perm_key, effect, reason, expires_at, set_by)
    SELECT p_tenant, me, p.key, 'deny', 'support:' || s.id, s.ends_at, me FROM access.permissions p WHERE p.action <> 'view';

  INSERT INTO sysadmin.audit (admin_id, action, target_tenant, detail)
    VALUES (me, 'support_view_started', p_tenant, jsonb_build_object('reason', s.reason, 'minutes', p_minutes));
  PERFORM access.log(p_tenant, 'support_access', NULL, me,
    jsonb_build_object('who', (SELECT email FROM auth.users WHERE id = me), 'reason', s.reason, 'until', s.ends_at, 'read_only', true));
  RETURN jsonb_build_object('id', s.id, 'tenant', p_tenant, 'ends_at', s.ends_at);
END;
$function$;

CREATE OR REPLACE FUNCTION public.platform_support_end()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  sid uuid;
BEGIN
  -- no two-factor check here: ending access must always work
  FOR sid IN SELECT id FROM sysadmin.support_sessions WHERE admin_id = auth.uid() AND ended_at IS NULL LOOP
    PERFORM sysadmin.support_close(sid, 'ended');
  END LOOP;
END;
$function$;

-- the open session, if any (drives the red banner)
CREATE OR REPLACE FUNCTION public.platform_support_current()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT jsonb_build_object('id', s.id, 'tenant', s.tenant_id, 'company', t.name, 'reason', s.reason, 'ends_at', s.ends_at)
  FROM sysadmin.support_sessions s JOIN public.tenants t ON t.id = s.tenant_id
  WHERE s.admin_id = auth.uid() AND s.ended_at IS NULL AND s.ends_at > now()
  LIMIT 1;
$function$;

REVOKE ALL ON FUNCTION public.platform_support_start(uuid, text, integer), public.platform_support_end(), public.platform_support_current() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.platform_support_start(uuid, text, integer), public.platform_support_end(), public.platform_support_current() TO authenticated;
REVOKE ALL ON FUNCTION sysadmin.support_close(uuid, text) FROM public, anon, authenticated;

-- the timer: close sessions whose time is up
CREATE OR REPLACE FUNCTION sysadmin.support_expire()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  sid uuid; n int := 0;
BEGIN
  FOR sid IN SELECT id FROM sysadmin.support_sessions WHERE ended_at IS NULL AND ends_at <= now() LOOP
    PERFORM sysadmin.support_close(sid, 'time ran out'); n := n + 1;
  END LOOP;
  RETURN n;
END;
$function$;
REVOKE ALL ON FUNCTION sysadmin.support_expire() FROM public, anon, authenticated;

SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname = 'support-view-expire';
SELECT cron.schedule('support-view-expire', '* * * * *', 'SELECT sysadmin.support_expire()');
