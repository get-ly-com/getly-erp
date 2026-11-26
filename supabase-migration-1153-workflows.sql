-- 1153: Workflow builder. "When <event> happens, and <conditions> hold, do <actions>." Built on core.events, which
-- invoices, bills, payments, purchase orders, quotes, field jobs, purchase requests, goods receipts, sales orders and
-- stock already write to. Actions: notify people (by role or by name) in the bell, and call a webhook (signed with
-- HMAC-SHA256 so the receiver can check it came from Get-ly). Rules only; no AI. Every run is logged.

CREATE TABLE IF NOT EXISTS core.workflows (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  event_type text NOT NULL,
  conditions jsonb NOT NULL DEFAULT '[]',
  actions jsonb NOT NULL DEFAULT '[]',
  is_active boolean NOT NULL DEFAULT true,
  webhook_secret_id uuid,
  runs integer NOT NULL DEFAULT 0,
  last_run_at timestamptz,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS workflows_event ON core.workflows (tenant_id, event_type) WHERE is_active;
CREATE TABLE IF NOT EXISTS core.workflow_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  workflow_id uuid NOT NULL REFERENCES core.workflows (id) ON DELETE CASCADE,
  event_id uuid NOT NULL,
  outcome text NOT NULL,
  detail jsonb NOT NULL DEFAULT '{}',
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS workflow_runs_wf ON core.workflow_runs (workflow_id, created_at DESC);
ALTER TABLE core.workflows ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.workflow_runs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON core.workflows, core.workflow_runs FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION core.wf_require_manager(p_tenant uuid)
 RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can change workflows' USING ERRCODE = '42501';
  END IF;
END;
$function$;

-- One condition: {field, op, value}; op is equals, not_equals, contains, greater_than, less_than, is_set, is_empty
CREATE OR REPLACE FUNCTION core.wf_test(p_payload jsonb, p_cond jsonb)
 RETURNS boolean LANGUAGE plpgsql IMMUTABLE SET search_path TO ''
AS $function$
DECLARE v text := p_payload #>> string_to_array(coalesce(p_cond->>'field', ''), '.'); want text := p_cond->>'value'; a numeric; b numeric;
BEGIN
  CASE p_cond->>'op'
    WHEN 'is_set' THEN RETURN nullif(btrim(coalesce(v, '')), '') IS NOT NULL;
    WHEN 'is_empty' THEN RETURN nullif(btrim(coalesce(v, '')), '') IS NULL;
    WHEN 'equals' THEN RETURN lower(coalesce(v, '')) = lower(coalesce(want, ''));
    WHEN 'not_equals' THEN RETURN lower(coalesce(v, '')) <> lower(coalesce(want, ''));
    WHEN 'contains' THEN RETURN position(lower(coalesce(want, '')) IN lower(coalesce(v, ''))) > 0;
    WHEN 'greater_than', 'less_than' THEN
      BEGIN a := v::numeric; b := want::numeric; EXCEPTION WHEN others THEN RETURN false; END;
      RETURN CASE WHEN p_cond->>'op' = 'greater_than' THEN a > b ELSE a < b END;
    ELSE RETURN false;
  END CASE;
END;
$function$;

-- {{field}} in a message becomes that field's value
CREATE OR REPLACE FUNCTION core.wf_fill(p_text text, p_payload jsonb)
 RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path TO ''
AS $function$
DECLARE out text := coalesce(p_text, ''); m text[];
BEGIN
  FOR m IN SELECT regexp_matches(out, '\{\{\s*([a-zA-Z0-9_.]+)\s*\}\}', 'g') LOOP
    out := replace(out, '{{' || m[1] || '}}', coalesce(p_payload #>> string_to_array(m[1], '.'), ''));
  END LOOP;
  RETURN out;
END;
$function$;

-- Runs every active workflow for a new event
CREATE OR REPLACE FUNCTION core.wf_on_event()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  w core.workflows; act jsonb; c jsonb; ok boolean; detail jsonb; done jsonb; body jsonb; sig text; secret text; who uuid; n int;
  v_payload jsonb := coalesce(NEW.payload, '{}'::jsonb) || jsonb_build_object('event', NEW.event_type, 'record_id', NEW.entity_id, 'record_table', NEW.entity_table, 'at', NEW.occurred_at);
BEGIN
  FOR w IN SELECT * FROM core.workflows WHERE tenant_id = NEW.tenant_id AND event_type = NEW.event_type AND is_active LOOP
    BEGIN
      ok := true;
      FOR c IN SELECT * FROM jsonb_array_elements(w.conditions) LOOP
        IF NOT core.wf_test(v_payload, c) THEN ok := false; EXIT; END IF;
      END LOOP;
      IF NOT ok THEN CONTINUE; END IF;  -- conditions not met: not a run
      done := '[]';
      FOR act IN SELECT * FROM jsonb_array_elements(w.actions) LOOP
        IF act->>'type' = 'notify' THEN
          n := 0;
          FOR who IN
            SELECT DISTINCT m.user_id FROM public.tenant_members m
            WHERE m.tenant_id = NEW.tenant_id AND (m.role = ANY (ARRAY(SELECT jsonb_array_elements_text(coalesce(act->'roles', '[]'))))
               OR m.user_id::text IN (SELECT jsonb_array_elements_text(coalesce(act->'users', '[]'))))
          LOOP
            INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
            VALUES (NEW.tenant_id, who, left(core.wf_fill(act->>'title', v_payload), 200), left(core.wf_fill(act->>'body', v_payload), 500),
              nullif(act->>'link', ''), 'wf:' || w.id || ':' || NEW.id)
            ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
            n := n + 1;
          END LOOP;
          done := done || jsonb_build_object('type', 'notify', 'people', n);
        ELSIF act->>'type' = 'webhook' THEN
          secret := CASE WHEN w.webhook_secret_id IS NOT NULL THEN (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE id = w.webhook_secret_id) END;
          body := jsonb_build_object('workflow', w.name, 'event', NEW.event_type, 'event_id', NEW.id, 'occurred_at', NEW.occurred_at, 'data', v_payload);
          sig := encode(extensions.hmac(convert_to(body::text, 'UTF8'), convert_to(coalesce(secret, ''), 'UTF8'), 'sha256'), 'hex');
          PERFORM net.http_post(url := act->>'url', body := body,
            headers := jsonb_build_object('Content-Type', 'application/json', 'X-Getly-Event', NEW.event_type, 'X-Getly-Signature', 'sha256=' || sig),
            timeout_milliseconds := 10000);
          done := done || jsonb_build_object('type', 'webhook', 'url', act->>'url');
        END IF;
      END LOOP;
      INSERT INTO core.workflow_runs (tenant_id, workflow_id, event_id, outcome, detail) VALUES (NEW.tenant_id, w.id, NEW.id, 'done', jsonb_build_object('actions', done));
      UPDATE core.workflows SET runs = runs + 1, last_run_at = now() WHERE id = w.id;
    EXCEPTION WHEN others THEN
      -- one broken workflow never stops the save that raised the event
      INSERT INTO core.workflow_runs (tenant_id, workflow_id, event_id, outcome, detail) VALUES (NEW.tenant_id, w.id, NEW.id, 'failed', jsonb_build_object('error', left(SQLERRM, 300)));
    END;
  END LOOP;
  RETURN NULL;
END;
$function$;
DROP TRIGGER IF EXISTS wf_on_event ON core.events;
CREATE TRIGGER wf_on_event AFTER INSERT ON core.events FOR EACH ROW EXECUTE FUNCTION core.wf_on_event();

-- Builder screen: workflows, recent runs, and for each event type the fields seen on recent events (for conditions)
CREATE OR REPLACE FUNCTION core.workflows_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM core.wf_require_manager(p_tenant);
  RETURN jsonb_build_object(
    'workflows', coalesce((SELECT jsonb_agg(jsonb_build_object('id', w.id, 'name', w.name, 'event_type', w.event_type, 'conditions', w.conditions,
        'actions', w.actions, 'is_active', w.is_active, 'runs', w.runs, 'last_run_at', w.last_run_at, 'has_secret', w.webhook_secret_id IS NOT NULL,
        'failed', (SELECT count(*) FROM core.workflow_runs r WHERE r.workflow_id = w.id AND r.outcome = 'failed' AND r.created_at > now() - interval '7 days'))
      ORDER BY w.name) FROM core.workflows w WHERE w.tenant_id = p_tenant), '[]'::jsonb),
    'runs', coalesce((SELECT jsonb_agg(jsonb_build_object('workflow', w.name, 'outcome', r.outcome, 'detail', r.detail, 'at', r.created_at) ORDER BY r.created_at DESC)
      FROM (SELECT * FROM core.workflow_runs WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 30) r JOIN core.workflows w ON w.id = r.workflow_id), '[]'::jsonb),
    'events', coalesce((SELECT jsonb_object_agg(t.event_type, t.fields) FROM (
        SELECT e.event_type, (SELECT coalesce(jsonb_agg(DISTINCT k ORDER BY k), '[]') FROM core.events e2, jsonb_object_keys(coalesce(e2.payload, '{}')) k
           WHERE e2.event_type = e.event_type AND e2.tenant_id = p_tenant AND jsonb_typeof(e2.payload -> k) IN ('string', 'number', 'boolean')
             AND e2.id IN (SELECT id FROM core.events e3 WHERE e3.event_type = e.event_type AND e3.tenant_id = p_tenant ORDER BY occurred_at DESC LIMIT 20)) AS fields
        FROM (SELECT DISTINCT event_type FROM core.events) e) t), '{}'::jsonb),
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.user_id, 'role', m.role, 'email', u.email) ORDER BY u.email)
      FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant), '[]'::jsonb));
