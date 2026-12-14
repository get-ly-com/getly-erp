-- 5331 Expiry Keeper (wave 4, pain: "licences, visas and insurance expire and I find out too late")
-- The dates already live in four places: staff documents (passports, visas, permits, licences), training certificates,
-- company key dates (licences, filings, insurance as 'other') and stock lots. This puts them on one list, and can send
-- the owner one weekly email of what expires in the next 30 days. The email is OFF until an owner turns it on.
--   core.expiry_list(p_tenant, p_days)     everything expired in the last 30 days or due in the next p_days
--   core.expiry_settings_save(p_tenant, p_weekly_email)
--   core.expiry_digest_all()               cron 'expiry-keeper-weekly', Mondays 06:15 UTC

CREATE TABLE IF NOT EXISTS core.expiry_settings (
  tenant_id    uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  weekly_email boolean NOT NULL DEFAULT false,
  updated_at   timestamptz NOT NULL DEFAULT now(),
  updated_by   uuid
);
ALTER TABLE core.expiry_settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON core.expiry_settings FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION core._expiry_items(p_tenant uuid, p_days int)
RETURNS TABLE (kind text, title text, who text, expires_on date, href text, source_id uuid)
LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT 'Staff document', initcap(replace(d.doc_type, '_', ' ')) || coalesce(' ' || nullif(d.doc_number, ''), ''),
         btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')), d.expires_on,
         '/dashboard/hr/documents', d.id
  FROM hr.staff_documents d LEFT JOIN hr.employees e ON e.id = d.employee_id
  WHERE d.tenant_id = p_tenant AND d.expires_on IS NOT NULL AND d.status <> 'rejected'
    AND (e.end_date IS NULL OR e.end_date >= current_date)
    AND d.expires_on BETWEEN current_date - 30 AND current_date + p_days
    -- a newer document of the same type for the same person replaces this one
    AND NOT EXISTS (SELECT 1 FROM hr.staff_documents n WHERE n.tenant_id = d.tenant_id AND n.employee_id = d.employee_id
                    AND n.doc_type = d.doc_type AND n.expires_on > d.expires_on AND n.status <> 'rejected')
  UNION ALL
  SELECT 'Training certificate', coalesce('Certificate ' || nullif(c.number, ''), 'Certificate'),
         btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')), c.expires_on,
         '/dashboard/hr/learning', c.id
  FROM learning.certificates c LEFT JOIN hr.employees e ON e.id = c.employee_id
  WHERE c.tenant_id = p_tenant AND c.expires_on BETWEEN current_date - 30 AND current_date + p_days
    AND (e.end_date IS NULL OR e.end_date >= current_date)
    AND NOT EXISTS (SELECT 1 FROM learning.certificates n WHERE n.tenant_id = c.tenant_id AND n.employee_id = c.employee_id
                    AND n.course_id = c.course_id AND n.expires_on > c.expires_on)
  UNION ALL
  SELECT CASE k.kind WHEN 'licence' THEN 'Licence' WHEN 'tax' THEN 'Tax deadline' ELSE 'Company date' END,
         k.title, NULL, k.due_on, '/dashboard/governance', k.id
  FROM grc.key_dates k
  WHERE k.tenant_id = p_tenant AND k.done_on IS NULL AND k.due_on BETWEEN current_date - 30 AND current_date + p_days
  UNION ALL
  SELECT 'Stock lot', i.name || ' lot ' || l.lot_number || ' (' || l.quantity || ' left)', NULL, l.expiry_date,
         '/dashboard/inventory/expiry', l.id
  FROM inventory.lots l JOIN inventory.items i ON i.id = l.item_id
  WHERE l.tenant_id = p_tenant AND l.quantity > 0 AND l.expiry_date BETWEEN current_date - 30 AND current_date + p_days
$$;

