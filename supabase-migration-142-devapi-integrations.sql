-- 142: Developer API idempotency keys, and conditions with if/else branches for CRM automation rules.
-- Additive. A rule without conditions runs exactly as before: every action, every time.

-- =============================================================================================
-- Part 1. Public API: Idempotency-Key on POST /api/v1/contacts and /api/v1/leads
-- =============================================================================================
-- The same key sent again within 24 hours gets the first answer back instead of a second write.
-- Only a hash of the API key is kept, never the key itself.
CREATE TABLE IF NOT EXISTS integrations.api_idempotency (
  key_hash TEXT NOT NULL,
  idem_key TEXT NOT NULL,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  resource TEXT NOT NULL,
  request_hash TEXT NOT NULL,
  response JSONB NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (key_hash, idem_key)
);
CREATE INDEX IF NOT EXISTS idx_integrations_api_idempotency_created ON integrations.api_idempotency (created_at);
ALTER TABLE integrations.api_idempotency ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON integrations.api_idempotency FROM PUBLIC, anon, authenticated;

-- Answers { replayed, response }. response is exactly what api_create answered the first time.
CREATE OR REPLACE FUNCTION integrations.api_create_once(p_key TEXT, p_resource TEXT, p_data JSONB, p_idem TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  khash TEXT;
  rhash TEXT;
  company UUID;
  earlier integrations.api_idempotency;
  answer JSON;
BEGIN
  IF p_idem IS NULL OR p_idem = '' THEN
    RETURN json_build_object('replayed', false, 'response', integrations.api_create(p_key, p_resource, p_data));
  END IF;
  IF length(p_idem) > 255 OR p_idem !~ '^[A-Za-z0-9_\-:.]+$' THEN
    RAISE EXCEPTION 'Idempotency-Key can be up to 255 letters, numbers, dashes, underscores, dots or colons' USING ERRCODE = 'PT422';
  END IF;
  company := integrations.key_tenant(p_key);
  khash := encode(extensions.digest(p_key, 'sha256'), 'hex');
  rhash := encode(extensions.digest(coalesce(p_resource, '') || ':' || coalesce(p_data::text, ''), 'sha256'), 'hex');

  -- Two requests with the same key at once: the second waits for the first
  PERFORM pg_advisory_xact_lock(hashtextextended(khash || ':' || p_idem, 0));
  DELETE FROM integrations.api_idempotency x
    WHERE x.key_hash = khash AND x.idem_key = p_idem AND x.created_at < now() - interval '24 hours';

  SELECT * INTO earlier FROM integrations.api_idempotency x WHERE x.key_hash = khash AND x.idem_key = p_idem;
  IF FOUND THEN
    IF earlier.request_hash <> rhash THEN
      RAISE EXCEPTION 'This Idempotency-Key was already used with different fields. Use a new key for a new request.'
        USING ERRCODE = 'PT422';
    END IF;
    RETURN json_build_object('replayed', true, 'response', earlier.response);
  END IF;

  -- Errors are not stored, so a fixed request can be sent again with the same key
  answer := integrations.api_create(p_key, p_resource, p_data);
  INSERT INTO integrations.api_idempotency (key_hash, idem_key, tenant_id, resource, request_hash, response)
    VALUES (khash, p_idem, company, p_resource, rhash, answer::jsonb);
  RETURN json_build_object('replayed', false, 'response', answer);
END;
$$;
REVOKE ALL ON FUNCTION integrations.api_create_once(text, text, jsonb, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION integrations.api_create_once(text, text, jsonb, text) TO service_role;

-- =============================================================================================
-- Part 2. CRM automation: conditions (field / operator / value in AND/OR groups) and else actions
-- =============================================================================================
-- conditions: {"match": "all"|"any", "groups": [{"match": "all"|"any", "rules": [{"field", "op", "value"}]}]}
-- NULL conditions means no filter: the rule behaves as it always has.
ALTER TABLE crm.automations ADD COLUMN IF NOT EXISTS conditions JSONB;
ALTER TABLE crm.automations ADD COLUMN IF NOT EXISTS else_actions JSONB;
-- Which list ran: then / else. NULL for rules without conditions.
ALTER TABLE crm.automation_runs ADD COLUMN IF NOT EXISTS branch TEXT CHECK (branch IN ('then', 'else'));

-- What a condition can look at, per kind of record
CREATE OR REPLACE FUNCTION crm.condition_fields(p_kind TEXT)
RETURNS JSONB
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE p_kind
    WHEN 'lead' THEN '{"name":"text","email":"text","phone":"text","company_name":"text","job_title":"text","source":"text","campaign":"text","status":"text","score":"number","tags":"tags"}'::jsonb
    WHEN 'deal' THEN '{"title":"text","value":"number","stage":"text","status":"text","source":"text","forecast_category":"text","expected_close":"date","tags":"tags"}'::jsonb
    WHEN 'quote' THEN '{"quote_number":"text","status":"text","total":"number","subtotal":"number","valid_until":"date"}'::jsonb
    ELSE '{}'::jsonb END;
$$;

CREATE OR REPLACE FUNCTION crm.event_kind(p_event TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE WHEN p_event LIKE 'lead\_%' THEN 'lead' WHEN p_event = 'quote_expiring' THEN 'quote' ELSE 'deal' END;
$$;

-- The record as the rule sees it right now
CREATE OR REPLACE FUNCTION crm.rule_facts(p_kind TEXT, p_id UUID)
RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT CASE p_kind
    WHEN 'lead' THEN (
      SELECT jsonb_build_object('name', l.name, 'email', l.email, 'phone', l.phone, 'company_name', l.company_name,
        'job_title', l.job_title, 'source', l.source, 'campaign', l.campaign, 'status', l.status, 'score', l.score,
        'tags', coalesce((SELECT jsonb_agg(t.name) FROM crm.tags t WHERE t.id = ANY (l.tags)), '[]'::jsonb))
      FROM crm.leads l WHERE l.id = p_id)
    WHEN 'deal' THEN (
      SELECT jsonb_build_object('title', d.title, 'value', d.value, 'stage', s.name, 'status', s.kind, 'source', d.source,
        'forecast_category', d.forecast_category, 'expected_close', d.expected_close,
        'tags', coalesce((SELECT jsonb_agg(t.name) FROM crm.tags t WHERE t.id = ANY (d.tags)), '[]'::jsonb))
      FROM crm.deals d LEFT JOIN crm.stages s ON s.id = d.stage_id WHERE d.id = p_id)
    WHEN 'quote' THEN (
      SELECT jsonb_build_object('quote_number', q.quote_number, 'status', q.status, 'total', q.total,
        'subtotal', q.subtotal, 'valid_until', q.valid_until)
      FROM crm.quotes q WHERE q.id = p_id)
  END;
$$;

-- One field / operator / value test. Text is compared ignoring case. Tags match when any tag does.
CREATE OR REPLACE FUNCTION crm.condition_true(p_facts JSONB, p_rule JSONB)
RETURNS BOOLEAN
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  op TEXT := p_rule->>'op';
  want TEXT := lower(btrim(coalesce(p_rule->>'value', '')));
  v JSONB := p_facts->(p_rule->>'field');
  vals TEXT[];
  one TEXT;
  hit BOOLEAN := false;
  a NUMERIC;
  b NUMERIC;
BEGIN
  IF v IS NULL OR jsonb_typeof(v) = 'null' THEN
    vals := ARRAY[]::text[];
  ELSIF jsonb_typeof(v) = 'array' THEN
    SELECT coalesce(array_agg(lower(x)), ARRAY[]::text[]) INTO vals FROM jsonb_array_elements_text(v) x;
  ELSE
    vals := ARRAY[lower(v #>> '{}')];
  END IF;
  vals := array_remove(vals, '');

  IF op = 'is_empty' THEN RETURN cardinality(vals) = 0; END IF;
  IF op = 'not_empty' THEN RETURN cardinality(vals) > 0; END IF;
  IF op = 'not_equals' THEN RETURN NOT (want = ANY (vals)); END IF;
  IF op = 'not_contains' THEN
    RETURN NOT EXISTS (SELECT 1 FROM unnest(vals) x WHERE position(want IN x) > 0);
  END IF;

  FOREACH one IN ARRAY vals LOOP
    IF op = 'equals' THEN hit := one = want;
    ELSIF op = 'contains' THEN hit := position(want IN one) > 0;
    ELSIF op = 'starts_with' THEN hit := left(one, length(want)) = want;
    ELSIF op = 'ends_with' THEN hit := right(one, length(want)) = want;
    ELSIF op IN ('gt', 'gte', 'lt', 'lte') THEN
      IF one ~ '^-?[0-9]+(\.[0-9]+)?$' AND want ~ '^-?[0-9]+(\.[0-9]+)?$' THEN
        a := one::numeric; b := want::numeric;
        hit := CASE op WHEN 'gt' THEN a > b WHEN 'gte' THEN a >= b WHEN 'lt' THEN a < b ELSE a <= b END;
      ELSIF one ~ '^\d{4}-\d{2}-\d{2}' AND want ~ '^\d{4}-\d{2}-\d{2}$' THEN
        hit := CASE op WHEN 'gt' THEN left(one, 10) > want WHEN 'gte' THEN left(one, 10) >= want
          WHEN 'lt' THEN left(one, 10) < want ELSE left(one, 10) <= want END;
      END IF;
    END IF;
    IF hit THEN RETURN true; END IF;
  END LOOP;
  RETURN false;
END;
$$;

-- No conditions (or no rules in them) is always true
CREATE OR REPLACE FUNCTION crm.conditions_met(p_conditions JSONB, p_facts JSONB)
RETURNS BOOLEAN
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  grp JSONB;
  r JSONB;
  any_groups BOOLEAN := coalesce(p_conditions->>'match', 'all') = 'any';
  any_rules BOOLEAN;
  group_ok BOOLEAN;
  seen BOOLEAN := false;
BEGIN
  IF p_conditions IS NULL OR jsonb_typeof(p_conditions->'groups') IS DISTINCT FROM 'array' THEN
    RETURN true;
  END IF;
  FOR grp IN SELECT value FROM jsonb_array_elements(p_conditions->'groups') LOOP
    IF jsonb_typeof(grp->'rules') IS DISTINCT FROM 'array' OR jsonb_array_length(grp->'rules') = 0 THEN
      CONTINUE;
    END IF;
    seen := true;
    any_rules := coalesce(grp->>'match', 'all') = 'any';
    group_ok := NOT any_rules;
    FOR r IN SELECT value FROM jsonb_array_elements(grp->'rules') LOOP
      IF any_rules AND crm.condition_true(p_facts, r) THEN group_ok := true; EXIT; END IF;
      IF NOT any_rules AND NOT crm.condition_true(p_facts, r) THEN group_ok := false; EXIT; END IF;
    END LOOP;
    IF any_groups AND group_ok THEN RETURN true; END IF;
    IF NOT any_groups AND NOT group_ok THEN RETURN false; END IF;
  END LOOP;
  RETURN NOT seen OR NOT any_groups;
END;
$$;

-- Checks conditions for an event and returns a clean copy, or NULL when there are none
CREATE OR REPLACE FUNCTION crm.check_conditions(p_event TEXT, p_conditions JSONB)
RETURNS JSONB
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  fields JSONB := crm.condition_fields(crm.event_kind(p_event));
  grp JSONB;
  r JSONB;
  rules JSONB;
  groups JSONB := '[]'::jsonb;
  op TEXT;
  val TEXT;
  total INT := 0;
BEGIN
  IF p_conditions IS NULL OR jsonb_typeof(p_conditions) = 'null' THEN
    RETURN NULL;
  END IF;
  IF jsonb_typeof(p_conditions) <> 'object' OR jsonb_typeof(p_conditions->'groups') IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Conditions need a list of groups';
  END IF;
  IF jsonb_array_length(p_conditions->'groups') > 5 THEN
    RAISE EXCEPTION 'Add up to 5 groups of conditions';
  END IF;
  FOR grp IN SELECT value FROM jsonb_array_elements(p_conditions->'groups') LOOP
    IF jsonb_typeof(grp->'rules') IS DISTINCT FROM 'array' THEN
      RAISE EXCEPTION 'Each group needs a list of conditions';
    END IF;
    IF jsonb_array_length(grp->'rules') > 10 THEN
      RAISE EXCEPTION 'Add up to 10 conditions in a group';
    END IF;
    rules := '[]'::jsonb;
    FOR r IN SELECT value FROM jsonb_array_elements(grp->'rules') LOOP
      op := r->>'op';
      val := btrim(coalesce(r->>'value', ''));
      IF NOT fields ? coalesce(r->>'field', '') THEN
        RAISE EXCEPTION 'Choose a field this rule can check';
      END IF;
      IF coalesce(op, '') NOT IN ('equals', 'not_equals', 'contains', 'not_contains', 'starts_with', 'ends_with',
          'gt', 'gte', 'lt', 'lte', 'is_empty', 'not_empty') THEN
        RAISE EXCEPTION 'Choose how to compare %', replace(r->>'field', '_', ' ');
      END IF;
      IF op IN ('gt', 'gte', 'lt', 'lte') AND fields->>(r->>'field') NOT IN ('number', 'date') THEN
        RAISE EXCEPTION '% can''t be compared as a number or date', initcap(replace(r->>'field', '_', ' '));
      END IF;
      IF op NOT IN ('is_empty', 'not_empty') THEN
        IF val = '' OR length(val) > 200 THEN
          RAISE EXCEPTION 'Enter a value to compare % with, up to 200 characters', replace(r->>'field', '_', ' ');
        END IF;
        IF fields->>(r->>'field') = 'number' AND op IN ('gt', 'gte', 'lt', 'lte') AND val !~ '^-?[0-9]+(\.[0-9]+)?$' THEN
          RAISE EXCEPTION 'Enter a number for %', replace(r->>'field', '_', ' ');
        END IF;
        IF fields->>(r->>'field') = 'date' AND op IN ('gt', 'gte', 'lt', 'lte') AND val !~ '^\d{4}-\d{2}-\d{2}$' THEN
          RAISE EXCEPTION 'Enter a date like 2026-12-31 for %', replace(r->>'field', '_', ' ');
        END IF;
      ELSE
        val := '';
      END IF;
      rules := rules || jsonb_build_object('field', r->>'field', 'op', op, 'value', val);
      total := total + 1;
    END LOOP;
    IF jsonb_array_length(rules) > 0 THEN
      groups := groups || jsonb_build_object('match', CASE WHEN grp->>'match' = 'any' THEN 'any' ELSE 'all' END, 'rules', rules);
    END IF;
  END LOOP;
  IF total = 0 THEN
    RETURN NULL;
  END IF;
  RETURN jsonb_build_object('match', CASE WHEN p_conditions->>'match' = 'any' THEN 'any' ELSE 'all' END, 'groups', groups);
END;
$$;

-- The same checks save_automation makes on its actions, for the "otherwise" list
CREATE OR REPLACE FUNCTION crm.check_automation_actions(p_tenant UUID, p_event TEXT, p_actions JSONB)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  item JSONB;
  clean JSONB := '[]'::jsonb;
  person TEXT;
BEGIN
  IF jsonb_typeof(p_actions) IS DISTINCT FROM 'array' OR jsonb_array_length(p_actions) > 5 THEN
    RAISE EXCEPTION 'Add up to 5 actions for Otherwise';
  END IF;
  FOR item IN SELECT value FROM jsonb_array_elements(p_actions) LOOP
    person := nullif(item->>'to', '');
    IF person IS NOT NULL AND person NOT IN ('owner', 'managers') THEN
      IF person !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' OR NOT EXISTS (
        SELECT 1 FROM public.tenant_members m
        WHERE m.tenant_id = p_tenant AND m.user_id = person::uuid
          AND (item->>'type' = 'alert' OR m.role <> 'viewer')
      ) THEN
        RAISE EXCEPTION 'That person can''t be chosen for this action';
      END IF;
    END IF;
    IF item->>'type' = 'task' THEN
      IF length(trim(coalesce(item->>'subject', ''))) = 0 OR length(item->>'subject') > 200 THEN
        RAISE EXCEPTION 'Enter what the task should say';
      END IF;
      IF coalesce(item->>'due_days', '') !~ '^[0-9]{1,3}$' OR (item->>'due_days')::int > 365 THEN
        RAISE EXCEPTION 'Enter when the task is due, up to 365 days';
      END IF;
      IF person IS NULL OR person = 'managers' THEN
        RAISE EXCEPTION 'Choose who the task is for';
      END IF;
      clean := clean || jsonb_build_object('type', 'task', 'subject', trim(item->>'subject'), 'due_days', (item->>'due_days')::int, 'to', person);
    ELSIF item->>'type' = 'alert' THEN
      IF length(trim(coalesce(item->>'message', ''))) = 0 OR length(item->>'message') > 200 THEN
        RAISE EXCEPTION 'Enter what the alert should say';
      END IF;
      IF person IS NULL THEN
        RAISE EXCEPTION 'Choose who gets the alert';
      END IF;
      clean := clean || jsonb_build_object('type', 'alert', 'message', trim(item->>'message'), 'to', person);
    ELSIF item->>'type' = 'assign' THEN
      IF p_event = 'quote_expiring' THEN
        RAISE EXCEPTION 'A quote can''t be assigned';
      END IF;
      IF person IS NULL OR person IN ('owner', 'managers') THEN
        RAISE EXCEPTION 'Choose who to assign it to';
      END IF;
      clean := clean || jsonb_build_object('type', 'assign', 'to', person);
    ELSE
      RAISE EXCEPTION 'Choose an action';
    END IF;
  END LOOP;
  RETURN clean;
END;
$$;

-- Saves a rule with its conditions and "otherwise" actions. The old save_automation still works
-- and leaves both untouched.
CREATE OR REPLACE FUNCTION crm.save_automation_flow(p_tenant UUID, p_rule UUID, p_name TEXT, p_event TEXT, p_stage UUID,
  p_days INT, p_source TEXT, p_min_value NUMERIC, p_actions JSONB, p_conditions JSONB, p_else_actions JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  the_rule UUID;
  clean_conditions JSONB;
  clean_else JSONB;
BEGIN
  -- Checks the person is an owner or admin, and checks the rule and its actions
  the_rule := crm.save_automation(p_tenant, p_rule, p_name, p_event, p_stage, p_days, p_source, p_min_value, p_actions);
  clean_conditions := crm.check_conditions(p_event, p_conditions);
  IF p_else_actions IS NOT NULL AND jsonb_typeof(p_else_actions) = 'array' AND jsonb_array_length(p_else_actions) > 0 THEN
    IF clean_conditions IS NULL THEN
      RAISE EXCEPTION 'Add a condition before adding Otherwise actions';
    END IF;
    clean_else := crm.check_automation_actions(p_tenant, p_event, p_else_actions);
  END IF;
  UPDATE crm.automations a SET conditions = clean_conditions, else_actions = clean_else
    WHERE a.id = the_rule AND a.tenant_id = p_tenant;
  RETURN the_rule;
END;
$$;

-- run_rule: identical to before, except a rule with conditions picks its then or else list first
CREATE OR REPLACE FUNCTION crm.run_rule(p_rule crm.automations, p_kind text, p_id uuid, p_name text, p_owner uuid, p_links jsonb, p_path text, p_key text, p_scheduled boolean)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  the_run UUID;
  owner UUID := p_owner;
  action JSONB;
  who UUID;
  todo JSONB := p_rule.actions;
BEGIN
  IF (SELECT count(*) FROM crm.automation_runs r
      WHERE r.tenant_id = p_rule.tenant_id AND r.created_at >= date_trunc('day', now())) >= 2000 THEN
    IF NOT p_scheduled THEN
      INSERT INTO crm.automation_runs (tenant_id, automation_id, record_kind, record_id, record_name, link, run_key, status, error)
        VALUES (p_rule.tenant_id, p_rule.id, p_kind, p_id, p_name, p_path, p_key, 'skipped', 'The limit of 2000 runs a day was reached')
        ON CONFLICT DO NOTHING;
    END IF;
    RETURN false;
  END IF;

  INSERT INTO crm.automation_runs (tenant_id, automation_id, record_kind, record_id, record_name, link, run_key)
    VALUES (p_rule.tenant_id, p_rule.id, p_kind, p_id, p_name, p_path, p_key)
    ON CONFLICT DO NOTHING
    RETURNING id INTO the_run;
  IF the_run IS NULL THEN
    RETURN true;
  END IF;

  BEGIN
    -- An earlier rule may have just assigned this record
    IF p_kind = 'lead' THEN
      SELECT l.owner_id INTO owner FROM crm.leads l WHERE l.id = p_id;
    ELSIF p_kind = 'deal' THEN
      SELECT d.owner_id INTO owner FROM crm.deals d WHERE d.id = p_id;
    END IF;

    IF p_rule.conditions IS NOT NULL THEN
      IF crm.conditions_met(p_rule.conditions, crm.rule_facts(p_kind, p_id)) THEN
        UPDATE crm.automation_runs SET branch = 'then' WHERE id = the_run;
      ELSE
        todo := coalesce(p_rule.else_actions, '[]'::jsonb);
        UPDATE crm.automation_runs SET branch = 'else' WHERE id = the_run;
      END IF;
    END IF;

    FOR action IN SELECT value FROM jsonb_array_elements(todo) LOOP
      IF action->>'type' = 'assign' THEN
        owner := (action->>'to')::uuid;
        IF p_kind = 'lead' THEN
          UPDATE crm.leads SET owner_id = owner WHERE id = p_id;
        ELSE
          UPDATE crm.deals SET owner_id = owner WHERE id = p_id;
        END IF;

      ELSIF action->>'type' = 'task' THEN
        who := (crm.recipients(p_rule, action->>'to', owner))[1];
        INSERT INTO crm.activities (tenant_id, kind, subject, due_on, owner_id, lead_id, deal_id, contact_id, company_id, automation_id)
          VALUES (
            p_rule.tenant_id, 'task', left(replace(action->>'subject', '{name}', p_name), 200),
            current_date + (action->>'due_days')::int, who,
            (p_links->>'lead_id')::uuid, (p_links->>'deal_id')::uuid, (p_links->>'contact_id')::uuid, (p_links->>'company_id')::uuid,
            p_rule.id
          );

      ELSIF action->>'type' = 'alert' THEN
        INSERT INTO crm.notifications (tenant_id, user_id, title, body, link)
          SELECT p_rule.tenant_id, person, left(replace(action->>'message', '{name}', p_name), 200), p_rule.name, p_path
          FROM unnest(crm.recipients(p_rule, action->>'to', owner)) AS person;
      END IF;
    END LOOP;
  EXCEPTION WHEN others THEN
    UPDATE crm.automation_runs SET status = 'failed', error = left(SQLERRM, 300) WHERE id = the_run;
  END;
  RETURN true;
END;
$function$;

REVOKE ALL ON FUNCTION crm.condition_fields(text), crm.event_kind(text), crm.rule_facts(text, uuid),
  crm.condition_true(jsonb, jsonb), crm.conditions_met(jsonb, jsonb), crm.check_conditions(text, jsonb),
  crm.check_automation_actions(uuid, text, jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION crm.save_automation_flow(uuid, uuid, text, text, uuid, integer, text, numeric, jsonb, jsonb, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION crm.save_automation_flow(uuid, uuid, text, text, uuid, integer, text, numeric, jsonb, jsonb, jsonb) TO authenticated;
REVOKE ALL ON FUNCTION crm.run_rule(crm.automations, text, uuid, text, uuid, jsonb, text, text, boolean) FROM PUBLIC, anon, authenticated;

NOTIFY pgrst, 'reload schema';
