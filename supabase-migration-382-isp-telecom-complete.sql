-- 382: Internet and telecom pack, the rest.
--   Network connections: a token per network system (router or RADIUS agent, usage collector, monitoring tool).
--     Suspend, reconnect and disconnect queue a command the agent pulls and confirms; usage, call records and
--     monitoring alerts can be posted in. Alerts open and close outages on their own.
--   Call detail records rated by prefix rate cards (voice and SMS) and billed monthly.
--   Phone numbers, number porting in and out, SIM and eSIM stock.
--   IP address pools with automatic next-free assignment.
--   Regulator return and telecom tax figures for any period, with filed snapshots.
--   Subscriber self-service usage page (private link).
-- Additive. Tables reached only through the functions; webhook and portal functions live in the marketing schema.

-- =====================================================================================
-- Tables
-- =====================================================================================
ALTER TABLE billing.isp_connections ADD COLUMN IF NOT EXISTS portal_token text UNIQUE;

CREATE TABLE IF NOT EXISTS billing.isp_integrations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  kind text NOT NULL DEFAULT 'router' CHECK (kind IN ('router', 'usage', 'monitoring', 'switch', 'other')),
  token text NOT NULL UNIQUE DEFAULT encode(extensions.gen_random_bytes(24), 'hex'),
  is_active boolean NOT NULL DEFAULT true,
  last_at timestamptz,
  received int NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS billing.isp_network_commands (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  connection_id uuid NOT NULL REFERENCES billing.isp_connections(id) ON DELETE CASCADE,
  action text NOT NULL CHECK (action IN ('suspend', 'restore', 'disconnect')),
  username text, ip_address text, mac_address text, device_serial text,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'sent', 'done', 'failed', 'cancelled')),
  result text,
  integration_id uuid REFERENCES billing.isp_integrations(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  sent_at timestamptz, done_at timestamptz
);
CREATE INDEX IF NOT EXISTS isp_network_commands_pending ON billing.isp_network_commands (tenant_id, status);

CREATE TABLE IF NOT EXISTS billing.isp_alerts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  integration_id uuid REFERENCES billing.isp_integrations(id) ON DELETE SET NULL,
  asset_id uuid REFERENCES billing.isp_assets(id) ON DELETE SET NULL,
  state text NOT NULL CHECK (state IN ('down', 'up', 'warning')),
  message text,
  external_ref text,
  outage_id uuid REFERENCES billing.isp_outages(id) ON DELETE SET NULL,
  outcome text,
  received_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS billing.isp_numbers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number text NOT NULL,
  status text NOT NULL DEFAULT 'available' CHECK (status IN ('available', 'reserved', 'assigned', 'porting_in', 'porting_out', 'ported_out', 'quarantine')),
  connection_id uuid REFERENCES billing.isp_connections(id) ON DELETE SET NULL,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);

CREATE TABLE IF NOT EXISTS billing.isp_number_ports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number text NOT NULL,
  number_id uuid REFERENCES billing.isp_numbers(id) ON DELETE SET NULL,
  direction text NOT NULL CHECK (direction IN ('in', 'out')),
  other_operator text NOT NULL,
  account_ref text,
  connection_id uuid REFERENCES billing.isp_connections(id) ON DELETE SET NULL,
  requested_on date NOT NULL DEFAULT current_date,
  due_on date,
  status text NOT NULL DEFAULT 'requested' CHECK (status IN ('requested', 'submitted', 'completed', 'rejected', 'cancelled')),
  reason text,
  completed_on date,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS billing.isp_sims (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  iccid text NOT NULL,
  imsi text,
  kind text NOT NULL DEFAULT 'physical' CHECK (kind IN ('physical', 'esim')),
  activation_code text,
  status text NOT NULL DEFAULT 'in_stock' CHECK (status IN ('in_stock', 'assigned', 'active', 'suspended', 'lost', 'retired')),
  connection_id uuid REFERENCES billing.isp_connections(id) ON DELETE SET NULL,
  number_id uuid REFERENCES billing.isp_numbers(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, iccid)
);

CREATE TABLE IF NOT EXISTS billing.isp_rate_cards (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  kind text NOT NULL CHECK (kind IN ('voice', 'sms')),
  prefix text NOT NULL DEFAULT '',
  per_minute numeric(14,4) NOT NULL DEFAULT 0 CHECK (per_minute >= 0),
  per_sms numeric(14,4) NOT NULL DEFAULT 0 CHECK (per_sms >= 0),
  connection_fee numeric(14,4) NOT NULL DEFAULT 0 CHECK (connection_fee >= 0),
  increment_seconds int NOT NULL DEFAULT 60 CHECK (increment_seconds > 0),
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS billing.isp_cdrs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  connection_id uuid NOT NULL REFERENCES billing.isp_connections(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('voice', 'sms')),
  a_number text, b_number text NOT NULL,
  started_at timestamptz NOT NULL,
  seconds int NOT NULL DEFAULT 0 CHECK (seconds >= 0),
  rate_card_id uuid REFERENCES billing.isp_rate_cards(id) ON DELETE SET NULL,
  cost numeric(14,4),
  rated_at timestamptz,
  invoice_id uuid,
  external_ref text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS isp_cdrs_ref ON billing.isp_cdrs (tenant_id, external_ref) WHERE external_ref IS NOT NULL;
CREATE INDEX IF NOT EXISTS isp_cdrs_conn ON billing.isp_cdrs (connection_id, started_at);

CREATE TABLE IF NOT EXISTS billing.isp_ip_pools (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  cidr cidr NOT NULL,
  gateway inet,
  dns text,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (masklen(cidr) >= 16 OR family(cidr) = 6)
);
CREATE TABLE IF NOT EXISTS billing.isp_ip_assignments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  pool_id uuid NOT NULL REFERENCES billing.isp_ip_pools(id) ON DELETE CASCADE,
  ip inet NOT NULL,
  connection_id uuid REFERENCES billing.isp_connections(id) ON DELETE CASCADE,
  note text,
  assigned_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, ip)
);

CREATE TABLE IF NOT EXISTS billing.isp_tax_rates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  pct numeric(7,3) NOT NULL CHECK (pct >= 0 AND pct <= 100),
  basis text NOT NULL DEFAULT 'service_revenue' CHECK (basis IN ('service_revenue', 'voice_revenue', 'data_revenue')),
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS billing.isp_regulator_filings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  period_start date NOT NULL, period_end date NOT NULL,
  figures jsonb NOT NULL,
  reference text,
  filed_by uuid,
  filed_at timestamptz NOT NULL DEFAULT now()
);

DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['billing.isp_integrations','billing.isp_network_commands','billing.isp_alerts','billing.isp_numbers','billing.isp_number_ports',
    'billing.isp_sims','billing.isp_rate_cards','billing.isp_cdrs','billing.isp_ip_pools','billing.isp_ip_assignments','billing.isp_tax_rates','billing.isp_regulator_filings'] LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON %s FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_members_read ON %s', t);
    EXECUTE format('CREATE POLICY tenant_members_read ON %s FOR SELECT TO authenticated USING (billing.is_member(tenant_id))', t);
  END LOOP;
END $$;

