-- 5362 Safe Box (wave 7, pain: "I'm scared of losing data or being hacked")
-- The parts the database can do safely. Backups and restore stay with the hosting provider and are not faked here.
--   core.safe_box(p_tenant)   owner/admin view: who signed in from where in the last 30 days, sign-ins from a new
--                             device or address, members without two-step sign-in, data exports (big or out of hours),
--                             how many owners there are, and when the last full export was taken.
--   core.safe_box_alerts_all() daily: emails each owner about a new-device sign-in by an owner or admin, or a big
--                             export, once per finding. Cron 'safe-box-daily' 07:10 UTC.
-- Reads auth.sessions and auth.mfa_factors only through these definer functions; nothing in auth is changed.

CREATE OR REPLACE FUNCTION core._safe_box_findings(p_tenant uuid)
RETURNS TABLE (kind text, severity text, user_id uuid, who text, detail text, at timestamptz, fingerprint text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH m AS (
    SELECT tm.user_id, tm.role, coalesce(u.email::text, tm.user_id::text) AS who
    FROM public.tenant_members tm LEFT JOIN auth.users u ON u.id = tm.user_id WHERE tm.tenant_id = p_tenant
  ), s AS (
    SELECT se.user_id, se.created_at, host(se.ip) AS ip, left(coalesce(se.user_agent, 'unknown device'), 120) AS device,
           row_number() OVER (PARTITION BY se.user_id, host(se.ip), left(coalesce(se.user_agent, ''), 120) ORDER BY se.created_at) AS nth,
           count(*) OVER (PARTITION BY se.user_id) AS user_sessions
    FROM auth.sessions se JOIN m ON m.user_id = se.user_id
  )
  -- A first sign-in from a device/address pair in the last 7 days, for someone who had signed in before
  SELECT 'new_device', CASE WHEN m.role IN ('owner', 'admin') THEN 'high' ELSE 'medium' END, s.user_id, m.who,
         'Signed in from a new device or address: ' || coalesce(s.ip, 'unknown address') || ' · ' || s.device,
         s.created_at, 'newdev:' || s.user_id || ':' || coalesce(s.ip, '') || ':' || md5(s.device)
  FROM s JOIN m ON m.user_id = s.user_id
  WHERE s.nth = 1 AND s.created_at > now() - interval '7 days' AND s.user_sessions > 1
    AND EXISTS (SELECT 1 FROM s s2 WHERE s2.user_id = s.user_id AND s2.created_at < s.created_at)
  UNION ALL
  SELECT 'no_mfa', CASE WHEN m.role IN ('owner', 'admin') THEN 'high' ELSE 'low' END, m.user_id, m.who,
         initcap(m.role) || ' has no two-step sign-in', NULL::timestamptz, 'nomfa:' || m.user_id
  FROM m WHERE NOT EXISTS (SELECT 1 FROM auth.mfa_factors f WHERE f.user_id = m.user_id AND f.status = 'verified')
  UNION ALL
  SELECT 'export', CASE WHEN x.row_count >= 1000 OR extract(hour FROM x.created_at AT TIME ZONE coalesce(scheduler.tz(p_tenant), 'UTC')) NOT BETWEEN 7 AND 20
                        THEN 'high' ELSE 'low' END,
         x.user_id, coalesce(x.user_email, x.user_id::text),
         'Exported ' || coalesce(x.row_count, 0) || ' rows (' || coalesce(array_length(x.tables, 1), 0) || ' tables, ' || coalesce(x.format, '?') || ')'
           || CASE WHEN extract(hour FROM x.created_at AT TIME ZONE coalesce(scheduler.tz(p_tenant), 'UTC')) NOT BETWEEN 7 AND 20 THEN ' out of hours' ELSE '' END,
         x.created_at, 'export:' || x.id
  FROM accounting.data_exports x WHERE x.tenant_id = p_tenant AND x.created_at > now() - interval '30 days'
  UNION ALL
  SELECT 'one_owner', 'medium', NULL::uuid, NULL::text,
         'Only one person is an owner. If that account is lost, nobody can manage the company.', NULL::timestamptz, 'oneowner:' || p_tenant
  WHERE (SELECT count(*) FROM m WHERE m.role = 'owner') = 1 AND (SELECT count(*) FROM m) > 1
$$;

CREATE OR REPLACE FUNCTION core.safe_box(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_f jsonb; v_signins jsonb;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can open the Safe Box';
  END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object('kind', f.kind, 'severity', f.severity, 'who', f.who, 'detail', f.detail, 'at', f.at,
           'fingerprint', f.fingerprint, 'reviewed', coalesce(r.status = 'reviewed', false), 'review_note', r.note)
           ORDER BY coalesce(r.status = 'reviewed', false), CASE f.severity WHEN 'high' THEN 1 WHEN 'medium' THEN 2 ELSE 3 END, f.at DESC NULLS LAST), '[]')
  INTO v_f
  FROM core._safe_box_findings(p_tenant) f
  LEFT JOIN access.alert_reviews r ON r.tenant_id = p_tenant AND r.fingerprint = f.fingerprint;

  SELECT coalesce(jsonb_agg(x ORDER BY (x->>'last')::timestamptz DESC NULLS LAST), '[]') INTO v_signins FROM (
    SELECT jsonb_build_object('who', coalesce(u.email::text, tm.user_id::text), 'role', tm.role,
      'last', max(se.created_at), 'sign_ins_30d', count(se.id),
      'addresses', count(DISTINCT host(se.ip)), 'devices', count(DISTINCT left(coalesce(se.user_agent, ''), 120)),
      'two_step', EXISTS (SELECT 1 FROM auth.mfa_factors f WHERE f.user_id = tm.user_id AND f.status = 'verified')) AS x
    FROM public.tenant_members tm
    LEFT JOIN auth.users u ON u.id = tm.user_id
    LEFT JOIN auth.sessions se ON se.user_id = tm.user_id AND se.created_at > now() - interval '30 days'
    WHERE tm.tenant_id = p_tenant
    GROUP BY tm.user_id, tm.role, u.email
  ) z;

  RETURN jsonb_build_object(
    'findings', v_f,
    'open_high', (SELECT count(*) FROM jsonb_array_elements(v_f) x WHERE x->>'severity' = 'high' AND NOT (x->>'reviewed')::boolean),
    'open', (SELECT count(*) FROM jsonb_array_elements(v_f) x WHERE NOT (x->>'reviewed')::boolean),
    'people', v_signins,
    'last_export', (SELECT jsonb_build_object('at', max(created_at), 'by', (array_agg(user_email ORDER BY created_at DESC))[1])
                    FROM accounting.data_exports WHERE tenant_id = p_tenant),
    'backups', 'Your data is backed up daily by ErpJoy''s database host. Restores are done by ErpJoy support.');
