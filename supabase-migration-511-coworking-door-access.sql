-- 511: Coworking door access
--   "Door access" records (records engine): a member, their PIN or card number, which doors, valid until.
--   Door controllers (any make that can call a web address) are added as devices; each gets a secret key
--   shown once. The controller calls public.door_check(key, code, door) and opens only when it says granted.
--   Every attempt is logged. A member with an invoice more than N days overdue is refused when the
--   company turns that on.
-- Additive only.

CREATE TABLE IF NOT EXISTS commerce.door_devices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(name) BETWEEN 1 AND 80),
  key_hash text NOT NULL UNIQUE,
  block_overdue_days int CHECK (block_overdue_days BETWEEN 1 AND 365),
  active boolean NOT NULL DEFAULT true,
  last_seen timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS commerce.door_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  device_id uuid REFERENCES commerce.door_devices(id) ON DELETE SET NULL,
  record_id uuid REFERENCES commerce.ir_records(id) ON DELETE SET NULL,
  door text,
  granted boolean NOT NULL,
  reason text NOT NULL,
  at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS door_events_tenant_idx ON commerce.door_events (tenant_id, at DESC);
ALTER TABLE commerce.door_devices ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.door_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON commerce.door_devices, commerce.door_events FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION commerce.door_device_add(p_tenant uuid, p_name text, p_block_overdue_days int DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k text := 'door_' || encode(extensions.gen_random_bytes(24), 'hex'); d commerce.door_devices;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  INSERT INTO commerce.door_devices (tenant_id, name, key_hash, block_overdue_days)
  VALUES (p_tenant, trim(p_name), encode(extensions.digest(k, 'sha256'), 'hex'), p_block_overdue_days) RETURNING * INTO d;
  RETURN jsonb_build_object('id', d.id, 'name', d.name, 'key', k);
END $$;

CREATE OR REPLACE FUNCTION commerce.door_device_off(p_tenant uuid, p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  UPDATE commerce.door_devices SET active = false WHERE id = p_id AND tenant_id = p_tenant;
END $$;

CREATE OR REPLACE FUNCTION commerce.door_overview(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_reader(p_tenant);
  RETURN jsonb_build_object(
    'devices', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'active', active, 'last_seen', last_seen,
        'block_overdue_days', block_overdue_days) ORDER BY created_at) FROM commerce.door_devices WHERE tenant_id = p_tenant), '[]'),
    'events', coalesce((SELECT jsonb_agg(x ORDER BY x.at DESC) FROM (
        SELECT e.at, e.door, e.granted, e.reason, d.name AS device, r.title AS record
        FROM commerce.door_events e LEFT JOIN commerce.door_devices d ON d.id = e.device_id
        LEFT JOIN commerce.ir_records r ON r.id = e.record_id
        WHERE e.tenant_id = p_tenant ORDER BY e.at DESC LIMIT 50) x), '[]'));
END $$;

-- Called by the door controller. Returns only granted yes/no and a first name to show.
CREATE OR REPLACE FUNCTION public.door_check(p_key text, p_code text, p_door text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d commerce.door_devices; r commerce.ir_records; why text; ok boolean := false; who text;
BEGIN
  SELECT * INTO d FROM commerce.door_devices WHERE key_hash = encode(extensions.digest(coalesce(p_key, ''), 'sha256'), 'hex') AND active;
  IF d.id IS NULL THEN RAISE EXCEPTION 'Unknown door device'; END IF;
  UPDATE commerce.door_devices SET last_seen = now() WHERE id = d.id;
  -- slow down guessing: more than 20 refusals on this device in 5 minutes locks it out briefly
  IF (SELECT count(*) FROM commerce.door_events WHERE device_id = d.id AND NOT granted AND at > now() - interval '5 minutes') >= 20 THEN
    RETURN jsonb_build_object('granted', false, 'reason', 'Too many attempts, wait a few minutes');
  END IF;
  SELECT * INTO r FROM commerce.ir_records WHERE tenant_id = d.tenant_id AND type_code = 'door_access'
    AND status = 'open' AND data->>'code' = trim(coalesce(p_code, '')) ORDER BY created_at DESC LIMIT 1;
  IF r.id IS NULL THEN why := 'Code not recognised';
  ELSIF nullif(r.data->>'valid_until', '') IS NOT NULL AND (r.data->>'valid_until')::date < current_date THEN why := 'Access has ended';
  ELSIF p_door IS NOT NULL AND coalesce(r.data->>'doors', '') <> '' AND lower(r.data->>'doors') <> 'all'
        AND NOT lower(p_door) = ANY (SELECT lower(trim(x)) FROM unnest(string_to_array(r.data->>'doors', ',')) x) THEN why := 'Not allowed at this door';
  ELSIF d.block_overdue_days IS NOT NULL AND r.customer_id IS NOT NULL AND EXISTS (
        SELECT 1 FROM accounting.invoices i WHERE i.tenant_id = d.tenant_id AND i.customer_id = r.customer_id
          AND i.amount - i.amount_paid - i.amount_credited > 0 AND i.status NOT IN ('draft','void','cancelled')
          AND i.due_date < current_date - d.block_overdue_days) THEN why := 'Membership fees overdue';
  ELSE ok := true; why := 'Granted';
  END IF;
  INSERT INTO commerce.door_events (tenant_id, device_id, record_id, door, granted, reason)
  VALUES (d.tenant_id, d.id, r.id, left(p_door, 80), ok, why);
  IF ok THEN SELECT split_part(name, ' ', 1) INTO who FROM accounting.customers WHERE id = r.customer_id; END IF;
  RETURN jsonb_build_object('granted', ok, 'reason', why, 'name', who);
END $$;

REVOKE ALL ON FUNCTION commerce.door_device_add(uuid, text, int) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.door_device_off(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.door_overview(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.door_check(text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.door_device_add(uuid, text, int) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.door_device_off(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.door_overview(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.door_check(text, text, text) TO anon, authenticated;

UPDATE accounting.industry_packs SET version = version + 1, updated_at = now(),
  pack = pack || jsonb_build_object('coming', '[]'::jsonb,
    'ready', coalesce(pack->'ready', '[]'::jsonb) || jsonb_build_array('Door access: member PIN or card codes, door controllers check each code with Get-ly, every attempt logged, overdue members can be refused'),
    'record_types', coalesce(pack->'record_types', '[]'::jsonb) || jsonb_build_array(jsonb_build_object(
      'code', 'door_access', 'name', 'Door access', 'link', 'customer', 'sign', false, 'photos', false,
      'fields', jsonb_build_array(
        jsonb_build_object('key', 'code', 'type', 'text', 'label', 'PIN or card number', 'required', true),
        jsonb_build_object('key', 'doors', 'type', 'text', 'label', 'Doors (comma separated, or all)'),
        jsonb_build_object('key', 'valid_until', 'type', 'date', 'label', 'Valid until'),
        jsonb_build_object('key', 'notes', 'type', 'longtext', 'label', 'Notes')))),
    'workflows', coalesce(pack->'workflows', '[]'::jsonb) || '["Keep records: Door access"]'::jsonb,
    'workflow_links', coalesce(pack->'workflow_links', '[]'::jsonb) || '[{"href":"/saas/accounting/records","title":"Keep records: Door access"}]'::jsonb)
WHERE code = 'coworking' AND NOT (pack->'record_types' @> '[{"code":"door_access"}]');

NOTIFY pgrst, 'reload schema';