-- =====================================================================================
-- Network connections and commands
-- =====================================================================================
-- Suspend / reconnect / disconnect queue a command when a router or RADIUS connection is set up
CREATE OR REPLACE FUNCTION billing.isp_queue_command()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c billing.isp_connections; act text;
BEGIN
  act := CASE NEW.kind WHEN 'suspended' THEN 'suspend' WHEN 'reconnected' THEN 'restore' WHEN 'disconnected' THEN 'disconnect' END;
  IF act IS NULL OR NOT EXISTS (SELECT 1 FROM billing.isp_integrations WHERE tenant_id = NEW.tenant_id AND kind = 'router' AND is_active) THEN RETURN NULL; END IF;
  SELECT * INTO c FROM billing.isp_connections WHERE id = NEW.connection_id;
  -- A newer command replaces one still waiting for the same line
  UPDATE billing.isp_network_commands SET status = 'cancelled', result = 'Replaced by a newer command', done_at = now()
    WHERE connection_id = c.id AND status = 'pending';
  INSERT INTO billing.isp_network_commands (tenant_id, connection_id, action, username, ip_address, mac_address, device_serial)
    VALUES (NEW.tenant_id, c.id, act, c.username, c.ip_address, c.mac_address, c.device_serial);
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS isp_queue_command ON billing.isp_events;
CREATE TRIGGER isp_queue_command AFTER INSERT ON billing.isp_events FOR EACH ROW EXECUTE FUNCTION billing.isp_queue_command();