END $$;

CREATE OR REPLACE FUNCTION core.safe_box_review(p_tenant uuid, p_fingerprint text, p_note text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can do this';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core._safe_box_findings(p_tenant) f WHERE f.fingerprint = p_fingerprint) THEN RAISE EXCEPTION 'Not found'; END IF;
  INSERT INTO access.alert_reviews (tenant_id, fingerprint, status, note, reviewed_by, reviewed_at)
  VALUES (p_tenant, p_fingerprint, 'reviewed', left(nullif(btrim(coalesce(p_note, '')), ''), 300), auth.uid(), now())
  ON CONFLICT (tenant_id, fingerprint) DO UPDATE SET status = 'reviewed', note = excluded.note, reviewed_by = auth.uid(), reviewed_at = now();
END $$;

-- Daily email to owners about new high findings (new-device sign-in by an owner/admin, big or out-of-hours export)
CREATE OR REPLACE FUNCTION core.safe_box_alerts_all()
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE f record; v_n int := 0; v_id uuid;
BEGIN
  -- One email per owner per finding: a person who owns several companies hears about the same sign-in once
  FOR f IN
    SELECT DISTINCT ON (u.email, x.fingerprint) t.id AS tenant_id, t.name AS company, u.email::text AS email, x.*
    FROM public.tenants t
    CROSS JOIN LATERAL core._safe_box_findings(t.id) x
    JOIN public.tenant_members tm ON tm.tenant_id = t.id AND tm.role = 'owner'
    JOIN auth.users u ON u.id = tm.user_id AND u.email IS NOT NULL
    WHERE x.severity = 'high' AND x.kind IN ('new_device', 'export') AND x.at > now() - interval '2 days'
      AND NOT EXISTS (SELECT 1 FROM access.alert_reviews r WHERE r.tenant_id = t.id AND r.fingerprint = x.fingerprint AND r.status = 'reviewed')
      AND NOT EXISTS (SELECT 1 FROM core.msg_outbox ob WHERE ob.dedupe_key = 'safebox:' || u.email || ':' || x.fingerprint)
    ORDER BY u.email, x.fingerprint, t.created_at
  LOOP
    v_id := core.msg_queue(f.tenant_id, NULL, 'safe_box_alert', 'email', f.email, NULL,
      'Security check: ' || f.company,
      f.who || ': ' || f.detail || ' on ' || to_char(f.at AT TIME ZONE coalesce(scheduler.tz(f.tenant_id), 'UTC'), 'DD Mon YYYY HH24:MI') || '.'
        || E'\n\n' || 'If this was expected, mark it as fine in the Safe Box. If not, change that person''s password and remove their access: '
        || accounting.app_url() || '/dashboard/setup/safe-box',
      NULL, NULL, NULL, 'core.safe_box', f.fingerprint, 'safebox:' || f.email || ':' || f.fingerprint);
    IF v_id IS NOT NULL THEN v_n := v_n + 1; END IF;
  END LOOP;
  RETURN v_n;
END $$;

REVOKE ALL ON FUNCTION core._safe_box_findings(uuid), core.safe_box_alerts_all() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION core.safe_box(uuid), core.safe_box_review(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.safe_box(uuid), core.safe_box_review(uuid, text, text) TO authenticated;

DO $$ BEGIN
  PERFORM cron.unschedule('safe-box-daily') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'safe-box-daily');
  PERFORM cron.schedule('safe-box-daily', '10 7 * * *', 'SELECT core.safe_box_alerts_all()');
END $$;