END;
$function$;

CREATE OR REPLACE FUNCTION core.workflow_save(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_id uuid; act jsonb; c jsonb; v_secret uuid; v_new_secret text := nullif(p_data->>'webhook_secret', '');
BEGIN
  PERFORM core.wf_require_manager(p_tenant);
  IF coalesce(p_data->>'event_type', '') !~ '^[a-z_]+\.[a-z_]+$' THEN RAISE EXCEPTION 'Choose what starts the workflow'; END IF;
  IF jsonb_typeof(p_data->'conditions') IS DISTINCT FROM 'array' OR jsonb_array_length(p_data->'conditions') > 10 THEN RAISE EXCEPTION 'Up to 10 conditions'; END IF;
  FOR c IN SELECT * FROM jsonb_array_elements(p_data->'conditions') LOOP
    IF coalesce(c->>'op', '') NOT IN ('equals', 'not_equals', 'contains', 'greater_than', 'less_than', 'is_set', 'is_empty') OR coalesce(c->>'field', '') !~ '^[a-zA-Z0-9_.]{1,60}$' THEN
      RAISE EXCEPTION 'A condition isn’t complete';
    END IF;
  END LOOP;
  IF jsonb_typeof(p_data->'actions') IS DISTINCT FROM 'array' OR jsonb_array_length(p_data->'actions') NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'Add between one and five actions'; END IF;
  FOR act IN SELECT * FROM jsonb_array_elements(p_data->'actions') LOOP
    IF act->>'type' = 'notify' THEN
      IF coalesce(btrim(act->>'title'), '') = '' THEN RAISE EXCEPTION 'Give the notification a title'; END IF;
      IF jsonb_array_length(coalesce(act->'roles', '[]')) + jsonb_array_length(coalesce(act->'users', '[]')) = 0 THEN RAISE EXCEPTION 'Choose who to notify'; END IF;
    ELSIF act->>'type' = 'webhook' THEN
      IF coalesce(act->>'url', '') !~ '^https://[^\s/]+\.[^\s/]+' OR act->>'url' ~* '^https://(localhost|127\.|10\.|192\.168\.|169\.254\.|\[)' THEN
        RAISE EXCEPTION 'The webhook needs a public https:// address';
      END IF;
    ELSE RAISE EXCEPTION 'Unknown action';
    END IF;
  END LOOP;
  IF p_id IS NULL THEN
    INSERT INTO core.workflows (tenant_id, name, event_type, conditions, actions, is_active, created_by)
    VALUES (p_tenant, btrim(p_data->>'name'), p_data->>'event_type', p_data->'conditions', p_data->'actions', coalesce((p_data->>'is_active')::boolean, true), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE core.workflows SET name = btrim(p_data->>'name'), event_type = p_data->>'event_type', conditions = p_data->'conditions', actions = p_data->'actions',
      is_active = coalesce((p_data->>'is_active')::boolean, true), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Workflow not found'; END IF;
  END IF;
  IF v_new_secret IS NOT NULL THEN
    IF length(v_new_secret) < 16 THEN RAISE EXCEPTION 'The signing secret needs at least 16 characters'; END IF;
    SELECT webhook_secret_id INTO v_secret FROM core.workflows WHERE id = v_id;
    IF v_secret IS NULL THEN
      v_secret := vault.create_secret(v_new_secret, 'workflow-webhook-' || v_id);
      UPDATE core.workflows SET webhook_secret_id = v_secret WHERE id = v_id;
    ELSE
      PERFORM vault.update_secret(v_secret, v_new_secret);
    END IF;
  END IF;
  RETURN jsonb_build_object('id', v_id);
END;
$function$;

CREATE OR REPLACE FUNCTION core.workflow_delete(p_tenant uuid, p_id uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_secret uuid;
BEGIN
  PERFORM core.wf_require_manager(p_tenant);
  DELETE FROM core.workflows WHERE id = p_id AND tenant_id = p_tenant RETURNING webhook_secret_id INTO v_secret;
  IF NOT FOUND THEN RAISE EXCEPTION 'Workflow not found'; END IF;
  IF v_secret IS NOT NULL THEN DELETE FROM vault.secrets WHERE id = v_secret; END IF;
END;
$function$;

REVOKE ALL ON FUNCTION core.wf_on_event() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION core.wf_require_manager(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION core.workflows_overview(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.workflow_save(uuid, uuid, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.workflow_delete(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.workflows_overview(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION core.workflow_save(uuid, uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION core.workflow_delete(uuid, uuid) TO authenticated;