CREATE OR REPLACE FUNCTION billing.isp_integration_save(p_tenant uuid, p_id uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Name the connection, for example the RADIUS server or the monitoring tool'; END IF;
  IF v IS NULL THEN
    INSERT INTO billing.isp_integrations (tenant_id, name) VALUES (p_tenant, btrim(p_data->>'name')) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM billing.isp_integrations WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Connection not found';
  END IF;
  UPDATE billing.isp_integrations SET name = btrim(p_data->>'name'), kind = coalesce(nullif(p_data->>'kind', ''), 'router'),
    is_active = coalesce((p_data->>'is_active')::boolean, true),
    token = CASE WHEN coalesce((p_data->>'new_token')::boolean, false) THEN encode(extensions.gen_random_bytes(24), 'hex') ELSE token END
  WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION billing.isp_command_set(p_tenant uuid, p_command uuid, p_status text, p_note text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_status NOT IN ('done', 'failed', 'cancelled', 'pending') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  UPDATE billing.isp_network_commands SET status = p_status, result = coalesce(nullif(btrim(p_note), ''), CASE p_status WHEN 'done' THEN 'Done by staff' END),
    done_at = CASE WHEN p_status = 'pending' THEN NULL ELSE now() END
  WHERE id = p_command AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Command not found'; END IF;
END $$;

-- Internal: usage rows written by the screen import or a network system
CREATE OR REPLACE FUNCTION billing.isp_usage_write(p_tenant uuid, p_rows jsonb, p_actor uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb; c uuid; n int := 0; added int := 0; updated int := 0; locked int := 0; skipped jsonb := '[]'::jsonb; per date; gb numeric; ins boolean;
BEGIN
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'No usage rows'; END IF;
  IF jsonb_array_length(p_rows) > 20000 THEN RAISE EXCEPTION 'Send up to 20000 rows at a time'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    n := n + 1;
    SELECT id INTO c FROM billing.isp_connections WHERE tenant_id = p_tenant AND (
      (nullif(trim(r->>'username'), '') IS NOT NULL AND lower(username) = lower(trim(r->>'username')))
      OR (nullif(trim(r->>'device_serial'), '') IS NOT NULL AND lower(device_serial) = lower(trim(r->>'device_serial')))
      OR (nullif(trim(r->>'account_no'), '') IS NOT NULL AND lower(account_no) = lower(trim(r->>'account_no')))
      OR (nullif(trim(r->>'ip_address'), '') IS NOT NULL AND ip_address = trim(r->>'ip_address'))) LIMIT 1;
    BEGIN
      per := date_trunc('month', coalesce((r->>'period')::date, current_date))::date;
      gb := coalesce(nullif(r->>'gb_used', '')::numeric, round(nullif(r->>'bytes', '')::numeric / 1e9, 3));
    EXCEPTION WHEN others THEN per := NULL; gb := NULL;
    END;
    IF c IS NULL OR per IS NULL OR gb IS NULL OR gb < 0 THEN
      skipped := skipped || jsonb_build_object('row', n, 'reason', CASE WHEN c IS NULL THEN 'No connection with that username, serial, account or IP' ELSE 'Check the month and the usage figure' END);
      CONTINUE;
    END IF;
    IF EXISTS (SELECT 1 FROM billing.isp_usage WHERE connection_id = c AND period = per AND invoice_id IS NOT NULL) THEN locked := locked + 1; CONTINUE; END IF;
    -- 'add' mode adds to the month (collectors that send each session); the default replaces the month's figure
    IF lower(coalesce(r->>'mode', '')) = 'add' THEN
      INSERT INTO billing.isp_usage (tenant_id, connection_id, period, gb_used, created_by) VALUES (p_tenant, c, per, gb, p_actor)
      ON CONFLICT (connection_id, period) DO UPDATE SET gb_used = billing.isp_usage.gb_used + EXCLUDED.gb_used, imported_at = now()
      RETURNING (xmax = 0) INTO ins;
    ELSE
      INSERT INTO billing.isp_usage (tenant_id, connection_id, period, gb_used, created_by) VALUES (p_tenant, c, per, gb, p_actor)
      ON CONFLICT (connection_id, period) DO UPDATE SET gb_used = EXCLUDED.gb_used, imported_at = now(), created_by = EXCLUDED.created_by
      RETURNING (xmax = 0) INTO ins;
    END IF;
    IF ins THEN added := added + 1; ELSE updated := updated + 1; END IF;
  END LOOP;
  RETURN jsonb_build_object('rows', n, 'added', added, 'updated', updated, 'already_billed', locked, 'skipped', skipped);
END $$;

-- Internal: a monitoring alert. Down opens an outage on the asset (once); up resolves the ones it opened.
CREATE OR REPLACE FUNCTION billing.isp_alert_take(p_tenant uuid, p_integration uuid, p_row jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a billing.isp_assets; st text := lower(coalesce(p_row->>'state', p_row->>'status', 'down')); key text := nullif(btrim(coalesce(p_row->>'asset', p_row->>'host', p_row->>'device', '')), '');
  o uuid; n int; outcome text; al uuid;
BEGIN
  st := CASE WHEN st IN ('down', 'critical', 'problem', 'offline', 'fail', 'failed') THEN 'down' WHEN st IN ('up', 'ok', 'resolved', 'recovery', 'online') THEN 'up' ELSE 'warning' END;
  IF key IS NOT NULL THEN
    SELECT * INTO a FROM billing.isp_assets WHERE tenant_id = p_tenant AND (lower(name) = lower(key) OR lower(coalesce(serial, '')) = lower(key) OR coalesce(ip_address, '') = key) LIMIT 1;
  END IF;
  IF st = 'down' AND a.id IS NOT NULL THEN
    SELECT id INTO o FROM billing.isp_outages WHERE asset_id = a.id AND resolved_at IS NULL LIMIT 1;
    IF o IS NULL THEN
      SELECT count(*) INTO n FROM billing.isp_connections WHERE tenant_id = p_tenant AND status IN ('active', 'suspended') AND asset_id = a.id;
      INSERT INTO billing.isp_outages (tenant_id, asset_id, area, summary, affected)
        VALUES (p_tenant, a.id, a.area, left('Monitoring: ' || coalesce(nullif(btrim(p_row->>'message'), ''), a.name || ' is down'), 300), n) RETURNING id INTO o;
      UPDATE billing.isp_assets SET status = 'down' WHERE id = a.id;
      outcome := 'outage_opened';
    ELSE outcome := 'already_open';
    END IF;
  ELSIF st = 'up' AND a.id IS NOT NULL THEN
    UPDATE billing.isp_outages SET resolved_at = now() WHERE asset_id = a.id AND resolved_at IS NULL AND summary LIKE 'Monitoring:%' RETURNING id INTO o;
    IF NOT EXISTS (SELECT 1 FROM billing.isp_outages WHERE asset_id = a.id AND resolved_at IS NULL) THEN UPDATE billing.isp_assets SET status = 'up' WHERE id = a.id AND status = 'down'; END IF;
    outcome := CASE WHEN o IS NULL THEN 'nothing_open' ELSE 'outage_resolved' END;
  ELSE
    outcome := CASE WHEN a.id IS NULL THEN 'unknown_asset' ELSE 'logged' END;
  END IF;
  INSERT INTO billing.isp_alerts (tenant_id, integration_id, asset_id, state, message, external_ref, outage_id, outcome)
    VALUES (p_tenant, p_integration, a.id, st, left(p_row->>'message', 500), left(p_row->>'external_ref', 200), o, outcome) RETURNING id INTO al;
  RETURN jsonb_build_object('alert_id', al, 'outcome', outcome, 'outage_id', o);
END $$;

-- Staff can also post an alert from the screen (to test the setup)
CREATE OR REPLACE FUNCTION billing.isp_alert_add(p_tenant uuid, p_row jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN billing.isp_alert_take(p_tenant, NULL, p_row);
END $$;

-- =====================================================================================
-- Numbers, porting, SIMs
-- =====================================================================================
CREATE OR REPLACE FUNCTION billing.isp_numbers_add(p_tenant uuid, p_numbers text[]) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE added int;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF coalesce(array_length(p_numbers, 1), 0) = 0 THEN RAISE EXCEPTION 'Add at least one number'; END IF;
  IF array_length(p_numbers, 1) > 10000 THEN RAISE EXCEPTION 'Add up to 10,000 numbers at a time'; END IF;
  INSERT INTO billing.isp_numbers (tenant_id, number)
    SELECT DISTINCT p_tenant, regexp_replace(x, '[^0-9+]', '', 'g') FROM unnest(p_numbers) x WHERE length(regexp_replace(x, '[^0-9]', '', 'g')) >= 3
  ON CONFLICT (tenant_id, number) DO NOTHING;
  GET DIAGNOSTICS added = ROW_COUNT;
  RETURN jsonb_build_object('added', added, 'given', array_length(p_numbers, 1));
END $$;

-- Add a block of numbers from first to last (up to 10,000)
CREATE OR REPLACE FUNCTION billing.isp_numbers_add_range(p_tenant uuid, p_first text, p_last text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a numeric := regexp_replace(coalesce(p_first, ''), '[^0-9]', '', 'g')::numeric; b numeric := regexp_replace(coalesce(p_last, ''), '[^0-9]', '', 'g')::numeric;
  plus text := CASE WHEN btrim(p_first) LIKE '+%' THEN '+' ELSE '' END; w int := length(regexp_replace(p_first, '[^0-9]', '', 'g'));
BEGIN
  IF b < a OR b - a >= 10000 THEN RAISE EXCEPTION 'Choose a range of up to 10,000 numbers, first to last'; END IF;
  RETURN billing.isp_numbers_add(p_tenant, (SELECT array_agg(plus || lpad(x::text, w, '0')) FROM generate_series(a, b) x));
END $$;

CREATE OR REPLACE FUNCTION billing.isp_number_assign(p_tenant uuid, p_number uuid, p_connection uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_connection IS NULL THEN
    UPDATE billing.isp_numbers SET status = 'quarantine', connection_id = NULL WHERE id = p_number AND tenant_id = p_tenant AND status IN ('assigned', 'reserved');
    IF NOT FOUND THEN RAISE EXCEPTION 'Only an assigned or reserved number can be released'; END IF;
    RETURN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM billing.isp_connections WHERE id = p_connection AND tenant_id = p_tenant AND status <> 'disconnected') THEN RAISE EXCEPTION 'Connection not found'; END IF;
  UPDATE billing.isp_numbers SET status = 'assigned', connection_id = p_connection WHERE id = p_number AND tenant_id = p_tenant AND status IN ('available', 'reserved', 'quarantine');
  IF NOT FOUND THEN RAISE EXCEPTION 'That number is not free'; END IF;
END $$;

CREATE OR REPLACE FUNCTION billing.isp_number_set_status(p_tenant uuid, p_number uuid, p_status text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_status NOT IN ('available', 'reserved', 'quarantine') THEN RAISE EXCEPTION 'Use assign, release or porting for that'; END IF;
  UPDATE billing.isp_numbers SET status = p_status, connection_id = NULL WHERE id = p_number AND tenant_id = p_tenant AND status IN ('available', 'reserved', 'quarantine');
  IF NOT FOUND THEN RAISE EXCEPTION 'Only a free, reserved or resting number can change here'; END IF;
END $$;

CREATE OR REPLACE FUNCTION billing.isp_port_save(p_tenant uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE dir text := p_data->>'direction'; num text := regexp_replace(coalesce(p_data->>'number', ''), '[^0-9+]', '', 'g'); nid uuid; conn uuid := nullif(p_data->>'connection_id', '')::uuid; v uuid;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF dir NOT IN ('in', 'out') THEN RAISE EXCEPTION 'Choose porting in or out'; END IF;
  IF length(num) < 3 THEN RAISE EXCEPTION 'Enter the number'; END IF;
  IF coalesce(btrim(p_data->>'other_operator'), '') = '' THEN RAISE EXCEPTION 'Enter the other operator'; END IF;
  IF conn IS NOT NULL AND NOT EXISTS (SELECT 1 FROM billing.isp_connections WHERE id = conn AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Connection not found'; END IF;
  IF EXISTS (SELECT 1 FROM billing.isp_number_ports WHERE tenant_id = p_tenant AND number = num AND status IN ('requested', 'submitted')) THEN RAISE EXCEPTION 'That number already has a port in progress'; END IF;
  SELECT id INTO nid FROM billing.isp_numbers WHERE tenant_id = p_tenant AND number = num;
  IF dir = 'in' THEN
    IF nid IS NOT NULL AND (SELECT status FROM billing.isp_numbers WHERE id = nid) NOT IN ('ported_out') THEN RAISE EXCEPTION 'That number is already ours'; END IF;
    IF conn IS NULL THEN RAISE EXCEPTION 'Choose the connection the number will be on'; END IF;
    INSERT INTO billing.isp_numbers (tenant_id, number, status, connection_id) VALUES (p_tenant, num, 'porting_in', conn)
      ON CONFLICT (tenant_id, number) DO UPDATE SET status = 'porting_in', connection_id = conn RETURNING id INTO nid;
  ELSE
    IF nid IS NULL OR (SELECT status FROM billing.isp_numbers WHERE id = nid) <> 'assigned' THEN RAISE EXCEPTION 'Only a number in use can port out'; END IF;
    conn := (SELECT connection_id FROM billing.isp_numbers WHERE id = nid);
    UPDATE billing.isp_numbers SET status = 'porting_out' WHERE id = nid;
  END IF;
  INSERT INTO billing.isp_number_ports (tenant_id, number, number_id, direction, other_operator, account_ref, connection_id, due_on, created_by)
    VALUES (p_tenant, num, nid, dir, btrim(p_data->>'other_operator'), nullif(btrim(p_data->>'account_ref'), ''), conn, nullif(p_data->>'due_on', '')::date, auth.uid())
    RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION billing.isp_port_set_status(p_tenant uuid, p_port uuid, p_status text, p_reason text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p billing.isp_number_ports;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO p FROM billing.isp_number_ports WHERE id = p_port AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Port not found'; END IF;
  IF p.status IN ('completed', 'rejected', 'cancelled') THEN RAISE EXCEPTION 'This port is already closed'; END IF;
  IF p_status NOT IN ('submitted', 'completed', 'rejected', 'cancelled') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  UPDATE billing.isp_number_ports SET status = p_status, reason = nullif(btrim(p_reason), ''), completed_on = CASE WHEN p_status = 'completed' THEN current_date END WHERE id = p.id;
  IF p_status = 'completed' THEN
    UPDATE billing.isp_numbers SET status = CASE WHEN p.direction = 'in' THEN 'assigned' ELSE 'ported_out' END,
      connection_id = CASE WHEN p.direction = 'in' THEN p.connection_id END WHERE id = p.number_id;
    UPDATE billing.isp_sims SET number_id = NULL WHERE number_id = p.number_id AND p.direction = 'out';
  ELSIF p_status IN ('rejected', 'cancelled') THEN
    IF p.direction = 'in' THEN DELETE FROM billing.isp_numbers WHERE id = p.number_id AND status = 'porting_in';
    ELSE UPDATE billing.isp_numbers SET status = 'assigned' WHERE id = p.number_id AND status = 'porting_out'; END IF;
  END IF;
END $$;

-- Rows: [{iccid, imsi, kind physical|esim, activation_code}]
CREATE OR REPLACE FUNCTION billing.isp_sims_add(p_tenant uuid, p_rows jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE added int;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'Add at least one SIM'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_rows) r WHERE regexp_replace(coalesce(r->>'iccid', ''), '[^0-9A-Fa-f]', '', 'g') !~ '^[0-9A-Fa-f]{18,22}$') THEN
    RAISE EXCEPTION 'Each SIM needs its ICCID (18 to 22 characters on the card)';
  END IF;
  INSERT INTO billing.isp_sims (tenant_id, iccid, imsi, kind, activation_code)
    SELECT p_tenant, upper(regexp_replace(r->>'iccid', '[^0-9A-Fa-f]', '', 'g')), nullif(btrim(r->>'imsi'), ''),
      CASE WHEN lower(coalesce(r->>'kind', '')) IN ('esim', 'e-sim', 'e') THEN 'esim' ELSE 'physical' END, nullif(btrim(r->>'activation_code'), '')
    FROM jsonb_array_elements(p_rows) r
  ON CONFLICT (tenant_id, iccid) DO NOTHING;
  GET DIAGNOSTICS added = ROW_COUNT;
  RETURN jsonb_build_object('added', added, 'given', jsonb_array_length(p_rows));
END $$;

CREATE OR REPLACE FUNCTION billing.isp_sim_assign(p_tenant uuid, p_sim uuid, p_connection uuid, p_number uuid DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM billing.isp_connections WHERE id = p_connection AND tenant_id = p_tenant AND status <> 'disconnected') THEN RAISE EXCEPTION 'Connection not found'; END IF;
  IF p_number IS NOT NULL AND NOT EXISTS (SELECT 1 FROM billing.isp_numbers WHERE id = p_number AND tenant_id = p_tenant AND connection_id = p_connection AND status IN ('assigned', 'porting_in')) THEN
    RAISE EXCEPTION 'Assign the number to this connection first';
  END IF;
  UPDATE billing.isp_sims SET status = 'assigned', connection_id = p_connection, number_id = p_number WHERE id = p_sim AND tenant_id = p_tenant AND status = 'in_stock';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only a SIM in stock can be given out'; END IF;
END $$;

CREATE OR REPLACE FUNCTION billing.isp_sim_set_status(p_tenant uuid, p_sim uuid, p_status text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_status NOT IN ('active', 'suspended', 'lost', 'retired', 'in_stock') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  UPDATE billing.isp_sims SET status = p_status,
    connection_id = CASE WHEN p_status IN ('in_stock', 'retired') THEN NULL ELSE connection_id END,
    number_id = CASE WHEN p_status IN ('in_stock', 'retired', 'lost') THEN NULL ELSE number_id END
  WHERE id = p_sim AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'SIM not found'; END IF;
END $$;

-- =====================================================================================
-- Call records: import, rate, bill
-- =====================================================================================
CREATE OR REPLACE FUNCTION billing.isp_rate_card_save(p_tenant uuid, p_id uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; k text := coalesce(nullif(p_data->>'kind', ''), 'voice');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Name the rate, for example Local mobile'; END IF;
  IF k NOT IN ('voice', 'sms') THEN RAISE EXCEPTION 'Choose calls or texts'; END IF;
  IF v IS NULL THEN
    INSERT INTO billing.isp_rate_cards (tenant_id, name, kind) VALUES (p_tenant, btrim(p_data->>'name'), k) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM billing.isp_rate_cards WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Rate not found';
  END IF;
  UPDATE billing.isp_rate_cards SET name = btrim(p_data->>'name'), kind = k, prefix = regexp_replace(coalesce(p_data->>'prefix', ''), '[^0-9+]', '', 'g'),
    per_minute = coalesce(nullif(p_data->>'per_minute', '')::numeric, 0), per_sms = coalesce(nullif(p_data->>'per_sms', '')::numeric, 0),
    connection_fee = coalesce(nullif(p_data->>'connection_fee', '')::numeric, 0), increment_seconds = coalesce(nullif(p_data->>'increment_seconds', '')::int, 60),
    is_active = coalesce((p_data->>'is_active')::boolean, true)
  WHERE id = v;
  RETURN v;
END $$;

-- Internal: rows [{a_number (our number) or username/account_no, b_number, kind voice|sms, started_at, seconds, external_ref}]
CREATE OR REPLACE FUNCTION billing.isp_cdr_write(p_tenant uuid, p_rows jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb; c uuid; n int := 0; added int := 0; dup int := 0; skipped jsonb := '[]'; a text; k text;
BEGIN
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'No call records'; END IF;
  IF jsonb_array_length(p_rows) > 50000 THEN RAISE EXCEPTION 'Send up to 50,000 records at a time'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    n := n + 1; c := NULL;
    a := regexp_replace(coalesce(r->>'a_number', r->>'from', ''), '[^0-9+]', '', 'g');
    IF a <> '' THEN SELECT connection_id INTO c FROM billing.isp_numbers WHERE tenant_id = p_tenant AND number = a AND connection_id IS NOT NULL; END IF;
    IF c IS NULL AND nullif(btrim(coalesce(r->>'username', r->>'account_no', '')), '') IS NOT NULL THEN
      SELECT id INTO c FROM billing.isp_connections WHERE tenant_id = p_tenant
        AND (lower(username) = lower(btrim(r->>'username')) OR lower(account_no) = lower(btrim(r->>'account_no'))) LIMIT 1;
    END IF;
    k := CASE WHEN lower(coalesce(r->>'kind', r->>'type', 'voice')) IN ('sms', 'text', 'message') THEN 'sms' ELSE 'voice' END;
    IF c IS NULL OR nullif(regexp_replace(coalesce(r->>'b_number', r->>'to', ''), '[^0-9+]', '', 'g'), '') IS NULL THEN
      skipped := skipped || jsonb_build_object('row', n, 'reason', CASE WHEN c IS NULL THEN 'Calling number is not on any line' ELSE 'No number called' END);
      CONTINUE;
    END IF;
    BEGIN
      INSERT INTO billing.isp_cdrs (tenant_id, connection_id, kind, a_number, b_number, started_at, seconds, external_ref)
        VALUES (p_tenant, c, k, nullif(a, ''), regexp_replace(coalesce(r->>'b_number', r->>'to'), '[^0-9+]', '', 'g'), (r->>'started_at')::timestamptz,
          CASE WHEN k = 'sms' THEN 0 ELSE coalesce(nullif(r->>'seconds', '')::int, 0) END, nullif(btrim(r->>'external_ref'), ''))
      ON CONFLICT (tenant_id, external_ref) WHERE external_ref IS NOT NULL DO NOTHING;
      IF FOUND THEN added := added + 1; ELSE dup := dup + 1; END IF;
    EXCEPTION WHEN invalid_datetime_format OR datetime_field_overflow OR invalid_text_representation OR not_null_violation OR check_violation THEN
      skipped := skipped || jsonb_build_object('row', n, 'reason', 'Check the start time and seconds');
    END;
  END LOOP;
  RETURN jsonb_build_object('rows', n, 'added', added, 'duplicates', dup, 'skipped', skipped);
END $$;

CREATE OR REPLACE FUNCTION billing.isp_cdr_import(p_tenant uuid, p_rows jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN billing.isp_cdr_write(p_tenant, p_rows);
END $$;

-- Price every unpriced record by the longest matching prefix of the number called
CREATE OR REPLACE FUNCTION billing.isp_cdr_rate(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE rated int; unrated int;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  WITH pick AS (
    SELECT d.id AS cdr_id, (SELECT rc.id FROM billing.isp_rate_cards rc WHERE rc.tenant_id = p_tenant AND rc.is_active AND rc.kind = d.kind
        AND d.b_number LIKE rc.prefix || '%' ORDER BY length(rc.prefix) DESC LIMIT 1) AS card
    FROM billing.isp_cdrs d WHERE d.tenant_id = p_tenant AND d.rated_at IS NULL AND d.invoice_id IS NULL
  )
  UPDATE billing.isp_cdrs d SET rate_card_id = rc.id, rated_at = now(),
    cost = round(CASE WHEN d.kind = 'sms' THEN rc.per_sms + rc.connection_fee
      ELSE CASE WHEN d.seconds = 0 THEN 0 ELSE rc.connection_fee + ceil(d.seconds::numeric / rc.increment_seconds) * rc.increment_seconds / 60.0 * rc.per_minute END END, 4)
  FROM pick JOIN billing.isp_rate_cards rc ON rc.id = pick.card
  WHERE d.id = pick.cdr_id;
  GET DIAGNOSTICS rated = ROW_COUNT;
  SELECT count(*) INTO unrated FROM billing.isp_cdrs WHERE tenant_id = p_tenant AND rated_at IS NULL;
  RETURN jsonb_build_object('rated', rated, 'no_rate', unrated);
END $$;

-- One invoice per line for a month's priced calls and texts; never billed twice
CREATE OR REPLACE FUNCTION billing.isp_cdr_bill(p_tenant uuid, p_period date) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE per date := date_trunc('month', p_period)::date; g record; inv uuid; cnt int := 0; total numeric := 0; due int;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM billing.isp_cdr_rate(p_tenant);
  due := coalesce((billing.settings_for(p_tenant)).due_days, 14);
  FOR g IN SELECT d.connection_id, c.customer_id, c.account_no, c.username,
      sum(d.cost) FILTER (WHERE d.kind = 'voice') AS voice_cost, sum(ceil(d.seconds / 60.0)) FILTER (WHERE d.kind = 'voice') AS minutes,
      sum(d.cost) FILTER (WHERE d.kind = 'sms') AS sms_cost, count(*) FILTER (WHERE d.kind = 'sms') AS texts
    FROM billing.isp_cdrs d JOIN billing.isp_connections c ON c.id = d.connection_id
    WHERE d.tenant_id = p_tenant AND d.rated_at IS NOT NULL AND d.invoice_id IS NULL AND d.started_at >= per AND d.started_at < per + interval '1 month'
    GROUP BY d.connection_id, c.customer_id, c.account_no, c.username
    HAVING sum(d.cost) > 0 LOOP
    inv := accounting.issue_invoice_from_lines(p_tenant, g.customer_id, current_date, current_date + due, NULL, NULL, NULL,
      (SELECT jsonb_agg(x) FROM (
        SELECT jsonb_build_object('description', format('Calls %s (%s minutes)', to_char(per, 'Mon YYYY'), coalesce(g.minutes, 0)), 'quantity', 1, 'unit_price', round(g.voice_cost, 2)) x WHERE coalesce(g.voice_cost, 0) > 0
        UNION ALL SELECT jsonb_build_object('description', format('Texts %s (%s sent)', to_char(per, 'Mon YYYY'), g.texts), 'quantity', 1, 'unit_price', round(g.sms_cost, 2)) WHERE coalesce(g.sms_cost, 0) > 0) q),
      'Calls and texts ' || to_char(per, 'Mon YYYY') || coalesce(' for ' || coalesce(g.account_no, g.username), ''), true);
    UPDATE billing.isp_cdrs SET invoice_id = inv WHERE connection_id = g.connection_id AND rated_at IS NOT NULL AND invoice_id IS NULL
      AND started_at >= per AND started_at < per + interval '1 month';
    cnt := cnt + 1; total := total + round(coalesce(g.voice_cost, 0), 2) + round(coalesce(g.sms_cost, 0), 2);
  END LOOP;
  RETURN jsonb_build_object('period', per, 'invoices', cnt, 'total', total);
END $$;

-- =====================================================================================
-- IP pools
-- =====================================================================================
CREATE OR REPLACE FUNCTION billing.isp_ip_pool_save(p_tenant uuid, p_id uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; net cidr; gw inet;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Name the pool'; END IF;
  BEGIN net := (p_data->>'cidr')::cidr; gw := nullif(p_data->>'gateway', '')::inet;
  EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter the range like 100.64.0.0/22 and the gateway like 100.64.0.1'; END;
  IF net IS NULL THEN RAISE EXCEPTION 'Enter the range like 100.64.0.0/22'; END IF;
  IF family(net) = 4 AND masklen(net) < 16 THEN RAISE EXCEPTION 'Use ranges of /16 or smaller'; END IF;
  IF gw IS NOT NULL AND NOT gw << net THEN RAISE EXCEPTION 'The gateway must be inside the range'; END IF;
  IF EXISTS (SELECT 1 FROM billing.isp_ip_pools WHERE tenant_id = p_tenant AND id IS DISTINCT FROM v AND (cidr && net)) THEN RAISE EXCEPTION 'That range overlaps another pool'; END IF;
  IF v IS NULL THEN
    INSERT INTO billing.isp_ip_pools (tenant_id, name, cidr) VALUES (p_tenant, btrim(p_data->>'name'), net) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM billing.isp_ip_pools WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pool not found';
  ELSIF EXISTS (SELECT 1 FROM billing.isp_ip_assignments WHERE pool_id = v AND NOT ip << net) THEN RAISE EXCEPTION 'Some addresses in use would fall outside the new range';
  END IF;
  UPDATE billing.isp_ip_pools SET name = btrim(p_data->>'name'), cidr = net, gateway = gw, dns = nullif(btrim(p_data->>'dns'), ''), notes = nullif(btrim(p_data->>'notes'), '')
  WHERE id = v;
  RETURN v;
END $$;

-- Give a line an address: the one asked for, or the next free one (skipping network, broadcast and gateway)
CREATE OR REPLACE FUNCTION billing.isp_ip_assign(p_tenant uuid, p_pool uuid, p_connection uuid, p_ip text DEFAULT NULL) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pool billing.isp_ip_pools; v_ip inet; size bigint;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO pool FROM billing.isp_ip_pools WHERE id = p_pool AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pool not found'; END IF;
  IF p_connection IS NOT NULL AND NOT EXISTS (SELECT 1 FROM billing.isp_connections WHERE id = p_connection AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Connection not found'; END IF;
  IF nullif(btrim(p_ip), '') IS NOT NULL THEN
    BEGIN v_ip := host(btrim(p_ip)::inet)::inet; EXCEPTION WHEN others THEN RAISE EXCEPTION 'That address doesn''t look right'; END;
    IF NOT v_ip << pool.cidr THEN RAISE EXCEPTION 'That address is not in this pool'; END IF;
    IF EXISTS (SELECT 1 FROM billing.isp_ip_assignments WHERE tenant_id = p_tenant AND host(isp_ip_assignments.ip) = host(v_ip)) THEN RAISE EXCEPTION 'That address is already in use'; END IF;
  ELSE
    size := CASE WHEN family(pool.cidr) = 4 THEN power(2, 32 - masklen(pool.cidr))::bigint ELSE 65536 END;
    SELECT (network(pool.cidr) + o)::inet INTO v_ip FROM generate_series(1, least(size - 2, 65534)) o
      WHERE host((network(pool.cidr) + o)::inet) IS DISTINCT FROM host(pool.gateway)
        AND NOT EXISTS (SELECT 1 FROM billing.isp_ip_assignments a WHERE a.pool_id = pool.id AND host(a.ip) = host((network(pool.cidr) + o)::inet))
      ORDER BY o LIMIT 1;
    IF v_ip IS NULL THEN RAISE EXCEPTION 'This pool is full'; END IF;
    v_ip := host(v_ip)::inet;
  END IF;
  INSERT INTO billing.isp_ip_assignments (tenant_id, pool_id, ip, connection_id) VALUES (p_tenant, pool.id, v_ip, p_connection);
  IF p_connection IS NOT NULL THEN UPDATE billing.isp_connections SET ip_address = host(v_ip) WHERE id = p_connection; END IF;
  RETURN host(v_ip);
END $$;

CREATE OR REPLACE FUNCTION billing.isp_ip_release(p_tenant uuid, p_assignment uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a billing.isp_ip_assignments;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM billing.isp_ip_assignments WHERE id = p_assignment AND tenant_id = p_tenant RETURNING * INTO a;
  IF NOT FOUND THEN RAISE EXCEPTION 'Address not found'; END IF;
  IF a.connection_id IS NOT NULL THEN UPDATE billing.isp_connections SET ip_address = NULL WHERE id = a.connection_id AND ip_address = host(a.ip); END IF;
END $$;

-- =====================================================================================
-- Regulator return and telecom taxes
-- =====================================================================================
CREATE OR REPLACE FUNCTION billing.isp_tax_rate_save(p_tenant uuid, p_id uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(btrim(p_data->>'name'), '') = '' OR nullif(p_data->>'pct', '') IS NULL THEN RAISE EXCEPTION 'Enter the levy name and its percentage'; END IF;
  IF v IS NULL THEN
    INSERT INTO billing.isp_tax_rates (tenant_id, name, pct) VALUES (p_tenant, btrim(p_data->>'name'), (p_data->>'pct')::numeric) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM billing.isp_tax_rates WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Levy not found';
  END IF;
  UPDATE billing.isp_tax_rates SET name = btrim(p_data->>'name'), pct = (p_data->>'pct')::numeric, basis = coalesce(nullif(p_data->>'basis', ''), 'service_revenue'),
    is_active = coalesce((p_data->>'is_active')::boolean, true) WHERE id = v;
  RETURN v;
END $$;

-- Figures most telecom regulators ask for, for any period. Revenue is invoices (before tax, in base currency)
-- to customers who have a line; voice revenue is call and text invoices; data revenue is the rest.
CREATE OR REPLACE FUNCTION billing.isp_regulator_return(p_tenant uuid, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE rev numeric; voice_rev numeric; lines jsonb; figures jsonb; taxes jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a start date on or before the end date'; END IF;
  SELECT coalesce(sum(round(i.subtotal * coalesce(i.exchange_rate, 1), 2)), 0) INTO rev FROM accounting.invoices i
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date BETWEEN p_from AND p_to
      AND EXISTS (SELECT 1 FROM billing.isp_connections c WHERE c.customer_id = i.customer_id AND c.tenant_id = p_tenant);
  SELECT coalesce(sum(round(i.subtotal * coalesce(i.exchange_rate, 1), 2)), 0) INTO voice_rev FROM accounting.invoices i
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date BETWEEN p_from AND p_to
      AND EXISTS (SELECT 1 FROM billing.isp_cdrs d WHERE d.invoice_id = i.id);
  SELECT jsonb_agg(x ORDER BY x->>'technology', x->>'area') INTO lines FROM (
    SELECT jsonb_build_object('technology', coalesce(p.technology, 'Not set'), 'area', coalesce(c.area, 'Not set'),
      'active', count(*) FILTER (WHERE c.status = 'active'), 'suspended', count(*) FILTER (WHERE c.status = 'suspended')) x
    FROM billing.isp_connections c LEFT JOIN billing.isp_plans p ON p.id = c.isp_plan_id
    WHERE c.tenant_id = p_tenant AND c.status IN ('active', 'suspended') GROUP BY coalesce(p.technology, 'Not set'), coalesce(c.area, 'Not set')) q;
  figures := jsonb_build_object(
    'period_start', p_from, 'period_end', p_to, 'currency', accounting.base_currency(p_tenant),
    'lines_by_technology_and_area', coalesce(lines, '[]'),
    'active_lines', (SELECT count(*) FROM billing.isp_connections WHERE tenant_id = p_tenant AND status = 'active'),
    'suspended_lines', (SELECT count(*) FROM billing.isp_connections WHERE tenant_id = p_tenant AND status = 'suspended'),
    'new_lines', (SELECT count(*) FROM billing.isp_connections WHERE tenant_id = p_tenant AND coalesce(installed_on, created_at::date) BETWEEN p_from AND p_to),
    'disconnections', (SELECT count(*) FROM billing.isp_events WHERE tenant_id = p_tenant AND kind = 'disconnected' AND at::date BETWEEN p_from AND p_to),
    'data_used_gb', (SELECT coalesce(sum(gb_used), 0) FROM billing.isp_usage WHERE tenant_id = p_tenant AND period BETWEEN date_trunc('month', p_from)::date AND p_to),
    'voice_minutes', (SELECT coalesce(sum(ceil(seconds / 60.0)), 0) FROM billing.isp_cdrs WHERE tenant_id = p_tenant AND kind = 'voice' AND started_at::date BETWEEN p_from AND p_to),
    'texts_sent', (SELECT count(*) FROM billing.isp_cdrs WHERE tenant_id = p_tenant AND kind = 'sms' AND started_at::date BETWEEN p_from AND p_to),
    'numbers_in_use', (SELECT count(*) FROM billing.isp_numbers WHERE tenant_id = p_tenant AND status = 'assigned'),
    'ported_in', (SELECT count(*) FROM billing.isp_number_ports WHERE tenant_id = p_tenant AND direction = 'in' AND status = 'completed' AND completed_on BETWEEN p_from AND p_to),
    'ported_out', (SELECT count(*) FROM billing.isp_number_ports WHERE tenant_id = p_tenant AND direction = 'out' AND status = 'completed' AND completed_on BETWEEN p_from AND p_to),
    'sims_active', (SELECT count(*) FROM billing.isp_sims WHERE tenant_id = p_tenant AND status IN ('assigned', 'active')),
    'outages', (SELECT count(*) FROM billing.isp_outages WHERE tenant_id = p_tenant AND started_at::date BETWEEN p_from AND p_to),
    'outage_hours', (SELECT coalesce(round(sum(extract(epoch FROM coalesce(resolved_at, now()) - started_at)) / 3600, 1), 0) FROM billing.isp_outages WHERE tenant_id = p_tenant AND started_at::date BETWEEN p_from AND p_to),
    'subscribers_affected', (SELECT coalesce(sum(affected), 0) FROM billing.isp_outages WHERE tenant_id = p_tenant AND started_at::date BETWEEN p_from AND p_to),
    'service_revenue', rev, 'voice_revenue', voice_rev, 'data_revenue', rev - voice_rev);
  SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'pct', t.pct, 'basis', t.basis,
      'base', CASE t.basis WHEN 'voice_revenue' THEN voice_rev WHEN 'data_revenue' THEN rev - voice_rev ELSE rev END,
      'amount', round(CASE t.basis WHEN 'voice_revenue' THEN voice_rev WHEN 'data_revenue' THEN rev - voice_rev ELSE rev END * t.pct / 100, 2)) ORDER BY t.name)
    INTO taxes FROM billing.isp_tax_rates t WHERE t.tenant_id = p_tenant AND t.is_active;
  RETURN figures || jsonb_build_object('taxes', coalesce(taxes, '[]'),
    'tax_total', coalesce((SELECT sum((x->>'amount')::numeric) FROM jsonb_array_elements(coalesce(taxes, '[]')) x), 0));
END $$;

CREATE OR REPLACE FUNCTION billing.isp_regulator_file(p_tenant uuid, p_from date, p_to date, p_reference text DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  INSERT INTO billing.isp_regulator_filings (tenant_id, period_start, period_end, figures, reference, filed_by)
    VALUES (p_tenant, p_from, p_to, billing.isp_regulator_return(p_tenant, p_from, p_to), nullif(btrim(p_reference), ''), auth.uid()) RETURNING id INTO v;
  RETURN v;
END $$;

-- =====================================================================================
-- Self-service usage page
-- =====================================================================================
CREATE OR REPLACE FUNCTION billing.isp_portal_link(p_tenant uuid, p_connection uuid, p_new boolean DEFAULT false) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE tok text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT portal_token INTO tok FROM billing.isp_connections WHERE id = p_connection AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Connection not found'; END IF;
  IF tok IS NULL OR p_new THEN
    tok := encode(extensions.gen_random_bytes(32), 'hex');
    UPDATE billing.isp_connections SET portal_token = tok WHERE id = p_connection;
  END IF;
  RETURN tok;
END $$;

CREATE OR REPLACE FUNCTION marketing.isp_usage_portal(p_token text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c billing.isp_connections; p billing.isp_plans; per date := date_trunc('month', current_date)::date;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'This link is not available'; END IF;
  SELECT * INTO c FROM billing.isp_connections WHERE portal_token = p_token AND status <> 'disconnected';
  IF NOT FOUND THEN RAISE EXCEPTION 'This link is not available'; END IF;
  SELECT * INTO p FROM billing.isp_plans WHERE id = c.isp_plan_id;
  RETURN jsonb_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = c.tenant_id), 'currency', accounting.base_currency(c.tenant_id),
    'customer', (SELECT name FROM accounting.customers WHERE id = c.customer_id), 'account_no', c.account_no, 'address', c.address, 'status', c.status,
    'plan', CASE WHEN p.id IS NOT NULL THEN jsonb_build_object('name', p.name, 'technology', p.technology, 'down_mbps', p.down_mbps, 'up_mbps', p.up_mbps,
      'data_cap_gb', p.data_cap_gb, 'overage_per_gb', p.overage_per_gb) END,
    'usage', coalesce((SELECT jsonb_agg(jsonb_build_object('period', u.period, 'gb_used', u.gb_used, 'overage_gb', u.overage_gb, 'overage_amount', u.overage_amount) ORDER BY u.period DESC)
      FROM (SELECT * FROM billing.isp_usage WHERE connection_id = c.id ORDER BY period DESC LIMIT 12) u), '[]'),
    'this_month', jsonb_build_object(
      'gb_used', (SELECT gb_used FROM billing.isp_usage WHERE connection_id = c.id AND period = per),
      'call_minutes', (SELECT coalesce(sum(ceil(seconds / 60.0)), 0) FROM billing.isp_cdrs WHERE connection_id = c.id AND kind = 'voice' AND started_at >= per),
      'texts', (SELECT count(*) FROM billing.isp_cdrs WHERE connection_id = c.id AND kind = 'sms' AND started_at >= per),
      'call_and_text_charges', (SELECT coalesce(round(sum(cost), 2), 0) FROM billing.isp_cdrs WHERE connection_id = c.id AND started_at >= per)),
    'numbers', coalesce((SELECT jsonb_agg(number ORDER BY number) FROM billing.isp_numbers WHERE connection_id = c.id AND status = 'assigned'), '[]'),
    'bills', coalesce((SELECT jsonb_agg(jsonb_build_object('number', i.invoice_number, 'date', i.invoice_date, 'due_date', i.due_date, 'amount', i.amount,
        'left_to_pay', i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 'status', i.status) ORDER BY i.invoice_date DESC)
      FROM (SELECT * FROM accounting.invoices WHERE tenant_id = c.tenant_id AND customer_id = c.customer_id AND status IN ('sent', 'partial', 'paid') ORDER BY invoice_date DESC LIMIT 12) i), '[]'),
    'outages', coalesce((SELECT jsonb_agg(jsonb_build_object('summary', o.summary, 'started_at', o.started_at) ORDER BY o.started_at DESC)
      FROM billing.isp_outages o WHERE o.tenant_id = c.tenant_id AND o.resolved_at IS NULL
        AND (o.asset_id = c.asset_id OR (o.area IS NOT NULL AND lower(o.area) = lower(coalesce(c.area, ''))))), '[]'));
END $$;

-- =====================================================================================
-- Public webhook for network systems (via /api/isp/network)
--   {"action":"commands"}                         -> pending suspend/restore commands (marked sent)
--   {"action":"ack","results":[{"id","ok","message"}]}
--   {"action":"usage","rows":[...]}               -> monthly usage (mode "add" adds to the month)
--   {"action":"cdr","rows":[...]}                 -> call and text records
--   {"action":"alert", "asset","state","message"} -> opens or resolves an outage
-- =====================================================================================
CREATE OR REPLACE FUNCTION marketing.isp_network_inbound(p_token text, p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE i billing.isp_integrations; act text := lower(coalesce(p_payload->>'action', '')); res jsonb; r jsonb; n int := 0;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{48}$' THEN RAISE EXCEPTION 'Unknown connection' USING ERRCODE = '28000'; END IF;
  SELECT * INTO i FROM billing.isp_integrations WHERE token = p_token AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Unknown connection' USING ERRCODE = '28000'; END IF;
  IF act = 'commands' THEN
    WITH picked AS (
      UPDATE billing.isp_network_commands SET status = 'sent', sent_at = now(), integration_id = i.id
      WHERE id IN (SELECT id FROM billing.isp_network_commands WHERE tenant_id = i.tenant_id AND status = 'pending' ORDER BY created_at LIMIT 200 FOR UPDATE SKIP LOCKED)
      RETURNING id, action, username, ip_address, mac_address, device_serial, created_at)
    SELECT coalesce(jsonb_agg(to_jsonb(picked) ORDER BY created_at), '[]') INTO res FROM picked;
    res := jsonb_build_object('commands', res);
  ELSIF act = 'ack' THEN
    FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'results', '[]')) LOOP
      UPDATE billing.isp_network_commands SET status = CASE WHEN coalesce((r->>'ok')::boolean, false) THEN 'done' ELSE 'failed' END,
        result = left(r->>'message', 500), done_at = now()
      WHERE id = nullif(r->>'id', '')::uuid AND tenant_id = i.tenant_id AND status IN ('sent', 'pending');
      IF FOUND THEN n := n + 1; END IF;
    END LOOP;
    res := jsonb_build_object('confirmed', n);
  ELSIF act = 'usage' THEN
    res := billing.isp_usage_write(i.tenant_id, coalesce(p_payload->'rows', '[]'), NULL);
  ELSIF act = 'cdr' THEN
    res := billing.isp_cdr_write(i.tenant_id, coalesce(p_payload->'rows', '[]'));
  ELSIF act = 'alert' THEN
    res := billing.isp_alert_take(i.tenant_id, i.id, p_payload);
  ELSE
    RAISE EXCEPTION 'Unknown action. Use commands, ack, usage, cdr or alert.';
  END IF;
  UPDATE billing.isp_integrations SET last_at = now(), received = received + 1 WHERE id = i.id;
  RETURN res;
END $$;

-- =====================================================================================
-- Screen data
-- =====================================================================================
CREATE OR REPLACE FUNCTION billing.isp_telecom(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE mgr boolean := billing.is_member(p_tenant) AND EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin'));
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'connections', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', cu.name, 'account_no', c.account_no, 'username', c.username, 'address', c.address,
        'status', c.status, 'ip_address', c.ip_address, 'has_portal', c.portal_token IS NOT NULL) ORDER BY cu.name)
      FROM billing.isp_connections c JOIN accounting.customers cu ON cu.id = c.customer_id WHERE c.tenant_id = p_tenant AND c.status <> 'disconnected'), '[]'),
    'integrations', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name, 'kind', x.kind, 'is_active', x.is_active, 'last_at', x.last_at, 'received', x.received,
        'token', CASE WHEN mgr THEN x.token END) ORDER BY x.name) FROM billing.isp_integrations x WHERE x.tenant_id = p_tenant), '[]'),
    'commands', coalesce((SELECT jsonb_agg(to_jsonb(m) || jsonb_build_object('customer', (SELECT cu.name FROM billing.isp_connections c JOIN accounting.customers cu ON cu.id = c.customer_id WHERE c.id = m.connection_id)) ORDER BY m.created_at DESC)
      FROM (SELECT * FROM billing.isp_network_commands WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 100) m), '[]'),
    'alerts', coalesce((SELECT jsonb_agg(to_jsonb(a) || jsonb_build_object('asset', (SELECT name FROM billing.isp_assets WHERE id = a.asset_id)) ORDER BY a.received_at DESC)
      FROM (SELECT * FROM billing.isp_alerts WHERE tenant_id = p_tenant ORDER BY received_at DESC LIMIT 100) a), '[]'),
    'numbers', coalesce((SELECT jsonb_agg(to_jsonb(n) || jsonb_build_object('customer', (SELECT cu.name FROM billing.isp_connections c JOIN accounting.customers cu ON cu.id = c.customer_id WHERE c.id = n.connection_id)) ORDER BY n.number)
      FROM (SELECT * FROM billing.isp_numbers WHERE tenant_id = p_tenant ORDER BY number LIMIT 2000) n), '[]'),
    'ports', coalesce((SELECT jsonb_agg(to_jsonb(p) ORDER BY p.created_at DESC) FROM billing.isp_number_ports p WHERE p.tenant_id = p_tenant), '[]'),
    'sims', coalesce((SELECT jsonb_agg(to_jsonb(s) - 'activation_code' || jsonb_build_object('has_activation_code', s.activation_code IS NOT NULL,
        'number', (SELECT number FROM billing.isp_numbers WHERE id = s.number_id),
        'customer', (SELECT cu.name FROM billing.isp_connections c JOIN accounting.customers cu ON cu.id = c.customer_id WHERE c.id = s.connection_id)) ORDER BY s.created_at DESC)
      FROM (SELECT * FROM billing.isp_sims WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 2000) s), '[]'),
    'rate_cards', coalesce((SELECT jsonb_agg(to_jsonb(r) ORDER BY r.kind, r.prefix) FROM billing.isp_rate_cards r WHERE r.tenant_id = p_tenant), '[]'),
    'cdr_summary', coalesce((SELECT jsonb_agg(jsonb_build_object('month', m, 'records', n, 'unrated', ur, 'unbilled_cost', uc, 'billed', b) ORDER BY m DESC) FROM (
      SELECT to_char(date_trunc('month', started_at), 'YYYY-MM') m, count(*) n, count(*) FILTER (WHERE rated_at IS NULL) ur,
        round(coalesce(sum(cost) FILTER (WHERE invoice_id IS NULL), 0), 2) uc, count(*) FILTER (WHERE invoice_id IS NOT NULL) b
      FROM billing.isp_cdrs WHERE tenant_id = p_tenant GROUP BY 1 ORDER BY 1 DESC LIMIT 12) q), '[]'),
    'pools', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'cidr', p.cidr::text, 'gateway', host(p.gateway), 'dns', p.dns,
        'size', CASE WHEN family(p.cidr) = 4 THEN power(2, 32 - masklen(p.cidr))::bigint - 2 END,
        'used', (SELECT count(*) FROM billing.isp_ip_assignments a WHERE a.pool_id = p.id),
        'assignments', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'ip', host(a.ip), 'connection_id', a.connection_id,
            'customer', (SELECT cu.name FROM billing.isp_connections c JOIN accounting.customers cu ON cu.id = c.customer_id WHERE c.id = a.connection_id)) ORDER BY a.ip)
          FROM billing.isp_ip_assignments a WHERE a.pool_id = p.id), '[]')) ORDER BY p.name) FROM billing.isp_ip_pools p WHERE p.tenant_id = p_tenant), '[]'),
    'tax_rates', coalesce((SELECT jsonb_agg(to_jsonb(t) ORDER BY t.name) FROM billing.isp_tax_rates t WHERE t.tenant_id = p_tenant), '[]'),
    'filings', coalesce((SELECT jsonb_agg(jsonb_build_object('id', f.id, 'period_start', f.period_start, 'period_end', f.period_end, 'reference', f.reference, 'filed_at', f.filed_at, 'figures', f.figures) ORDER BY f.filed_at DESC)
      FROM billing.isp_regulator_filings f WHERE f.tenant_id = p_tenant), '[]'));
END $$;

-- =====================================================================================
-- Grants
-- =====================================================================================
DO $$ DECLARE f text; BEGIN
  FOR f IN SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'billing' AND p.proname IN ('isp_integration_save','isp_command_set','isp_alert_add','isp_numbers_add','isp_numbers_add_range',
      'isp_number_assign','isp_number_set_status','isp_port_save','isp_port_set_status','isp_sims_add','isp_sim_assign','isp_sim_set_status',
      'isp_rate_card_save','isp_cdr_import','isp_cdr_rate','isp_cdr_bill','isp_ip_pool_save','isp_ip_assign','isp_ip_release',
      'isp_tax_rate_save','isp_regulator_return','isp_regulator_file','isp_portal_link','isp_telecom')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
  FOR f IN SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'billing' AND p.proname IN ('isp_queue_command','isp_usage_write','isp_alert_take','isp_cdr_write')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION marketing.isp_usage_portal(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION marketing.isp_usage_portal(text) TO anon, authenticated;
REVOKE ALL ON FUNCTION marketing.isp_network_inbound(text, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION marketing.isp_network_inbound(text, jsonb) TO anon;

NOTIFY pgrst, 'reload schema';