CREATE OR REPLACE FUNCTION core.expiry_list(p_tenant uuid, p_days int DEFAULT 60)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_days int := least(greatest(coalesce(p_days, 60), 7), 365); v_items jsonb;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()
                 AND m.role IN ('owner', 'admin', 'accountant')) THEN
    RAISE EXCEPTION 'Only owners, admins and accountants can see the expiry list';
  END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'kind', x.kind, 'title', x.title, 'who', nullif(x.who, ''), 'expires_on', x.expires_on,
      'days_left', x.expires_on - current_date,
      'status', CASE WHEN x.expires_on < current_date THEN 'expired' WHEN x.expires_on <= current_date + 14 THEN 'urgent'
                     WHEN x.expires_on <= current_date + 30 THEN 'soon' ELSE 'later' END,
      'href', x.href, 'id', x.source_id) ORDER BY x.expires_on, x.title), '[]')
    INTO v_items FROM core._expiry_items(p_tenant, v_days) x;
  RETURN jsonb_build_object(
    'days', v_days,
    'expired', (SELECT count(*) FROM jsonb_array_elements(v_items) i WHERE i->>'status' = 'expired'),
    'urgent',  (SELECT count(*) FROM jsonb_array_elements(v_items) i WHERE i->>'status' = 'urgent'),
    'soon',    (SELECT count(*) FROM jsonb_array_elements(v_items) i WHERE i->>'status' = 'soon'),
    'weekly_email', coalesce((SELECT weekly_email FROM core.expiry_settings WHERE tenant_id = p_tenant), false),
    'items', v_items);
END $$;

CREATE OR REPLACE FUNCTION core.expiry_settings_save(p_tenant uuid, p_weekly_email boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can change expiry emails';
  END IF;
  INSERT INTO core.expiry_settings (tenant_id, weekly_email, updated_by) VALUES (p_tenant, coalesce(p_weekly_email, false), auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET weekly_email = excluded.weekly_email, updated_at = now(), updated_by = auth.uid();
  RETURN jsonb_build_object('weekly_email', coalesce(p_weekly_email, false));
END $$;

-- One email a week per company that turned it on, to each owner; dedupe per owner per ISO week
CREATE OR REPLACE FUNCTION core.expiry_digest_all()
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s record; o record; v_body text; v_n int; v_sent int := 0; v_id uuid; v_week text := to_char(current_date, 'IYYY-IW');
BEGIN
  FOR s IN SELECT tenant_id FROM core.expiry_settings WHERE weekly_email LOOP
    SELECT count(*), string_agg(
             to_char(x.expires_on, 'DD Mon') || '  ' || x.kind || ': ' || x.title || coalesce(' (' || nullif(x.who, '') || ')', '')
             || CASE WHEN x.expires_on < current_date THEN '  EXPIRED' ELSE '' END, E'\n' ORDER BY x.expires_on)
      INTO v_n, v_body
    FROM core._expiry_items(s.tenant_id, 30) x;
    CONTINUE WHEN coalesce(v_n, 0) = 0;
    FOR o IN SELECT u.id, u.email FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id
             WHERE m.tenant_id = s.tenant_id AND m.role = 'owner' AND u.email IS NOT NULL LOOP
      v_id := core.msg_queue(s.tenant_id, NULL, 'expiry_weekly', 'email', o.email::text, NULL,
        v_n || CASE WHEN v_n = 1 THEN ' thing expires' ELSE ' things expire' END || ' in the next 30 days',
        'Expiring in the next 30 days, or already expired:' || E'\n\n' || v_body || E'\n\n' ||
        'See them all: ' || accounting.app_url() || '/dashboard/governance/expiry?c=' || s.tenant_id || E'\n' ||
        'You get this because weekly expiry emails are on. Turn them off on the same page.',
        NULL, NULL, NULL, 'core.expiry_settings', s.tenant_id::text, 'expiry:' || o.id || ':' || v_week);
      IF v_id IS NOT NULL THEN v_sent := v_sent + 1; END IF;
    END LOOP;
  END LOOP;
  RETURN v_sent;
END $$;

REVOKE ALL ON FUNCTION core._expiry_items(uuid, int), core.expiry_digest_all() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION core.expiry_list(uuid, int), core.expiry_settings_save(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.expiry_list(uuid, int), core.expiry_settings_save(uuid, boolean) TO authenticated;

DO $$ BEGIN
  PERFORM cron.unschedule('expiry-keeper-weekly') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'expiry-keeper-weekly');
  PERFORM cron.schedule('expiry-keeper-weekly', '15 6 * * 1', 'SELECT core.expiry_digest_all()');
END $$;
